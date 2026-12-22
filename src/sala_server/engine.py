"""The BitTorrent engine inside the container (libtorrent), behind a small interface the worker uses.

Tests use a fake engine with the same methods; libtorrent is imported only by the real one.
"""

from __future__ import annotations

import asyncio
import logging
import re
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Protocol

import httpx

from sala_server.naming import TorrentFile

log = logging.getLogger(__name__)

BTIH = re.compile(r"xt=urn:btih:([0-9a-fA-F]{40}|[A-Za-z2-7]{32})")


class EngineError(Exception):
    pass


@dataclass
class TorrentStatus:
    infohash: str
    state: str  # "metadata", "checking", "downloading", "seeding", "paused", "error"
    progress: float = 0.0  # 0..1
    total_bytes: int = 0
    done_bytes: int = 0
    uploaded_bytes: int = 0
    download_rate: int = 0  # bytes/s
    upload_rate: int = 0
    peers: int = 0
    seeders: int = 0
    files: list[TorrentFile] = field(default_factory=list)
    error: str | None = None

    @property
    def has_metadata(self) -> bool:
        return bool(self.files)

    @property
    def finished(self) -> bool:
        return self.state == "seeding" or (self.has_metadata and self.progress >= 1.0)

    @property
    def ratio(self) -> float:
        return self.uploaded_bytes / self.total_bytes if self.total_bytes else 0.0


class TorrentEngine(Protocol):
    async def add(self, link: str, save_path: Path) -> str: ...
    async def status(self, infohash: str) -> TorrentStatus | None: ...
    async def remove(self, infohash: str, delete_files: bool) -> None: ...
    async def set_wanted_files(self, infohash: str, paths: set[str]) -> None: ...
    async def set_limits(self, download_kbps: int, upload_kbps: int) -> None: ...
    async def pause(self) -> None: ...
    async def resume(self) -> None: ...
    async def close(self) -> None: ...


def magnet_infohash(link: str) -> str | None:
    match = BTIH.search(link)
    if not match:
        return None
    value = match.group(1)
    if len(value) == 32:  # base32 form
        import base64

        value = base64.b32decode(value.upper()).hex()
    return value.lower()


STATES = {
    0: "checking",  # checking_files (unused in 2.x, kept for safety)
    1: "checking",  # checking_files
    2: "metadata",  # downloading_metadata
    3: "downloading",
    4: "seeding",  # finished
    5: "seeding",
    6: "checking",  # allocating
    7: "checking",  # checking_resume_data
}


class LibtorrentEngine:
    """One libtorrent session for the whole server. Calls are cheap and run in a thread to stay off the loop."""

    def __init__(self, state_dir: Path, listen_port: int = 6881, http: httpx.AsyncClient | None = None) -> None:
        import libtorrent as lt

        self.lt = lt
        self.state_dir = state_dir
        self.state_dir.mkdir(parents=True, exist_ok=True)
        self.http = http or httpx.AsyncClient(timeout=30, follow_redirects=False)
        settings = {
            "listen_interfaces": f"0.0.0.0:{listen_port},[::]:{listen_port}",
            "enable_dht": True,
            "enable_lsd": True,
            "enable_upnp": False,
            "enable_natpmp": False,
            "alert_mask": lt.alert_category.error | lt.alert_category.status,
            "user_agent": "Sala-server",
        }
        self.session = lt.session(settings)
        self.handles: dict[str, object] = {}

    async def _torrent_bytes(self, url: str) -> bytes:
        """A .torrent link from a source. Some sources answer with a redirect to a magnet link."""
        for _ in range(5):
            try:
                response = await self.http.get(url)
            except httpx.HTTPError as error:
                raise EngineError("Non riesco a scaricare il file della copia") from error
            if response.is_redirect:
                url = response.headers.get("location", "")
                if url.startswith("magnet:"):
                    raise _Magnet(url)
                continue
            if response.status_code >= 400:
                raise EngineError(f"La fonte ha risposto HTTP {response.status_code}")
            return response.content
        raise EngineError("Troppi rimandi")

    async def add(self, link: str, save_path: Path) -> str:
        lt = self.lt
        save_path.mkdir(parents=True, exist_ok=True)
        try:
            if link.startswith("magnet:"):
                params = lt.parse_magnet_uri(link)
            else:
                try:
                    data = await self._torrent_bytes(link)
                    params = lt.add_torrent_params()
                    params.ti = lt.torrent_info(lt.bdecode(data))
                except _Magnet as magnet:
                    params = lt.parse_magnet_uri(magnet.link)
        except RuntimeError as error:
            raise EngineError("Il file della copia non è valido") from error
        params.save_path = str(save_path)
        handle = await asyncio.to_thread(self.session.add_torrent, params)
        infohash = str(handle.info_hashes().get_best()) if hasattr(handle, "info_hashes") else str(handle.info_hash())
        self.handles[infohash.lower()] = handle
        return infohash.lower()

    def _status(self, infohash: str) -> TorrentStatus | None:
        handle = self.handles.get(infohash)
        if handle is None or not handle.is_valid():
            return None
        s = handle.status()
        files: list[TorrentFile] = []
        info = handle.torrent_file()
        if info is not None:
            storage = info.layout() if hasattr(info, "layout") else info.files()
            pad = getattr(storage, "flag_pad_file", 0)
            files = [
                TorrentFile(storage.file_path(i).replace("\\", "/"), storage.file_size(i))
                for i in range(storage.num_files())
                if not (pad and storage.file_flags(i) & pad)
            ]
        state = STATES.get(int(s.state), "downloading")
        if s.errc.value():
            state = "error"
        elif getattr(s, "flags", 0) & self.lt.torrent_flags.paused:
            state = "paused"
        return TorrentStatus(
            infohash=infohash,
            state=state,
            progress=float(s.progress),
            total_bytes=int(s.total_wanted),
            done_bytes=int(s.total_wanted_done),
            uploaded_bytes=int(s.all_time_upload),
            download_rate=int(s.download_rate),
            upload_rate=int(s.upload_rate),
            peers=int(s.num_peers),
            seeders=int(s.num_seeds),
            files=files,
            error=s.errc.message() if s.errc.value() else None,
        )

    async def status(self, infohash: str) -> TorrentStatus | None:
        return await asyncio.to_thread(self._status, infohash.lower())

    async def remove(self, infohash: str, delete_files: bool) -> None:
        handle = self.handles.pop(infohash.lower(), None)
        if handle is None:
            return
        flags = self.lt.session.delete_files if delete_files else 0
        await asyncio.to_thread(self.session.remove_torrent, handle, flags)

    def _set_wanted_files(self, infohash: str, paths: set[str]) -> None:
        handle = self.handles.get(infohash)
        if handle is None or not handle.is_valid():
            return
        info = handle.torrent_file()
        if info is None:
            return
        storage = info.layout() if hasattr(info, "layout") else info.files()
        priorities = [4 if storage.file_path(i).replace("\\", "/") in paths else 0 for i in range(storage.num_files())]
        if list(handle.get_file_priorities()) != priorities:
            handle.prioritize_files(priorities)

    async def set_wanted_files(self, infohash: str, paths: set[str]) -> None:
        """Only these files of the torrent are received (the episodes asked for out of a season pack)."""
        await asyncio.to_thread(self._set_wanted_files, infohash.lower(), paths)

    async def set_limits(self, download_kbps: int, upload_kbps: int) -> None:
        await asyncio.to_thread(
            self.session.apply_settings,
            {"download_rate_limit": download_kbps * 1024, "upload_rate_limit": upload_kbps * 1024},
        )

    async def pause(self) -> None:
        await asyncio.to_thread(self.session.pause)

    async def resume(self) -> None:
        await asyncio.to_thread(self.session.resume)

    async def close(self) -> None:
        started = time.monotonic()
        self.session.pause()
        log.info("Torrent engine stopped in %.1fs", time.monotonic() - started)


class _Magnet(Exception):
    def __init__(self, link: str) -> None:
        self.link = link
