"""Application factory."""

from __future__ import annotations

import asyncio
import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles

from sala_server import __version__
from sala_server.bridge import Bridge
from sala_server.clients.jellyfin import JellyfinClient
from sala_server.clients.tmdb import TmdbClient
from sala_server.clients.torznab import TorznabClient
from sala_server.config import Settings
from sala_server.db import make_engine, make_sessionmaker, run_migrations
from sala_server.engine import TorrentEngine
from sala_server.events import EventBroker
from sala_server.routes import auth, catalog, library, pairing, requests, series
from sala_server.routes import settings as settings_routes
from sala_server.services import Services
from sala_server.vpn import VpnGuard
from sala_server.worker import Worker


def prepare_downloads(settings: Settings) -> None:
    """Creates the downloads folders with an .ignore file, so Jellyfin never lists half-received files."""
    folders = [settings.downloads_dir]
    if settings.series_enabled:
        folders.append(settings.series_downloads_dir)
    for folder in folders:
        try:
            folder.mkdir(parents=True, exist_ok=True)
            marker = folder / ".ignore"
            if not marker.exists():
                marker.touch()
        except OSError as error:
            logging.getLogger(__name__).warning("Downloads folder %s not ready: %s", folder, error)


def create_app(
    settings: Settings | None = None,
    *,
    jellyfin: JellyfinClient | None = None,
    tmdb: TmdbClient | None = None,
    torznab: TorznabClient | None = None,
    engine: TorrentEngine | None = None,
    vpn: VpnGuard | None = None,
    start_worker: bool = True,
) -> FastAPI:
    settings = settings or Settings()

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        settings.data_dir.mkdir(parents=True, exist_ok=True)
        await asyncio.to_thread(prepare_downloads, settings)
        await asyncio.to_thread(run_migrations, settings.database_path)
        db_engine = make_engine(settings.database_path)
        services = Services(
            settings=settings,
            sessions=make_sessionmaker(db_engine),
            jellyfin=jellyfin or JellyfinClient(settings.jellyfin_url, settings.jellyfin_api_key),
            tmdb=tmdb or TmdbClient(settings.tmdb_url, settings.tmdb_image_url),
            torznab=torznab or TorznabClient(settings.source_timeout_seconds),
            vpn=vpn or (VpnGuard(settings.vpn_status_url, settings.vpn_api_key) if settings.vpn_required else None),
        )
        torrents = engine
        if torrents is None:
            from sala_server.engine import LibtorrentEngine

            torrents = LibtorrentEngine(settings.torrent_state_dir, settings.torrent_port)
        worker = Worker(services, torrents, EventBroker())
        app.state.services, app.state.worker = services, worker
        bridge = Bridge(settings) if settings.bridge_enabled and start_worker else None
        app.state.bridge = bridge
        # In the background: reaching a relay can take a few seconds, the API is ready at once.
        bridge_start = asyncio.create_task(bridge.start()) if bridge else None
        if start_worker:
            worker.start()
        try:
            yield
        finally:
            if bridge and bridge_start:
                bridge_start.cancel()
                await asyncio.gather(bridge_start, return_exceptions=True)
                await bridge.stop()
            await worker.stop()
            await torrents.close()
            await db_engine.dispose()

    app = FastAPI(title="Sala-server", version=__version__, lifespan=lifespan)

    @app.exception_handler(HTTPException)
    async def _errors(_request, exc: HTTPException) -> JSONResponse:
        detail = exc.detail if isinstance(exc.detail, dict) else {"code": "error", "message": str(exc.detail)}
        return JSONResponse(status_code=exc.status_code, content={"error": detail})

    @app.exception_handler(RequestValidationError)
    async def _invalid(_request, exc: RequestValidationError) -> JSONResponse:
        first = exc.errors()[0] if exc.errors() else {}
        message = str(first.get("msg", "Dati non validi")).removeprefix("Value error, ")
        return JSONResponse(status_code=422, content={"error": {"code": "invalid", "message": message}})

    for module in (auth, settings_routes, catalog, series, library, requests):
        app.include_router(module.router, prefix="/api/v1")
    app.include_router(pairing.router)
    if settings.web_dir.is_dir():
        app.mount("/", StaticFiles(directory=settings.web_dir, html=True), name="web")
    return app


def main() -> None:
    import uvicorn

    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    settings = Settings()
    uvicorn.run(create_app(settings), host="0.0.0.0", port=settings.port, proxy_headers=True)
