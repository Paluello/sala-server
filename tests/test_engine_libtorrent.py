"""The real engine, on a torrent made here from a local file (no network needed)."""

import asyncio
from pathlib import Path

import pytest

lt = pytest.importorskip("libtorrent")

from sala_server.engine import LibtorrentEngine, magnet_infohash  # noqa: E402


def make_torrent(folder: Path) -> tuple[bytes, Path]:
    film = folder / "Film.2020.1080p" / "Film.2020.1080p.mkv"
    film.parent.mkdir(parents=True)
    film.write_bytes(b"\x1a\x45\xdf\xa3" + b"0" * (512 * 1024))
    storage = lt.file_storage()
    lt.add_files(storage, str(film.parent))
    creator = lt.create_torrent(storage)
    lt.set_piece_hashes(creator, str(folder))
    return lt.bencode(creator.generate()), film


async def test_add_check_and_seed(tmp_path: Path, monkeypatch):
    data, film = make_torrent(tmp_path / "downloads")
    engine = LibtorrentEngine(tmp_path / "state", listen_port=0)

    async def fake_bytes(url: str) -> bytes:
        return data

    monkeypatch.setattr(engine, "_torrent_bytes", fake_bytes)
    try:
        infohash = await engine.add("http://source.local/1.torrent", tmp_path / "downloads")
        assert len(infohash) == 40
        status = None
        for _ in range(100):
            status = await engine.status(infohash)
            if status and status.finished:
                break
            await asyncio.sleep(0.05)
        assert status is not None and status.finished, status
        assert [f.path for f in status.files] == ["Film.2020.1080p/Film.2020.1080p.mkv"]
        await engine.set_limits(1000, 100)
        await engine.pause()
        await engine.resume()
        await engine.remove(infohash, delete_files=False)
        assert await engine.status(infohash) is None
        assert film.exists()
    finally:
        await engine.close()


def test_magnet_infohash():
    assert magnet_infohash("magnet:?xt=urn:btih:ABCDEF0123456789ABCDEF0123456789ABCDEF01&dn=x") == (
        "abcdef0123456789abcdef0123456789abcdef01"
    )
    assert magnet_infohash("magnet:?xt=urn:btih:" + "A" * 32) == "00" * 20
    assert magnet_infohash("http://x") is None


async def test_only_wanted_files(tmp_path: Path, monkeypatch):
    """A season pack where only one episode is wanted: the torrent is done once that file is there."""
    folder = tmp_path / "downloads" / "Show.S01"
    folder.mkdir(parents=True)
    for n in (1, 2):
        (folder / f"Show.S01E0{n}.mkv").write_bytes(bytes([n]) * (512 * 1024))
    storage = lt.file_storage()
    lt.add_files(storage, str(folder))
    creator = lt.create_torrent(storage)
    lt.set_piece_hashes(creator, str(tmp_path / "downloads"))
    data = lt.bencode(creator.generate())
    (folder / "Show.S01E02.mkv").unlink()

    engine = LibtorrentEngine(tmp_path / "state", listen_port=0)

    async def fake_bytes(url: str) -> bytes:
        return data

    monkeypatch.setattr(engine, "_torrent_bytes", fake_bytes)
    try:
        infohash = await engine.add("http://source.local/2.torrent", tmp_path / "downloads")
        status = None
        for _ in range(100):
            status = await engine.status(infohash)
            if status and status.has_metadata:
                break
            await asyncio.sleep(0.05)
        await engine.set_wanted_files(infohash, {"Show.S01/Show.S01E01.mkv"})
        for _ in range(100):
            status = await engine.status(infohash)
            if status and status.finished:
                break
            await asyncio.sleep(0.05)
        assert status is not None and status.finished, status
        assert not (folder / "Show.S01E02.mkv").exists()
    finally:
        await engine.close()
