"""Moves requests forward: search, choose, download, check, file into the library, refresh Jellyfin, share.

One loop, one tick every few seconds; every step is short and idempotent, so a restart picks up where it was.
"""

from __future__ import annotations

import asyncio
import logging
import shutil
from collections.abc import Callable
from datetime import datetime, timedelta
from pathlib import Path, PurePosixPath

from sqlalchemy import func, select

from sala_server.audio import file_audio_languages
from sala_server.clients.torznab import SourceError
from sala_server.dub import DifferentCut, DubError, add_track
from sala_server.engine import EngineError, TorrentEngine, TorrentStatus
from sala_server.events import EventBroker
from sala_server.models import Copy, CopyStatus, EpisodeState, Request, RequestState, Source, utcnow
from sala_server.naming import (
    SUBTITLE_EXTENSIONS,
    BadCopy,
    TorrentFile,
    extension,
    library_target,
    link_or_copy,
    movie_folder_name,
    pick_film_file,
    subtitle_files,
    suspicious,
)
from sala_server.preferences import Preferences, load_preferences
from sala_server.release import LANGUAGE_TOKENS
from sala_server.scoring import language_name, rank_copies
from sala_server.services import Services
from sala_server.worker_series import SeasonSteps

log = logging.getLogger(__name__)

# Copies tried by itself for another language before asking: each one is a whole film to receive.
MAX_LANGUAGE_TRIES = 3


class ActionError(Exception):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code, self.message = code, message


def _source_config(source: Source):
    from sala_server.routes.settings import source_config

    return source_config(source)


class Worker(SeasonSteps):
    def __init__(
        self, services: Services, engine: TorrentEngine, events: EventBroker, clock: Callable[[], datetime] = utcnow
    ) -> None:
        self.services = services
        self.engine = engine
        self.events = events
        self.clock = clock
        self._task: asyncio.Task | None = None
        self._wake = asyncio.Event()
        self._lock = asyncio.Lock()
        self._limits: tuple[int, int] | None = None
        self._dubs: dict[int, asyncio.Task] = {}  # tracks being added, by request
        self._last_trash_sweep: datetime | None = None
        self.vpn_down = False

    # -- loop ---------------------------------------------------------------------------------

    def start(self) -> None:
        self._task = asyncio.create_task(self._run(), name="sala-worker")

    async def stop(self) -> None:
        for request_id in list(self._dubs):
            await self._stop_dub(request_id)
        if self._task:
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass

    def poke(self) -> None:
        self._wake.set()

    async def _run(self) -> None:
        while True:
            try:
                await self.tick()
            except asyncio.CancelledError:
                raise
            except Exception:
                log.exception("Worker tick failed")
            try:
                await asyncio.wait_for(self._wake.wait(), self.services.settings.worker_interval_seconds)
            except TimeoutError:
                pass
            self._wake.clear()

    async def tick(self) -> None:
        async with self._lock, self.services.sessions() as session:
            prefs = await load_preferences(session)
            await self._apply_limits(prefs)
            await self._check_vpn()
            requests = list(
                await session.scalars(
                    select(Request)
                    .where((Request.state.in_(RequestState.WORKING)) | (Request.seeding.is_(True)))
                    .order_by(Request.id)
                )
            )
            for request in requests:
                before = (request.state, round(request.progress, 3), request.message, request.seeding)
                try:
                    await self._step(session, request, prefs)
                except Exception as error:  # one broken request must not stop the others
                    log.exception("Request %s failed", request.id)
                    self._fail(request, f"Errore inatteso: {error}")
                await session.commit()
                if before != (request.state, round(request.progress, 3), request.message, request.seeding):
                    self._publish(request)
            await self._sweep_trash()

    async def _check_vpn(self) -> None:
        """With the VPN required, nothing is received or shared while it is down."""
        if self.services.vpn is None:
            return
        connected = await self.services.vpn.connected()
        if not connected and not self.vpn_down:
            log.warning("VPN down: torrents paused")
            await self.engine.pause()
            self.vpn_down = True
        elif connected and self.vpn_down:
            log.info("VPN back: torrents resumed")
            await self.engine.resume()
            self.vpn_down = False

    async def _apply_limits(self, prefs: Preferences) -> None:
        limits = (prefs.download_kbps, prefs.upload_kbps)
        if limits != self._limits:
            await self.engine.set_limits(*limits)
            self._limits = limits

    def _publish(self, request: Request) -> None:
        from sala_server.serialize import request_json

        self.events.publish(request.user_id, "request", request_json(request))

    # -- steps --------------------------------------------------------------------------------

    async def _step(self, session, request: Request, prefs: Preferences) -> None:
        state = request.state
        if state in (RequestState.QUEUED, RequestState.SEARCHING):  # searching: the server stopped halfway
            if request.is_season:
                await self._search_season(session, request, prefs)
            else:
                await self._search(session, request, prefs)
        elif state == RequestState.DOWNLOADING:
            if self.vpn_down:
                request.message = "La VPN è spenta: download in pausa"
                request.download_rate = 0
                request.last_progress_at = self.clock()  # a pause is not a stalled copy
                return
            await self._download(session, request, prefs)
        elif state == RequestState.IMPORTING:
            if request.is_season:
                await self._import_season(session, request)
            elif request.adds_language:
                await self._import_language(session, request)
            else:
                await self._import(session, request)
        elif state == RequestState.REFRESHING:
            await (self._refresh_season(request) if request.is_season else self._refresh(request, prefs))
        if (
            request.seeding
            and not self.vpn_down
            and request.state not in (RequestState.DOWNLOADING, RequestState.IMPORTING)
        ):
            await self._share(request, prefs)

    async def _search(self, session, request: Request, prefs: Preferences) -> None:
        request.state = RequestState.SEARCHING
        request.message = "Cerco chi lo condivide"
        sources = list(await session.scalars(select(Source).where(Source.enabled.is_(True)).order_by(Source.id)))
        if not sources:
            self._fail(request, "Non c'è nessuna fonte nelle impostazioni del server")
            return
        if request.adds_language:
            problem = await asyncio.to_thread(self._language_problem, request)
            if problem:
                self._fail(request, problem)
                return
        # Saved before asking the sources: they can take longer than the others wait for the database.
        await session.commit()
        try:
            found, errors = await self.services.torznab.search_all(
                [_source_config(s) for s in sources],
                imdb_id=request.imdb_id,
                title=request.original_title or request.title,
                year=request.year,
                local_title=request.title,
            )
        except SourceError as error:
            found, errors = [], {"": str(error)}
        ranked = rank_copies(
            found, prefs, request.original_language, request.year, request.language, request.adds_language
        )
        for old in list(request.copies):
            await session.delete(old)
        await session.flush()
        request.copies = []
        for rank, scored in enumerate(ranked[:30]):
            c, info = scored.copy, scored.info
            request.copies.append(
                Copy(
                    rank=rank,
                    title=c.title,
                    size_bytes=c.size_bytes,
                    seeders=c.seeders,
                    link=c.link,
                    infohash=c.infohash,
                    source_name=c.source_name,
                    score=scored.score,
                    auto_ok=scored.auto_ok,
                    detail={
                        "resolution": info.resolution,
                        "kind": info.source,
                        "hdr": info.hdr,
                        "dolbyVision": info.dolby_vision,
                        "audio": scored.audio_guess,
                        "audioName": language_name(scored.audio_guess) if scored.audio_guess else None,
                        "bothLanguages": scored.both_languages,
                        "reasons": scored.reasons,
                        "problems": scored.problems,
                    },
                )
            )
        await session.flush()
        if not request.copies:
            broken = f" ({len(errors)} fonti non rispondono)" if errors else ""
            where = f" in {language_name(request.language)}" if request.language else ""
            self._fail(request, f"Nessuno lo condivide{where} adesso" + broken)
            return
        best = self._best_copy(request, prefs)
        if best is None:
            request.state = RequestState.NEEDS_PICK
            request.message = "Ti serve una scelta: " + (
                self._no_both_text(request, prefs)
                if any(c.auto_ok for c in request.copies)
                else "nessuna copia va bene da sola"
            )
            return
        self._choose(request, best)

    @staticmethod
    def _best_copy(request: Request, prefs: Preferences) -> Copy | None:
        """The next copy Sala may take by itself. Without both languages it waits for the person, if they want so."""
        if request.adds_language:  # the film keeps its own audio, so one language is enough
            if sum(c.status == CopyStatus.FAILED for c in request.copies) >= MAX_LANGUAGE_TRIES:
                return None
            return next((c for c in request.copies if c.status == CopyStatus.NEW and c.auto_ok), None)
        prefs = prefs.for_language(request.language)
        asks = prefs.ask_without_both and prefs.language_pair(request.original_language) is not None
        return next(
            (
                c
                for c in request.copies
                if c.status == CopyStatus.NEW and c.auto_ok and (not asks or c.detail.get("bothLanguages"))
            ),
            None,
        )

    @staticmethod
    def _no_both_text(request: Request, prefs: Preferences) -> str:
        first, original = prefs.for_language(request.language).language_pair(request.original_language)
        return f"nessuna copia dice di avere {language_name(first)} e {language_name(original)} insieme"

    def _choose(self, request: Request, copy: Copy) -> None:
        copy.status = CopyStatus.TRIED
        request.copy_id = copy.id
        request.infohash = None
        request.progress = 0.0
        request.size_bytes = copy.size_bytes
        request.state = RequestState.DOWNLOADING
        request.message = "In attesa di cominciare"
        request.last_progress_at = self.clock()

    def _download_dir(self, request: Request) -> Path:
        if request.is_season:
            return self.services.settings.series_downloads_dir / f"r{request.id}"
        return self.services.settings.downloads_dir / f"r{request.id}"

    async def _active_downloads(self, session) -> int:
        return await session.scalar(
            select(func.count())
            .select_from(Request)
            .where(Request.state == RequestState.DOWNLOADING, Request.infohash.is_not(None))
        )

    def _current_copy(self, request: Request) -> Copy | None:
        return next((c for c in request.copies if c.id == request.copy_id), None)

    async def _download(self, session, request: Request, prefs: Preferences) -> None:
        copy = self._current_copy(request)
        if copy is None:
            await self._next_copy(session, request, None, "La copia scelta non c'è più")
            return
        status = await self.engine.status(request.infohash) if request.infohash else None
        if status is None:
            # Not started yet, or the server restarted: (re)add it when a slot is free.
            if request.infohash is None and await self._active_downloads(session) >= prefs.max_active_downloads:
                request.message = "In coda: altri film stanno arrivando"
                return
            try:
                request.infohash = await self.engine.add(copy.link, self._download_dir(request))
            except EngineError as error:
                await self._next_copy(session, request, copy, str(error))
                return
            request.message = "Mi collego a chi lo condivide"
            request.last_progress_at = self.clock()
            return

        if status.state == "error":
            await self._next_copy(session, request, copy, status.error or "Errore del download")
            return
        if status.has_metadata:
            try:
                if request.is_season:
                    request.size_bytes = await self._select_season_files(request, copy, status.files)
                else:
                    pick_film_file(status.files)
                    if suspicious(status.files):
                        raise BadCopy("Contiene programmi accanto al film")
                    request.size_bytes = status.total_bytes or request.size_bytes
            except BadCopy as error:
                await self._next_copy(session, request, copy, str(error))
                return

        now = self.clock()
        if status.progress > request.progress + 0.0005:
            request.last_progress_at = now
        request.progress = status.progress
        request.download_rate = status.download_rate
        request.peers = status.peers
        if status.finished:
            request.state = RequestState.IMPORTING
            request.message = "Lo sistemo nella libreria"
            request.download_rate = 0
            return
        request.message = self._progress_message(status)
        stalled_since = request.last_progress_at or request.created_at
        if now - stalled_since > timedelta(hours=prefs.stall_hours):
            await self._next_copy(session, request, copy, f"Ferma da {prefs.stall_hours:g} ore")

    @staticmethod
    def _progress_message(status: TorrentStatus) -> str:
        if not status.has_metadata:
            return "Cerco chi lo condivide"
        if status.peers == 0:
            return "In attesa di qualcuno che lo condivida"
        people = "persona" if status.peers == 1 else "persone"
        return f"Lo ricevi da {status.peers} {people}"

    async def _next_copy(self, session, request: Request, failed: Copy | None, reason: str) -> None:
        if failed is not None:
            failed.status, failed.failure = CopyStatus.FAILED, reason
        if request.infohash:
            await self.engine.remove(request.infohash, delete_files=True)
            request.infohash = None
        if request.is_season:
            candidate = self._next_season_copy(request)
        else:
            candidate = self._best_copy(request, await load_preferences(session))
        if candidate is not None:
            self._choose(request, candidate)
            request.message = f"{reason}: provo un'altra copia"
            return
        if request.is_season and any(e.state == EpisodeState.READY for e in request.episodes):
            # Some episodes are in already: finish with those, the others are listed as missing.
            request.copy_id = None
            request.state = RequestState.REFRESHING
            request.message = reason
            return
        if any(c.status == CopyStatus.NEW for c in request.copies):
            request.state = RequestState.NEEDS_PICK
            request.message = f"{reason}. Scegli un'altra copia"
            request.copy_id = None
            return
        self._fail(request, f"{reason}. Non restano altre copie")

    async def _import(self, session, request: Request) -> None:
        status = await self.engine.status(request.infohash) if request.infohash else None
        if status is None or not status.has_metadata:
            # The engine lost it (restart before the import): download again, files are rechecked.
            request.state = RequestState.DOWNLOADING
            return
        try:
            languages = await asyncio.to_thread(self._check_audio, request, status.files)
            target = await asyncio.to_thread(self._place, request, status.files)
        except BadCopy as error:
            await self._next_copy(session, request, self._current_copy(request), str(error))
            return
        except OSError as error:
            self._fail(request, f"Non riesco a scrivere nella cartella dei film: {error.strerror or error}")
            return
        self._placed(request, target, languages)

    def _placed(self, request: Request, target: Path, languages: list[str | None]) -> None:
        request.library_path = str(target)
        copy = self._current_copy(request)
        if copy is not None:
            copy.detail = {**copy.detail, "fileAudio": languages}
        request.seeding = True
        request.seeding_since = self.clock()
        request.state = RequestState.REFRESHING
        request.message = "Aggiorno Jellyfin"

    # -- another language for a film that is already there ---------------------------------------

    def _owned_film(self, request: Request) -> Path | None:
        path = self.services.settings.local_movie_path(request.replaces_path)
        return path if path is not None and path.is_file() else None

    def _language_problem(self, request: Request) -> str | None:
        """Why there is no point in receiving anything."""
        film = self._owned_film(request)
        if film is None:
            return "Non trovo il file del film che hai"
        if request.language in file_audio_languages(film):
            return f"Il tuo film ha già l'audio in {language_name(request.language)}"
        return None

    async def _import_language(self, session, request: Request) -> None:
        """Adds the audio of the copy received to the film in the library. It takes minutes, so it goes on by itself
        while the other requests move."""
        task = self._dubs.get(request.id)
        name = language_name(request.language)
        if task is None:
            status = await self.engine.status(request.infohash) if request.infohash else None
            if status is None or not status.has_metadata:
                request.state = RequestState.DOWNLOADING
                return
            film = self._owned_film(request)
            if film is None:
                self._fail(request, "Non trovo il file del film che hai")
                return
            base = self._download_dir(request)
            if shutil.disk_usage(base).free < film.stat().st_size * 1.1:
                self._fail(request, "Non c'è abbastanza spazio per scrivere il film con la nuova traccia")
                return
            other = base / pick_film_file(status.files).path
            task = asyncio.create_task(add_track(film, other, request.language, name, self._dub_output(request)))
            task.add_done_callback(lambda _: self.poke())
            self._dubs[request.id] = task
            request.message = f"Aggiungo l'audio in {name} al tuo film"
            return
        if not task.done():
            return
        del self._dubs[request.id]
        try:
            languages = task.result()
            target = await asyncio.to_thread(self._place_dubbed, request)
        except DifferentCut as error:
            self._dub_output(request).unlink(missing_ok=True)
            await self._next_copy(session, request, self._current_copy(request), str(error))
            return
        except DubError as error:
            self._dub_output(request).unlink(missing_ok=True)
            self._fail(request, str(error))
            return
        except OSError as error:
            self._fail(request, f"Non riesco a scrivere nella cartella dei film: {error.strerror or error}")
            return
        self._placed(request, target, languages)

    def _dub_output(self, request: Request) -> Path:
        return self._download_dir(request) / ".sala-traccia.mkv"

    def _place_dubbed(self, request: Request) -> Path:
        """The film with the new track, next to the old one, which then goes to the trash. It gets a name of its own:
        another program may still be sharing the old file and must not find a different one in its place."""
        film = self._owned_film(request)
        if film is None:
            raise DubError("Non trovo il file del film che hai")
        stem = f"{film.stem} - {language_name(request.language)}"
        if film.with_name(f"{stem}.mkv").exists():
            stem += f" {request.id}"
        target = film.with_name(f"{stem}.mkv")
        shutil.move(self._dub_output(request), target)
        for beside in list(film.parent.iterdir()):
            if extension(beside.name) in SUBTITLE_EXTENSIONS and beside.name.startswith(film.stem + "."):
                try:
                    link_or_copy(beside, film.with_name(stem + beside.name[len(film.stem) :]))
                except OSError:
                    log.warning("Subtitle %s not placed", beside)
        self._to_trash(film)
        return target

    async def _stop_dub(self, request_id: int) -> None:
        task = self._dubs.pop(request_id, None)
        if task is not None:
            task.cancel()
            await asyncio.gather(task, return_exceptions=True)

    def _check_audio(self, request: Request, files: list[TorrentFile]) -> list[str | None]:
        """The film's real audio languages. A copy without the language asked for is refused here, before it
        goes into the library."""
        found = file_audio_languages(self._download_dir(request) / pick_film_file(files).path)
        if request.language and found and None not in found and request.language not in found:
            raise BadCopy(f"Nel file non c'è l'audio in {language_name(request.language)}")
        return found

    def _place(self, request: Request, files: list[TorrentFile]) -> Path:
        settings = self.services.settings
        film = pick_film_file(files)
        base = self._download_dir(request)
        source = base / film.path
        if not source.exists():
            raise BadCopy("Il file del film non è dove dovrebbe")
        target = library_target(settings.movies_dir, request.title, request.year, request.tmdb_id, film)

        old = settings.local_movie_path(request.replaces_path) if request.replaces_path else None
        if old is not None and old.exists() and not old.samefile(source):
            self._to_trash(old)
        if target.exists() and not target.samefile(source):
            label = self._version_label(request)
            target = target.with_name(f"{target.stem} - {label}{target.suffix}")
        link_or_copy(source, target)

        folder = movie_folder_name(request.title, request.year, request.tmdb_id)
        for i, sub in enumerate(subtitle_files(files, film)):
            lang = self._subtitle_language(sub.path)
            name = f"{folder}{'.' + lang if lang else ''}{'.' + str(i) if i else ''}.{extension(sub.path)}"
            try:
                link_or_copy(base / sub.path, target.parent / name)
            except (OSError, FileExistsError):
                log.warning("Subtitle %s not placed", sub.path)
        return target

    def _version_label(self, request: Request) -> str:
        copy = self._current_copy(request)
        resolution = (copy.detail.get("resolution") if copy else None) or 0
        return "4K" if resolution >= 2160 else f"{resolution}p" if resolution else f"copia {request.id}"

    @staticmethod
    def _subtitle_language(path: str) -> str | None:
        for part in reversed(PurePosixPath(path).stem.lower().replace("_", ".").replace("-", ".").split(".")):
            if part in LANGUAGE_TOKENS:
                return LANGUAGE_TOKENS[part]
            if len(part) == 2 and part.isalpha() and part in LANGUAGE_TOKENS.values():
                return part
        return None

    def _to_trash(self, path: Path) -> None:
        """The old copy of a film: into the trash folder for 30 days, with its folder if it is left empty."""
        trash = self.services.settings.trash_dir / self.clock().strftime("%Y%m%d-%H%M%S")
        trash.mkdir(parents=True, exist_ok=True)
        (self.services.settings.trash_dir / ".ignore").touch()
        shutil.move(str(path), trash / path.name)
        try:
            path.parent.rmdir()
        except OSError:
            pass

    async def _sweep_trash(self) -> None:
        now = self.clock()
        if self._last_trash_sweep and now - self._last_trash_sweep < timedelta(hours=1):
            return
        self._last_trash_sweep = now
        trash = self.services.settings.trash_dir
        if not trash.is_dir():
            return
        cutoff = now - timedelta(days=self.services.settings.trash_days)
        for entry in trash.iterdir():
            try:
                stamp = datetime.strptime(entry.name, "%Y%m%d-%H%M%S")
            except ValueError:
                continue
            if stamp < cutoff:
                await asyncio.to_thread(shutil.rmtree, entry, True)

    async def _refresh(self, request: Request, prefs: Preferences) -> None:
        try:
            await self.services.jellyfin.refresh_movies()
            request.message = self._missing_audio_text(request, prefs)
            if self.services.library:
                self.services.library.forget()
        except Exception:
            request.message = "Jellyfin non ha risposto: il film comparirà alla prossima scansione"
        request.state = RequestState.READY
        request.finished_at = self.clock()

    def _missing_audio_text(self, request: Request, prefs: Preferences) -> str | None:
        """What the file turned out not to have. Nothing when a track does not say its language: it could be that."""
        copy = self._current_copy(request)
        found = (copy.detail.get("fileAudio") if copy else None) or []
        pair = prefs.for_language(request.language).language_pair(request.original_language)
        if not pair or not found or None in found:
            return None
        missing = [language_name(code) for code in pair if code not in found]
        return f"In Jellyfin, ma nel file manca l'audio in {' e in '.join(missing)}" if missing else None

    async def _share(self, request: Request, prefs: Preferences) -> None:
        status = await self.engine.status(request.infohash) if request.infohash else None
        since = request.seeding_since or self.clock()
        hours = (self.clock() - since).total_seconds() / 3600
        if status is not None and status.ratio < prefs.seed_ratio and hours < prefs.seed_hours:
            return
        copy = self._current_copy(request)
        # A season is not added again after a restart: until its files were chosen again it would start
        # receiving the whole pack.
        if status is None and request.infohash and copy and hours < prefs.seed_hours and not request.is_season:
            # The server restarted while sharing: add it again, libtorrent rechecks the files and goes on.
            try:
                await self.engine.add(copy.link, self._download_dir(request))
                return
            except EngineError:
                pass
        if request.infohash:
            # The film in the library is a hardlink (or a copy): removing the download keeps it.
            await self.engine.remove(request.infohash, delete_files=True)
        await asyncio.to_thread(shutil.rmtree, self._download_dir(request), True)
        request.seeding = False
        request.infohash = None

    def _fail(self, request: Request, message: str) -> None:
        request.state = RequestState.FAILED
        request.message = message
        request.finished_at = self.clock()
        request.download_rate = 0

    # -- actions from the API -----------------------------------------------------------------

    async def pick(self, session, request: Request, copy_id: int) -> None:
        async with self._lock:
            if request.state not in (RequestState.NEEDS_PICK, RequestState.DOWNLOADING):
                raise ActionError("wrong_state", "Questa richiesta non aspetta una scelta")
            copy = next((c for c in request.copies if c.id == copy_id), None)
            if copy is None:
                raise ActionError("not_found", "Copia non trovata")
            if copy.status == CopyStatus.FAILED:
                raise ActionError("copy_failed", "Questa copia non è andata, scegline un'altra")
            if request.infohash:
                await self.engine.remove(request.infohash, delete_files=True)
            self._choose(request, copy)
            await session.commit()
            self._publish(request)
        self.poke()

    async def cancel(self, session, request: Request) -> None:
        async with self._lock:
            if request.state in RequestState.DONE:
                raise ActionError("wrong_state", "Questa richiesta è già finita")
            await self._stop_dub(request.id)
            if request.infohash:
                await self.engine.remove(request.infohash, delete_files=True)
            await asyncio.to_thread(shutil.rmtree, self._download_dir(request), True)
            request.infohash = None
            request.seeding = False
            request.state = RequestState.CANCELLED
            request.message = None
            request.finished_at = self.clock()
            await session.commit()
            self._publish(request)

    async def retry(self, session, request: Request) -> None:
        async with self._lock:
            missing = [e for e in request.episodes if e.state == EpisodeState.MISSING]
            retryable = request.state in (RequestState.FAILED, RequestState.CANCELLED) or (
                request.state == RequestState.READY and missing
            )
            if not retryable:
                raise ActionError("wrong_state", "Si può riprovare solo una richiesta non riuscita")
            for episode in missing:
                episode.state = EpisodeState.WANTED
            if request.seeding and request.infohash:
                await self.engine.remove(request.infohash, delete_files=True)
                request.seeding, request.infohash = False, None
            request.state = RequestState.QUEUED
            request.message = None
            request.finished_at = None
            request.copy_id = None
            await session.commit()
            self._publish(request)
        self.poke()
