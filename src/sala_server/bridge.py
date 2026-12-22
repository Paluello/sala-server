"""Bridge: the Sala app reaches this server and Jellyfin from outside the house through iroh, with
nothing to open on the router and no VPN. Same design as Jade-Server's bridge, with its own name
(ALPN), identity and port, so the two can live on the same NAS.

Sala-server is an iroh endpoint with a fixed identity (kept in the data folder). The app learns its
ticket and a secret token once, from GET /api/v1/bridge at home or from the QR on /pair. It then opens
one stream per TCP connection: the first frame names the target and carries the token, then the bytes
go back and forth untouched. Jellyfin still asks for its own login on top of this.

Targets:
- "jellyfin" and "server": a TCP connection to one or the other. A player that jumps ahead drops its
  connection and opens another with a Range header, so a dropped stream must stop reading at once.
- "pair": a one-time code from /pair in place of the token; the answer carries the token.
- "speed": the server sends "bytes" bytes and closes. The app times them to choose the quality of a
  film before it starts: a relay may carry far less than a film needs.
"""

from __future__ import annotations

import asyncio
import ctypes
import json
import logging
import secrets
import struct
import time
from pathlib import Path
from urllib.parse import urlsplit

from sala_server.config import Settings

ALPN = b"sala/bridge/1"
MAX_HEADER = 16 * 1024
CHUNK = 64 * 1024
PAIR_SECONDS = 10 * 60
MAX_SPEED_BYTES = 16 * 1024 * 1024

log = logging.getLogger(__name__)


def quick_writes() -> None:
    """iroh's Python bindings (1.2) hand bytes to Rust one at a time in a Python loop: a whole CPU core for 66 Mbps,
    much less on a NAS, with the rest of the server waiting. The same copy in one go."""
    from iroh import iroh_ffi

    builder = getattr(iroh_ffi, "_UniffiRustBufferBuilder", None)
    if builder is None or not hasattr(builder, "_reserve"):
        log.warning("Bridge: iroh's bindings have changed, films from outside may be slow")
        return

    def write(self, value) -> None:
        with self._reserve(len(value)):
            if value:
                start = ctypes.addressof(self.rbuf.data.contents) + self.rbuf.len
                ctypes.memmove(start, bytes(value), len(value))

    builder.write = write


def encode_frame(payload: dict) -> bytes:
    body = json.dumps(payload).encode()
    return struct.pack(">I", len(body)) + body


async def read_frame(recv) -> tuple[dict, bytes]:
    """The first frame of a stream and any bytes that came after it."""
    buffer = b""
    while True:
        if len(buffer) >= 4:
            (length,) = struct.unpack(">I", buffer[:4])
            if length > MAX_HEADER:
                raise ValueError("header too large")
            if len(buffer) >= 4 + length:
                return json.loads(buffer[4 : 4 + length]), buffer[4 + length :]
        data = await recv.read(CHUNK)
        if not data:
            raise ConnectionError("stream closed before the header")
        buffer += bytes(data)


def target_address(url: str, default_port: int) -> tuple[str, int]:
    parts = urlsplit(url)
    port = parts.port or (443 if parts.scheme == "https" else default_port)
    return parts.hostname or "127.0.0.1", port


class Bridge:
    def __init__(self, settings: Settings, *, offline: bool = False) -> None:
        self.settings = settings
        # Tests: no relays and no address lookup, only direct connections on this machine.
        self.offline = offline
        self.endpoint = None
        self.status = "off"
        self.error: str | None = None
        self._tasks: set[asyncio.Task] = set()
        self._connections: set = set()
        self._accept_task: asyncio.Task | None = None
        # One-time pairing codes and when they stop working (monotonic seconds).
        self._pair_codes: dict[str, float] = {}
        self.secret_key, self.token = self._identity()
        self.targets = {
            "jellyfin": target_address(settings.jellyfin_url, 8096),
            "server": ("127.0.0.1", settings.port),
        }

    @property
    def identity_path(self) -> Path:
        return self.settings.data_dir / "bridge.json"

    def _identity(self) -> tuple[bytes, str]:
        """The same identity across restarts, so the app paired once keeps working."""
        path = self.identity_path
        if path.exists():
            data = json.loads(path.read_text())
            return bytes.fromhex(data["secretKey"]), data["token"]
        self.settings.data_dir.mkdir(parents=True, exist_ok=True)
        key, token = secrets.token_bytes(32), secrets.token_urlsafe(32)
        path.write_text(json.dumps({"secretKey": key.hex(), "token": token}))
        path.chmod(0o600)
        return key, token

    @property
    def ticket(self) -> str | None:
        """Made when asked, not once at the start: the addresses change when the router restarts."""
        if self.endpoint is None or self.status != "online":
            return None
        import iroh

        return str(iroh.EndpointTicket.from_addr(self.endpoint.addr()))

    async def _bind(self, port: int):
        import iroh

        relay = self.settings.bridge_relay.strip()
        return await iroh.Endpoint.bind(
            iroh.EndpointOptions(
                preset=iroh.preset_n0_disable_relay() if self.offline else iroh.preset_n0(),
                bind_addr=f"0.0.0.0:{port}" if port else None,
                secret_key=self.secret_key,
                alpns=[ALPN],
                relay_mode=iroh.RelayMode.custom_from_urls([relay]) if relay and not self.offline else None,
            )
        )

    async def start(self) -> None:
        self.status = "starting"
        try:
            quick_writes()
            try:
                self.endpoint = await self._bind(self.settings.bridge_port)
            except Exception as error:  # noqa: BLE001 - any free port works too, only less often directly
                if not self.settings.bridge_port:
                    raise
                log.warning("Bridge: UDP port %s not available (%s), using another", self.settings.bridge_port, error)
                self.endpoint = await self._bind(0)
            if not self.offline:
                try:
                    await asyncio.wait_for(self.endpoint.online(), timeout=20)
                except TimeoutError:
                    log.warning("Bridge: no relay reached yet; only direct connections will work for now")
            self._accept_task = asyncio.create_task(self._accept_loop())
            self.status = "online"
            log.info("Bridge online, id %s", self.endpoint.id())
        except Exception as error:  # noqa: BLE001 - the rest of the server works without the bridge
            self.status = "failed"
            self.error = str(error)
            log.exception("Bridge could not start")

    async def stop(self) -> None:
        if self._accept_task:
            self._accept_task.cancel()
        for task in list(self._tasks):
            task.cancel()
        if self.endpoint is not None:
            try:
                await self.endpoint.close()
            except Exception:  # noqa: BLE001 - shutting down
                pass
        self.status = "off"

    def info(self) -> dict:
        """What the app keeps to reach this server from outside."""
        return {
            "status": self.status,
            "ticket": self.ticket,
            "token": self.token,
            "alpn": ALPN.decode(),
            "endpointId": str(self.endpoint.id()) if self.endpoint is not None else None,
            "connections": self.connections(),
        }

    def connections(self) -> list[dict]:
        """How each connected device gets here right now: directly or through a relay."""
        found = []
        for connection in list(self._connections):
            try:
                paths = connection.paths()
            except Exception:  # noqa: BLE001 - it just closed
                continue
            path = next((p for p in paths if p.is_selected), None)
            if path is not None:
                found.append({"relay": path.is_relay, "rttMs": path.rtt_ms})
        return found

    def new_pair_code(self) -> str:
        """A code for one phone, valid for ten minutes."""
        now = time.monotonic()
        self._pair_codes = {code: until for code, until in self._pair_codes.items() if until > now}
        alphabet = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        code = "-".join("".join(secrets.choice(alphabet) for _ in range(4)) for _ in range(3))
        self._pair_codes[code] = now + PAIR_SECONDS
        return code

    def _use_pair_code(self, code: str) -> bool:
        until = self._pair_codes.pop(code, None)
        return until is not None and until > time.monotonic()

    def pair_link(self, code: str, name: str = "Sala-server") -> str | None:
        """What the QR holds: sala://pair?t=<ticket>&c=<code>&n=<name>."""
        if not self.ticket:
            return None
        from urllib.parse import urlencode

        return "sala://pair?" + urlencode({"t": self.ticket, "c": code, "n": name})

    def _spawn(self, coroutine) -> None:
        task = asyncio.create_task(coroutine)
        self._tasks.add(task)
        task.add_done_callback(self._tasks.discard)

    async def _accept_loop(self) -> None:
        while True:
            try:
                incoming = await self.endpoint.accept_next()
            except asyncio.CancelledError:
                raise
            except Exception:  # noqa: BLE001 - one bad handshake must not stop the bridge
                log.exception("Bridge: accept failed, going on")
                await asyncio.sleep(0.5)
                continue
            if incoming is None:
                return
            self._spawn(self._serve(incoming))

    async def _serve(self, incoming) -> None:
        try:
            connection = await (await incoming.accept()).connect()
        except Exception:  # noqa: BLE001 - a client that went away
            return
        self._connections.add(connection)
        try:
            while True:
                stream = await connection.accept_bi()
                self._spawn(self.handle_stream(stream.recv(), stream.send()))
        except Exception:  # noqa: BLE001 - connection closed
            return
        finally:
            self._connections.discard(connection)

    async def handle_stream(self, recv, send) -> None:
        try:
            header, rest = await read_frame(recv)
        except Exception:  # noqa: BLE001 - garbage or a dropped stream
            return
        token = str(header.get("token", ""))
        if header.get("target") == "pair":
            if self._use_pair_code(token.strip().upper()):
                await send.write_all(encode_frame({"ok": True, "token": self.token}))
                log.info("Bridge: a phone was paired")
            else:
                await send.write_all(encode_frame({"ok": False, "message": "code expired or already used"}))
            try:
                await send.finish()
            except Exception:  # noqa: BLE001
                pass
            return
        allowed = secrets.compare_digest(token.encode(), self.token.encode())
        if allowed and header.get("target") == "speed":
            await self._speed(send, header.get("bytes"))
            return
        target = self.targets.get(str(header.get("target", "")))
        if not allowed or target is None:
            await self._refuse(send, "not allowed")
            return
        try:
            reader, writer = await asyncio.open_connection(*target)
        except OSError as error:
            await self._refuse(send, f"{header.get('target')} unreachable: {error}")
            return
        upstream = None
        try:
            await send.write_all(encode_frame({"ok": True}))
            if rest:
                writer.write(rest)
            upstream = asyncio.create_task(self._upstream(recv, writer))
            # Over when the answer is: the player dropped the stream, or the target closed. Waiting for the
            # other direction too would leave Jellyfin reading a film nobody watches.
            await self._downstream(reader, send)
        except Exception:  # noqa: BLE001 - either side went away
            pass
        finally:
            if upstream is not None:
                upstream.cancel()
                await asyncio.gather(upstream, return_exceptions=True)
            writer.close()

    @staticmethod
    async def _speed(send, wanted) -> None:
        left = min(wanted, MAX_SPEED_BYTES) if isinstance(wanted, int) and wanted > 0 else 0
        try:
            await send.write_all(encode_frame({"ok": True, "bytes": left}))
            # Random, so nothing on the way can compress it.
            block = secrets.token_bytes(CHUNK)
            while left > 0:
                await send.write_all(block[:left])
                left -= CHUNK
            await send.finish()
        except Exception:  # noqa: BLE001 - the app stopped the test
            pass

    @staticmethod
    async def _refuse(send, message: str) -> None:
        try:
            await send.write_all(encode_frame({"ok": False, "message": message}))
            await send.finish()
        except Exception:  # noqa: BLE001
            pass

    @staticmethod
    async def _upstream(recv, writer: asyncio.StreamWriter) -> None:
        try:
            while True:
                data = await recv.read(CHUNK)
                if not data:
                    break
                writer.write(bytes(data))
                await writer.drain()
        finally:
            if writer.can_write_eof():
                writer.write_eof()

    @staticmethod
    async def _downstream(reader: asyncio.StreamReader, send) -> None:
        try:
            while True:
                data = await reader.read(CHUNK)
                if not data:
                    break
                await send.write_all(data)
        finally:
            try:
                await send.finish()
            except Exception:  # noqa: BLE001
                pass
