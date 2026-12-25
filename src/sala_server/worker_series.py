"""The worker's steps for a season of a series.

A season request wants some episodes. Sala searches for the season (packs and single episodes),
picks the copy that brings the most of them, receives only the files of the wanted episodes, files
each one into the series folder Jellyfin reads, and goes on with the next copy while episodes are
still missing and someone shares them.
"""

from __future__ import annotations

import asyncio
import logging
import math
from pathlib import Path

from sqlalchemy import select

from sala_server.clients.torznab import SourceError
from sala_server.episodes import covers, episode_files, episode_in_file, missing_text, parse_episode_ref
from sala_server.models import Copy, CopyStatus, Episode, EpisodeState, Request, RequestState, Source
from sala_server.naming import (
    SUBTITLE_EXTENSIONS,
    BadCopy,
    TorrentFile,
    episode_file_stem,
    extension,
    link_or_copy,
    season_folder_name,
    series_folder_name,
    suspicious,
)
from sala_server.preferences import Preferences
from sala_server.scoring import ScoredCopy, language_name, score_copy

log = logging.getLogger(__name__)

MAX_COPIES = 30


def wanted_numbers(request: Request) -> set[int]:
    return {e.episode for e in request.episodes if e.state == EpisodeState.WANTED}


def copy_covers(request: Request, title: str) -> set[int]:
    return covers(parse_episode_ref(title), request.season or 0, wanted_numbers(request))


def episodes_in_copy(request: Request, title: str) -> int:
    """How many episodes a copy holds, to judge its size per episode."""
    ref = parse_episode_ref(title)
    per_season = request.episode_total or max(len(request.episodes), 1)
    if ref.is_episode:
        return len(ref.episodes)
    if ref.complete_series:
        return per_season * max(request.show_seasons or 1, 1)
    return per_season * max(len(ref.seasons), 1)


def rank_season_copies(request: Request, found, prefs: Preferences) -> list[tuple[ScoredCopy, set[int]]]:
    """Copies that bring at least one wanted episode, best first, with the episodes each brings."""
    wanted = wanted_numbers(request)
    seen: set[str] = set()
    ranked: list[tuple[ScoredCopy, set[int]]] = []
    for c in sorted(found, key=lambda c: c.seeders, reverse=True):
        key = (c.infohash or "").lower() or c.link or c.title
        if key in seen:
            continue
        seen.add(key)
        brings = copy_covers(request, c.title)
        if not brings:
            continue
        scored = score_copy(c, prefs, request.original_language, None, episodes=episodes_in_copy(request, c.title))
        ref = parse_episode_ref(c.title)
        if brings == wanted and len(wanted) > 1:
            scored.reasons.insert(0, "Tutti gli episodi che mancano")
        elif ref.is_pack:
            scored.reasons.insert(0, "Stagione intera")
        else:
            scored.reasons.insert(0, "Episodio " + missing_text(request.season or 0, sorted(brings)))
        if len(brings) < len(wanted) and len(wanted) > 1:
            scored.problems.append(f"Porta {len(brings)} dei {len(wanted)} episodi che mancano")
        ranked.append((scored, brings))
    ranked.sort(
        key=lambda pair: (
            pair[0].auto_ok,
            # Fewer copies for the same season: lists one or two packs before many single episodes.
            math.floor(len(pair[1]) / max(len(wanted), 1) * 4),
            pair[0].score,
            pair[0].copy.seeders,
        ),
        reverse=True,
    )
    return ranked


class SeasonSteps:
    """Mixed into Worker: everything here uses its engine, services, clock and helpers."""

    async def _search_season(self, session, request: Request, prefs: Preferences) -> None:
        from sala_server.routes.settings import source_config

        request.state = RequestState.SEARCHING
        request.message = "Cerco chi la condivide"
        wanted = sorted(wanted_numbers(request))
        if not wanted:
            request.state = RequestState.REFRESHING
            return
        sources = list(await session.scalars(select(Source).where(Source.enabled.is_(True)).order_by(Source.id)))
        if not sources:
            self._fail(request, "Non c'è nessuna fonte nelle impostazioni del server")
            return
        # Saved before asking the sources: they can take longer than the others wait for the database.
        await session.commit()
        try:
            found, errors = await self.services.torznab.search_all_seasons(
                [source_config(s) for s in sources],
                tvdb_id=request.tvdb_id,
                imdb_id=request.imdb_id,
                title=request.original_title or request.title,
                season=request.season or 0,
                episodes=wanted if len(wanted) <= 3 else None,
            )
        except SourceError as error:
            found, errors = [], {"": str(error)}
        ranked = rank_season_copies(request, found, prefs)
        for old in list(request.copies):
            await session.delete(old)
        await session.flush()
        request.copies = []
        for rank, (scored, brings) in enumerate(ranked[:MAX_COPIES]):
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
                        "reasons": scored.reasons,
                        "problems": scored.problems,
                        "episodes": sorted(brings),
                    },
                )
            )
        await session.flush()
        if not request.copies:
            broken = f" ({len(errors)} fonti non rispondono)" if errors else ""
            self._fail(request, "Nessuno la condivide adesso" + broken)
            return
        best = next((c for c in request.copies if c.auto_ok), None)
        if best is None:
            request.state = RequestState.NEEDS_PICK
            request.message = "Ti serve una scelta: nessuna copia va bene da sola"
            return
        self._choose(request, best)

    def _next_season_copy(self, request: Request) -> Copy | None:
        """A copy not tried yet that brings at least one episode still missing."""
        wanted = wanted_numbers(request)
        for c in request.copies:
            if c.status == CopyStatus.NEW and c.auto_ok and set(c.detail.get("episodes") or []) & wanted:
                return c
        return None

    def _season_files(self, request: Request, copy: Copy, files: list[TorrentFile]) -> dict[int, TorrentFile]:
        """Wanted episode -> its file in the download. Raises BadCopy when none is there."""
        if suspicious(files):
            raise BadCopy("Contiene programmi accanto agli episodi")
        found = episode_files(files, parse_episode_ref(copy.title))
        season = request.season or 0
        out = {e: files[i] for (s, e), i in found.items() if s == season and e in wanted_numbers(request)}
        if not out:
            raise BadCopy("Non contiene gli episodi che mancano")
        return out

    async def _select_season_files(self, request: Request, copy: Copy, files: list[TorrentFile]) -> int:
        """Tells the engine to receive only the wanted episodes (and their subtitles). Returns their size."""
        chosen = self._season_files(request, copy, files)
        paths = {f.path for f in chosen.values()}
        paths |= {s.path for s in self._season_subtitles(request, copy, files, set(chosen))}
        await self.engine.set_wanted_files(request.infohash, paths)
        return sum(f.size for f in files if f.path in paths)

    def _season_subtitles(
        self, request: Request, copy: Copy, files: list[TorrentFile], episodes: set[int]
    ) -> list[TorrentFile]:
        pack = parse_episode_ref(copy.title)
        out = []
        for f in files:
            if extension(f.path) not in SUBTITLE_EXTENSIONS:
                continue
            where = episode_in_file(f.path, pack)
            if where and where[0] == (request.season or 0) and set(where[1]) & episodes:
                out.append(f)
        return out

    def _series_dir(self, request: Request) -> Path:
        settings = self.services.settings
        existing = settings.local_series_path(request.series_path) if request.series_path else None
        if existing is not None and existing.is_dir():
            return existing
        return settings.series_dir / series_folder_name(request.title, request.year, request.tmdb_id)

    @staticmethod
    def _season_dir(series_dir: Path, season: int) -> Path:
        """The season folder already there ("Season 1", "Stagione 1", "S01"), else "Season 01"."""
        if series_dir.is_dir():
            for entry in sorted(series_dir.iterdir()):
                if not entry.is_dir():
                    continue
                ref = parse_episode_ref(entry.name)
                if ref.seasons == (season,) and not ref.is_episode:
                    return entry
                if season == 0 and entry.name.lower() in ("specials", "speciali", "season 00", "season 0"):
                    return entry
        return series_dir / season_folder_name(season)

    def _place_season(self, request: Request, copy: Copy, files: list[TorrentFile]) -> list[int]:
        """Hardlinks every wanted episode the download brought into the series folder. Returns the episodes placed."""
        chosen = self._season_files(request, copy, files)
        base = self._download_dir(request)
        season = request.season or 0
        season_dir = self._season_dir(self._series_dir(request), season)
        pack = parse_episode_ref(copy.title)
        by_number = {e.episode: e for e in request.episodes}
        placed: list[int] = []
        done_paths: dict[str, Path] = {}
        for number, f in sorted(chosen.items()):
            source = base / f.path
            if not source.exists():
                continue
            if f.path in done_paths:  # one file with two episodes
                target = done_paths[f.path]
            else:
                where = episode_in_file(f.path, pack)
                numbers = [n for n in (where[1] if where else (number,)) if n in by_number] or [number]
                stem = episode_file_stem(request.title, season, numbers)
                target = season_dir / f"{stem}.{extension(f.path)}"
                if target.exists() and not target.samefile(source):
                    target = target.with_name(f"{stem} - copia {request.id}{target.suffix}")
                link_or_copy(source, target)
                done_paths[f.path] = target
                for i, sub in enumerate(
                    s for s in self._season_subtitles(request, copy, files, set(numbers)) if (base / s.path).exists()
                ):
                    lang = self._subtitle_language(sub.path)
                    name = f"{stem}{'.' + lang if lang else ''}{'.' + str(i) if i else ''}.{extension(sub.path)}"
                    try:
                        link_or_copy(base / sub.path, season_dir / name)
                    except (OSError, FileExistsError):
                        log.warning("Subtitle %s not placed", sub.path)
            episode: Episode = by_number[number]
            episode.state = EpisodeState.READY
            episode.library_path = str(target)
            placed.append(number)
        if not placed:
            raise BadCopy("Gli episodi non sono dove dovrebbero")
        return placed

    async def _import_season(self, session, request: Request) -> None:
        status = await self.engine.status(request.infohash) if request.infohash else None
        if status is None or not status.has_metadata:
            request.state = RequestState.DOWNLOADING
            return
        copy = self._current_copy(request)
        try:
            placed = await asyncio.to_thread(self._place_season, request, copy, status.files)
        except BadCopy as error:
            await self._next_copy(session, request, copy, str(error))
            return
        except OSError as error:
            self._fail(request, f"Non riesco a scrivere nella cartella delle serie: {error.strerror or error}")
            return
        request.library_path = str(self._series_dir(request))
        log.info("Request %s: placed episodes %s", request.id, placed)
        following = self._next_season_copy(request)
        if following is not None:
            # This copy did its part: the episodes are hardlinked, so the download can go.
            await self.engine.remove(request.infohash, delete_files=True)
            request.infohash = None
            ready = sum(1 for e in request.episodes if e.state == EpisodeState.READY)
            self._choose(request, following)
            request.message = f"{ready} episodi pronti, cerco gli altri"
            return
        request.seeding = True
        request.seeding_since = self.clock()
        request.state = RequestState.REFRESHING
        request.message = "Aggiorno Jellyfin"

    async def _refresh_season(self, request: Request) -> None:
        missing = sorted(e.episode for e in request.episodes if e.state == EpisodeState.WANTED)
        for e in request.episodes:
            if e.state == EpisodeState.WANTED:
                e.state = EpisodeState.MISSING
        try:
            await self.services.jellyfin.refresh_series()
            request.message = None
        except Exception:
            request.message = "Jellyfin non ha risposto: gli episodi compariranno alla prossima scansione"
        if missing:
            note = f"Mancano {missing_text(request.season or 0, missing)}: nessuno li condivide adesso"
            request.message = note if request.message is None else f"{note}. {request.message}"
        request.state = RequestState.READY
        request.finished_at = self.clock()
