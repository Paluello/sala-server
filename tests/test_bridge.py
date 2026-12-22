"""The iroh bridge, end to end on this machine: a client endpoint reaches a local HTTP server through it."""

from __future__ import annotations

import asyncio
import ctypes
import json
import time

import iroh
import pytest
from httpx import ASGITransport, AsyncClient

from sala_server.app import create_app
from sala_server.bridge import ALPN, MAX_SPEED_BYTES, Bridge, encode_frame, read_frame
from sala_server.config import Settings


class FilmServer:
    """Sends an endless film to whoever connects, and counts who is still being served."""

    def __init__(self) -> None:
        self.serving = 0
        self.left = asyncio.Event()
        self.requests: list[bytes] = []

    async def handle(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        self.serving += 1
        try:
            self.requests.append(await reader.readuntil(b"\r\n\r\n"))
            while True:
                writer.write(b"film" * 4096)
                await writer.drain()
        except (ConnectionError, asyncio.IncompleteReadError):
            pass
        finally:
            self.serving -= 1
            self.left.set()
            writer.close()


@pytest.fixture
async def film():
    server = FilmServer()
    listener = await asyncio.start_server(server.handle, "127.0.0.1", 0)
    server.port = listener.sockets[0].getsockname()[1]
    yield server
    listener.close()


def settings_for(tmp_path, port: int = 1) -> Settings:
    return Settings(
        movies_dir=tmp_path / "films",
        downloads_dir=tmp_path / "films/.sala-download",
        data_dir=tmp_path / "data",
        jellyfin_url=f"http://127.0.0.1:{port}",
        bridge_port=0,
    )


@pytest.fixture
async def bridge(tmp_path, film):
    bridge = Bridge(settings_for(tmp_path, film.port), offline=True)
    await bridge.start()
    assert bridge.status == "online", bridge.error
    yield bridge
    await bridge.stop()


@pytest.fixture
async def connection(bridge):
    client = await iroh.Endpoint.bind(iroh.EndpointOptions(preset=iroh.preset_n0_disable_relay()))
    ticket = iroh.EndpointTicket.from_string(bridge.ticket)
    yield await client.connect(ticket.endpoint_addr(), ALPN)
    await client.close()


async def ask(connection, header: dict, body: bytes = b""):
    stream = await connection.open_bi()
    await stream.send().write_all(encode_frame(header) + body)
    reply, rest = await asyncio.wait_for(read_frame(stream.recv()), 10)
    return stream, reply, rest


async def test_a_film_goes_through_and_stops_when_the_player_jumps(bridge, connection, film):
    request = b"GET /film HTTP/1.1\r\nRange: bytes=100-\r\n\r\n"
    stream, reply, rest = await ask(connection, {"token": bridge.token, "target": "jellyfin"}, request)
    assert reply == {"ok": True}
    received = len(rest)
    while received < 3_000_000:
        received += len(await asyncio.wait_for(stream.recv().read(65536), 10))
    assert film.requests == [request]
    assert film.serving == 1
    # The player jumps ahead: it drops the stream without closing its own side.
    await stream.recv().stop(0)
    await asyncio.wait_for(film.left.wait(), 5)
    assert film.serving == 0


async def test_bytes_reach_iroh_without_a_loop(bridge):
    """Its bindings copied them one by one in Python: 64 KB took milliseconds, and films from outside were slow."""
    from iroh import iroh_ffi

    data = bytes(range(256)) * 4096
    start = time.perf_counter()
    for _ in range(20):
        with iroh_ffi._UniffiRustBuffer.alloc_with_builder() as builder:
            builder.write(b"ab")
            builder.write(b"")
            builder.write(data)
            buffer = builder.finalize()
        assert ctypes.string_at(buffer.data, buffer.len) == b"ab" + data
        buffer.free()
    assert time.perf_counter() - start < 1


async def test_speed_sends_what_was_asked_up_to_a_limit(bridge, connection):
    for wanted, expected in ((200_000, 200_000), (10**12, MAX_SPEED_BYTES), ("tanto", 0), (-1, 0)):
        header = {"token": bridge.token, "target": "speed", "bytes": wanted}
        stream, reply, rest = await ask(connection, header)
        assert reply == {"ok": True, "bytes": expected}
        received = len(rest)
        while data := await asyncio.wait_for(stream.recv().read(1 << 20), 10):
            received += len(data)
        assert received == expected


async def test_without_the_token_nothing_opens(bridge, connection, film):
    for target in ("jellyfin", "server", "speed"):
        for token in ("nope", "perché", ""):
            _, reply, _ = await ask(connection, {"token": token, "target": target, "bytes": 10})
            assert reply["ok"] is False
    _, reply, _ = await ask(connection, {"token": bridge.token, "target": "router"})
    assert reply["ok"] is False
    assert film.requests == []


async def test_a_pair_code_gives_the_token_once(bridge, connection):
    code = bridge.new_pair_code()
    for expected in (True, False):
        _, reply, _ = await ask(connection, {"token": code.lower(), "target": "pair"})
        assert reply["ok"] is expected
        assert reply.get("token") == (bridge.token if expected else None)


async def test_connected_devices_are_listed(bridge, connection):
    await ask(connection, {"token": bridge.token, "target": "speed", "bytes": 1})
    assert [c["relay"] for c in bridge.connections()] == [False]


def test_the_identity_survives_a_restart(tmp_path):
    first, second = Bridge(settings_for(tmp_path)), Bridge(settings_for(tmp_path))
    assert (first.secret_key, first.token) == (second.secret_key, second.token)
    path = tmp_path / "data/bridge.json"
    assert path.stat().st_mode & 0o777 == 0o600
    assert json.loads(path.read_text())["token"] == first.token


async def test_a_busy_port_falls_back_to_another(tmp_path):
    first = Bridge(settings_for(tmp_path / "a"), offline=True)
    await first.start()
    port = int(first.endpoint.bound_sockets()[0].rsplit(":", 1)[1])
    second = Bridge(settings_for(tmp_path / "b").model_copy(update={"bridge_port": port}), offline=True)
    await second.start()
    assert (first.status, second.status) == ("online", "online")
    await first.stop()
    await second.stop()


async def test_the_pair_page_shows_a_qr(tmp_path, bridge):
    app = create_app(settings_for(tmp_path), start_worker=False)
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as client:
        off = await client.get("/pair")
        app.state.bridge = bridge
        page = await client.get("/pair")
    assert "<svg" not in off.text and "non è" in off.text
    assert page.status_code == 200
    assert "<svg" in page.text and "sala://pair?t=" in page.text
    assert page.headers["cache-control"] == "no-store"
