"""The clients and settings the routes share, built once at startup."""

from __future__ import annotations

from dataclasses import dataclass

from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker

from sala_server.clients.jellyfin import JellyfinClient
from sala_server.clients.tmdb import TmdbClient
from sala_server.clients.torznab import TorznabClient
from sala_server.config import Settings
from sala_server.library import LibraryCache
from sala_server.models import Setting
from sala_server.vpn import VpnGuard

TMDB_KEY = "tmdb"


@dataclass
class Services:
    settings: Settings
    sessions: async_sessionmaker
    jellyfin: JellyfinClient
    tmdb: TmdbClient
    torznab: TorznabClient
    vpn: VpnGuard | None = None
    library: LibraryCache | None = None

    def __post_init__(self) -> None:
        if self.library is None:
            self.library = LibraryCache(self.jellyfin.library_movies)

    async def tmdb_key(self, session: AsyncSession) -> str:
        """The key saved from the settings page, else SALA_TMDB_API_KEY."""
        row = await session.get(Setting, TMDB_KEY)
        if row and row.value.get("apiKey"):
            return row.value["apiKey"]
        return self.settings.tmdb_api_key
