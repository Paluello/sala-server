"""Sala-server's bridge in front of a pretend Jellyfin, for the tests of the app's end. Writes what they need as JSON."""

import asyncio
import json
import re
import sys
import tempfile
from pathlib import Path

from sala_server.bridge import Bridge
from sala_server.config import Settings

FILM = 60_000_000
BLOCK = bytes(range(256)) * 256
serving = 0


async def handle(reader, writer):
    """GET /film with Range, and GET /serving: how many films are being sent right now."""
    global serving
    try:
        while True:
            head = (await reader.readuntil(b"\r\n\r\n")).decode()
            if head.startswith("GET /serving"):
                body = str(serving).encode()
                writer.write(b"HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\n" % len(body) + body)
                await writer.drain()
                continue
            found = re.search(r"range: bytes=(\d+)-(\d*)", head, re.I)
            start = int(found[1]) if found else 0
            end = int(found[2]) if found and found[2] else FILM - 1
            status = "206 Partial Content" if found else "200 OK"
            writer.write(
                f"HTTP/1.1 {status}\r\nContent-Length: {end - start + 1}\r\nAccept-Ranges: bytes\r\n"
                f"Content-Range: bytes {start}-{end}/{FILM}\r\n\r\n".encode()
            )
            serving += 1
            try:
                position = start
                while position <= end:
                    offset = position % len(BLOCK)
                    piece = BLOCK[offset : offset + end - position + 1]
                    writer.write(piece)
                    await writer.drain()
                    position += len(piece)
            finally:
                serving -= 1
    except (ConnectionError, asyncio.IncompleteReadError):
        pass
    finally:
        writer.close()


async def main(out: Path) -> None:
    listener = await asyncio.start_server(handle, "127.0.0.1", 0)
    port = listener.sockets[0].getsockname()[1]
    folder = Path(tempfile.mkdtemp())
    bridge = Bridge(
        Settings(
            movies_dir=folder / "films",
            downloads_dir=folder / "films/.sala-download",
            data_dir=folder / "data",
            jellyfin_url=f"http://127.0.0.1:{port}",
            port=port,
            bridge_port=0,
        )
    )
    await bridge.start()
    out.write_text(json.dumps({**bridge.info(), "code": bridge.new_pair_code()}))
    await asyncio.Event().wait()


asyncio.run(main(Path(sys.argv[1])))
