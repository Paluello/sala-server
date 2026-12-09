from __future__ import annotations

from pathlib import Path
from typing import Any

import httpx
import pytest
from asgi_lifespan import LifespanManager

from sala_server.app import create_app
from sala_server.clients.jellyfin import InvalidCredentials, JellyfinUser, LibraryMovie
from sala_server.clients.tmdb import CatalogNotConfigured, NotFound
from sala_server.clients.torznab import SourceConfig, SourceError
from sala_server.config import Settings
from sala_server.scoring import Copy

GB = 1024**3

MOVIE = {
    "tmdbId": 603,
    "title": "Matrix",
    "originalTitle": "The Matrix",
    "year": 1999,
    "originalLanguage": "en",
    "overview": "Un hacker scopre la verità.",
    "posterUrl": "https://img/w500/p.jpg",
    "backdropUrl": None,
    "imdbId": "tt0133093",
    "runtimeMinutes": 136,
    "genres": ["Azione"],
}


class FakeJellyfin:
    def __init__(self) -> None:
        self.accounts = {
            ("mattia", "segreto"): JellyfinUser("u-mattia", "Mattia", True),
            ("anna", "pw"): JellyfinUser("u-anna", "Anna", False),
        }
        self.library: list[LibraryMovie] = []
        self.up = True

    async def ping(self) -> bool:
        return self.up

    async def authenticate(self, username: str, password: str) -> JellyfinUser:
        try:
            return self.accounts[(username, password)]
        except KeyError:
            raise InvalidCredentials() from None

    async def user_from_token(self, token: str) -> JellyfinUser:
        if token == "jf-token-mattia":
            return self.accounts[("mattia", "segreto")]
        raise InvalidCredentials()

    async def find_movie(self, tmdb_id, imdb_id, titles, year):
        return next((m for m in self.library if m.tmdb_id == str(tmdb_id)), None)


class FakeTmdb:
    VALID = "valid-tmdb-key-123456"

    def __init__(self) -> None:
        self.languages: list[str] = []

    async def search(self, key: str, query: str, language: str, page: int = 1) -> list[dict[str, Any]]:
        if key != self.VALID:
            raise CatalogNotConfigured()
        self.languages.append(language)
        return [{k: MOVIE[k] for k in ("tmdbId", "title", "originalTitle", "year", "originalLanguage", "posterUrl")}]

    async def movie(self, key: str, tmdb_id: int, language: str) -> dict[str, Any]:
        if key != self.VALID:
            raise CatalogNotConfigured()
        if tmdb_id != 603:
            raise NotFound(str(tmdb_id))
        return dict(MOVIE)


class FakeTorznab:
    def __init__(self) -> None:
        self.copies: list[Copy] = []
        self.failing: set[str] = set()
        self.queries: list[dict[str, Any]] = []

    async def test(self, source: SourceConfig) -> None:
        if source.name in self.failing:
            raise SourceError("La fonte non risponde")

    async def search_all(self, sources, *, imdb_id, title, year):
        self.queries.append({"imdb_id": imdb_id, "title": title, "year": year})
        errors = {s.name: "La fonte non risponde" for s in sources if s.name in self.failing}
        return list(self.copies), errors


def copy(title: str, gb: float = 10, seeders: int = 50, infohash: str | None = None) -> Copy:
    return Copy(title=title, size_bytes=int(gb * GB), seeders=seeders, infohash=infohash or title[:40].lower())


@pytest.fixture
def settings(tmp_path: Path) -> Settings:
    return Settings(
        data_dir=tmp_path / "data",
        movies_dir=tmp_path / "movies",
        downloads_dir=tmp_path / "downloads",
        secret_key="test-secret-that-is-long-enough-for-hs256",
        jellyfin_api_key="key",
        _env_file=None,
    )


class Ctx:
    def __init__(self, client, jellyfin, tmdb, torznab) -> None:
        self.client, self.jellyfin, self.tmdb, self.torznab = client, jellyfin, tmdb, torznab

    async def login(self, username: str = "mattia", password: str = "segreto") -> dict[str, str]:
        response = await self.client.post("/api/v1/auth/login", json={"username": username, "password": password})
        assert response.status_code == 200, response.text
        return {"Authorization": f"Bearer {response.json()['token']}"}

    async def setup(self, headers: dict[str, str], **prefs: Any) -> None:
        body = {"audioLanguages": ["it"], "acceptOriginalLanguage": True, "originalLanguages": ["en"], **prefs}
        assert (await self.client.put("/api/v1/settings/preferences", json=body, headers=headers)).status_code == 200
        r = await self.client.put("/api/v1/settings/tmdb", json={"apiKey": FakeTmdb.VALID}, headers=headers)
        assert r.status_code == 200, r.text
        r = await self.client.post(
            "/api/v1/sources", json={"name": "Casa", "url": "http://indexer:9117/api", "apiKey": "k"}, headers=headers
        )
        assert r.status_code == 201, r.text


@pytest.fixture
async def ctx(settings: Settings):
    jellyfin, tmdb, torznab = FakeJellyfin(), FakeTmdb(), FakeTorznab()
    app = create_app(settings, jellyfin=jellyfin, tmdb=tmdb, torznab=torznab)
    async with LifespanManager(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            yield Ctx(client, jellyfin, tmdb, torznab)
