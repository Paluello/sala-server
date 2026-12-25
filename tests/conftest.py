from __future__ import annotations

import hashlib
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

import httpx
import pytest
from asgi_lifespan import LifespanManager

from sala_server.app import create_app
from sala_server.clients.jellyfin import (
    InvalidCredentials,
    JellyfinUser,
    LibraryEpisode,
    LibraryMovie,
    LibrarySeries,
)
from sala_server.clients.tmdb import CatalogNotConfigured, NotFound
from sala_server.clients.torznab import SourceConfig, SourceError
from sala_server.config import Settings
from sala_server.engine import EngineError, TorrentStatus, magnet_infohash
from sala_server.models import utcnow
from sala_server.naming import TorrentFile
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
    "backdropUrl": "https://img/w1280/b.jpg",
    "imdbId": "tt0133093",
    "runtimeMinutes": 136,
    "genres": ["Azione"],
}

SHOW = {
    "kind": "tv",
    "tmdbId": 95396,
    "title": "Scissione",
    "originalTitle": "Severance",
    "year": 2022,
    "originalLanguage": "en",
    "overview": "Ricordi separati tra lavoro e vita.",
    "posterUrl": "https://img/w500/s.jpg",
    "backdropUrl": "https://img/w1280/sb.jpg",
    "imdbId": "tt11280740",
    "tvdbId": 371980,
    "status": "Returning Series",
    "inProduction": True,
    "genres": ["Dramma"],
    "seasons": [
        {"season": 0, "name": "Speciali", "episodeCount": 1, "airDate": "2022-01-01", "posterUrl": None},
        {"season": 1, "name": "Stagione 1", "episodeCount": 9, "airDate": "2022-02-18", "posterUrl": None},
        {"season": 2, "name": "Stagione 2", "episodeCount": 10, "airDate": "2025-01-17", "posterUrl": None},
        {"season": 3, "name": "Stagione 3", "episodeCount": 10, "airDate": "2099-01-01", "posterUrl": None},
    ],
}


def season_episodes(season: int) -> list[dict[str, Any]]:
    count = {0: 1, 1: 9, 2: 10, 3: 10}[season]
    year = {0: 2022, 1: 2022, 2: 2025, 3: 2099}[season]
    return [
        {
            "episode": n,
            "title": f"Episodio {n}",
            # Season 2: the last episode is not out yet.
            "airDate": None if (season == 2 and n == 10) else f"{year}-03-{n:02d}",
            "overview": "",
            "stillUrl": None,
            "runtimeMinutes": 50,
        }
        for n in range(1, count + 1)
    ]


class FakeJellyfin:
    def __init__(self) -> None:
        self.accounts = {
            ("mattia", "segreto"): JellyfinUser("u-mattia", "Mattia", True),
            ("anna", "pw"): JellyfinUser("u-anna", "Anna", False),
        }
        self.library: list[LibraryMovie] = []
        self.up = True
        self.refresh_calls = 0
        self.refresh_fails = False
        self.series: list[LibrarySeries] = []
        self.episodes: list[LibraryEpisode] = []
        self.series_refresh_calls = 0
        self.library_calls = 0

    async def refresh_series(self) -> None:
        self.series_refresh_calls += 1

    async def find_series(self, tmdb_id, tvdb_id, imdb_id, titles, year):
        return next((s for s in self.series if s.tmdb_id == str(tmdb_id)), None)

    async def series_episodes(self, series_id: str):
        return list(self.episodes)

    async def refresh_movies(self) -> None:
        self.refresh_calls += 1
        if self.refresh_fails:
            raise RuntimeError("down")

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

    async def library_movies(self) -> list[LibraryMovie]:
        self.library_calls += 1
        if not self.up:
            raise RuntimeError("down")
        return list(self.library)

    async def poster(self, item_id: str):
        return (b"jpeg", "image/jpeg") if any(m.id == item_id for m in self.library) else None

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

    async def trending(self, key: str, language: str) -> list[dict[str, Any]]:
        if key != self.VALID:
            raise CatalogNotConfigured()
        self.languages.append(language)
        return [{k: MOVIE[k] for k in ("tmdbId", "title", "originalTitle", "year", "posterUrl", "backdropUrl")}]

    async def search_tv(self, key: str, query: str, language: str, page: int = 1) -> list[dict[str, Any]]:
        return [{k: SHOW[k] for k in ("kind", "tmdbId", "title", "originalTitle", "year", "posterUrl")}]

    async def search_all(self, key: str, query: str, language: str, page: int = 1) -> list[dict[str, Any]]:
        films = [{"kind": "movie", **m} for m in await self.search(key, query, language, page)]
        return films + await self.search_tv(key, query, language, page)

    async def trending_tv(self, key: str, language: str) -> list[dict[str, Any]]:
        return await self.search_tv(key, "", language)

    async def tv(self, key: str, tmdb_id: int, language: str) -> dict[str, Any]:
        if key != self.VALID:
            raise CatalogNotConfigured()
        if tmdb_id != SHOW["tmdbId"]:
            raise NotFound(str(tmdb_id))
        return {**SHOW, "seasons": [dict(s) for s in SHOW["seasons"]]}

    async def season(self, key: str, tmdb_id: int, season: int, language: str) -> list[dict[str, Any]]:
        if tmdb_id != SHOW["tmdbId"] or season not in (0, 1, 2, 3):
            raise NotFound(str(tmdb_id))
        return season_episodes(season)

    async def movie(self, key: str, tmdb_id: int, language: str) -> dict[str, Any]:
        if key != self.VALID:
            raise CatalogNotConfigured()
        if tmdb_id != 603:
            raise NotFound(str(tmdb_id))
        return dict(MOVIE)


class FakeTorznab:
    def __init__(self) -> None:
        self.copies: list[Copy] = []
        self.season_queries: list[dict[str, Any]] = []
        self.failing: set[str] = set()
        self.queries: list[dict[str, Any]] = []

    async def test(self, source: SourceConfig) -> None:
        if source.name in self.failing:
            raise SourceError("La fonte non risponde")

    async def search_all(self, sources, *, imdb_id, title, year, local_title=None):
        self.queries.append({"imdb_id": imdb_id, "title": title, "year": year, "local_title": local_title})
        errors = {s.name: "La fonte non risponde" for s in sources if s.name in self.failing}
        return list(self.copies), errors

    async def search_all_seasons(self, sources, *, tvdb_id, imdb_id, title, season, episodes=None):
        self.season_queries.append({"tvdb_id": tvdb_id, "title": title, "season": season, "episodes": episodes})
        return list(self.copies), {}


class FakeEngine:
    def __init__(self) -> None:
        self.torrents: dict[str, TorrentStatus] = {}
        self.paths: dict[str, Path] = {}
        self.added: list[str] = []
        self.removed: list[tuple[str, bool]] = []
        self.bad_links: set[str] = set()
        self.limits: tuple[int, int] | None = None
        self.paused = False
        self.wanted: dict[str, set[str]] = {}

    async def add(self, link: str, save_path: Path) -> str:
        if link in self.bad_links:
            raise EngineError("Il file della copia non è valido")
        infohash = magnet_infohash(link) or hashlib.sha1(link.encode()).hexdigest()
        self.added.append(link)
        self.torrents.setdefault(infohash, TorrentStatus(infohash=infohash, state="metadata"))
        self.paths[infohash] = save_path
        return infohash

    async def status(self, infohash: str) -> TorrentStatus | None:
        return self.torrents.get(infohash)

    async def remove(self, infohash: str, delete_files: bool) -> None:
        self.removed.append((infohash, delete_files))
        self.torrents.pop(infohash, None)

    async def set_wanted_files(self, infohash: str, paths: set[str]) -> None:
        self.wanted[infohash] = set(paths)

    async def set_limits(self, download_kbps: int, upload_kbps: int) -> None:
        self.limits = (download_kbps, upload_kbps)

    async def pause(self) -> None:
        self.paused = True

    async def resume(self) -> None:
        self.paused = False

    async def close(self) -> None:
        pass

    # test helpers
    def only(self) -> str:
        assert len(self.torrents) == 1, self.torrents
        return next(iter(self.torrents))

    def metadata(self, infohash: str, files: list[tuple[str, int]], peers: int = 5) -> None:
        status = self.torrents[infohash]
        status.files = [TorrentFile(p, size) for p, size in files]
        status.total_bytes = sum(size for _, size in files)
        status.state, status.peers = "downloading", peers

    def progress(self, infohash: str, value: float) -> None:
        self.torrents[infohash].progress = value

    def finish(self, infohash: str, write: bool = True) -> None:
        status = self.torrents[infohash]
        status.progress, status.state = 1.0, "seeding"
        if write:
            wanted = self.wanted.get(infohash)
            for f in status.files:
                if wanted is not None and f.path not in wanted:
                    continue
                path = self.paths[infohash] / f.path
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(b"x" * 16)


class FakeVpn:
    def __init__(self) -> None:
        self.up = True

    async def connected(self) -> bool:
        return self.up


class Clock:
    def __init__(self) -> None:
        self.now = utcnow()

    def __call__(self) -> datetime:
        return self.now

    def advance(self, **kwargs: float) -> None:
        self.now += timedelta(**kwargs)


def copy(title: str, gb: float = 10, seeders: int = 50, infohash: str | None = None) -> Copy:
    infohash = infohash or hashlib.sha1(title.encode()).hexdigest()
    return Copy(
        title=title, size_bytes=int(gb * GB), seeders=seeders, infohash=infohash, link=f"magnet:?xt=urn:btih:{infohash}"
    )


@pytest.fixture
def settings(tmp_path: Path) -> Settings:
    (tmp_path / "series").mkdir()
    return Settings(
        data_dir=tmp_path / "data",
        movies_dir=tmp_path / "movies",
        series_dir=tmp_path / "series",
        downloads_dir=tmp_path / "downloads",
        secret_key="test-secret-that-is-long-enough-for-hs256",
        jellyfin_api_key="key",
        _env_file=None,
    )


class Ctx:
    def __init__(self, app, client, jellyfin, tmdb, torznab, engine, clock, settings) -> None:
        self.app, self.client, self.jellyfin, self.tmdb, self.torznab = app, client, jellyfin, tmdb, torznab
        self.engine, self.clock, self.settings = engine, clock, settings

    @property
    def worker(self):
        return self.app.state.worker

    async def tick(self, times: int = 1) -> None:
        for _ in range(times):
            await self.worker.tick()

    async def get(self, request_id: int, headers: dict[str, str]) -> dict[str, Any]:
        response = await self.client.get(f"/api/v1/requests/{request_id}", headers=headers)
        assert response.status_code == 200, response.text
        return response.json()

    async def login(self, username: str = "mattia", password: str = "segreto") -> dict[str, str]:
        response = await self.client.post("/api/v1/auth/login", json={"username": username, "password": password})
        assert response.status_code == 200, response.text
        return {"Authorization": f"Bearer {response.json()['token']}"}

    async def setup(self, headers: dict[str, str], **prefs: Any) -> None:
        # Most tests are about one copy in one language: asking when there is no copy with both is tested on its own.
        body = {
            "audioLanguages": ["it"],
            "acceptOriginalLanguage": True,
            "originalLanguages": ["en"],
            "askWithoutBoth": False,
            **prefs,
        }
        assert (await self.client.put("/api/v1/settings/preferences", json=body, headers=headers)).status_code == 200
        r = await self.client.put("/api/v1/settings/tmdb", json={"apiKey": FakeTmdb.VALID}, headers=headers)
        assert r.status_code == 200, r.text
        r = await self.client.post(
            "/api/v1/sources", json={"name": "Casa", "url": "http://indexer:9117/api", "apiKey": "k"}, headers=headers
        )
        assert r.status_code == 201, r.text


@pytest.fixture
async def ctx(settings: Settings):
    jellyfin, tmdb, torznab, engine, clock = FakeJellyfin(), FakeTmdb(), FakeTorznab(), FakeEngine(), Clock()
    app = create_app(settings, jellyfin=jellyfin, tmdb=tmdb, torznab=torznab, engine=engine, start_worker=False)
    async with LifespanManager(app):
        app.state.worker.clock = clock
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            yield Ctx(app, client, jellyfin, tmdb, torznab, engine, clock, settings)
