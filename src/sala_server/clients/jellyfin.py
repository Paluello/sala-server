"""The few Jellyfin endpoints Sala-server needs: sign-in, "is this film already here?", library refresh."""

from __future__ import annotations

import time
from dataclasses import dataclass, field

import httpx

from sala_server import __version__


class JellyfinError(Exception):
    pass


class InvalidCredentials(JellyfinError):
    pass


class JellyfinUnreachable(JellyfinError):
    pass


@dataclass(frozen=True)
class JellyfinUser:
    id: str
    name: str
    is_admin: bool


@dataclass(frozen=True)
class LibraryMovie:
    id: str
    name: str
    year: int | None
    tmdb_id: str | None
    imdb_id: str | None
    path: str | None
    width: int | None = None


@dataclass(frozen=True)
class LibrarySeries:
    id: str
    name: str
    year: int | None
    tmdb_id: str | None
    tvdb_id: str | None
    imdb_id: str | None
    path: str | None


@dataclass(frozen=True)
class LibraryEpisode:
    season: int
    episode: int
    episode_end: int | None
    path: str | None

    @property
    def numbers(self) -> range:
        return range(self.episode, (self.episode_end or self.episode) + 1)


def loose(text: str) -> str:
    return "".join(c for c in (text or "").casefold() if c.isalnum())


@dataclass
class LibraryIndex:
    """Every film in Jellyfin, by TMDB id, IMDb id and loose title, to mark search results "ce l'hai già"."""

    tmdb: set[str] = field(default_factory=set)
    imdb: set[str] = field(default_factory=set)
    titles: dict[str, list[int | None]] = field(default_factory=dict)

    def add(self, movie: LibraryMovie) -> None:
        if movie.tmdb_id:
            self.tmdb.add(str(movie.tmdb_id))
        if movie.imdb_id:
            self.imdb.add(movie.imdb_id)
        self.titles.setdefault(loose(movie.name), []).append(movie.year)

    def has(self, tmdb_id: int, titles: list[str], year: int | None, imdb_id: str | None = None) -> bool:
        if str(tmdb_id) in self.tmdb or (imdb_id and imdb_id in self.imdb):
            return True
        for title in titles:
            for found in self.titles.get(loose(title), []):
                if year is None or found is None or abs(found - year) <= 1:
                    return True
        return False


AUTH = f'MediaBrowser Client="Sala-server", Device="Sala-server", DeviceId="sala-server", Version="{__version__}"'


class JellyfinClient:
    def __init__(self, base_url: str, api_key: str = "", http: httpx.AsyncClient | None = None) -> None:
        self.base_url = base_url.rstrip("/")
        self.api_key = api_key
        self.http = http or httpx.AsyncClient(timeout=15)
        self._index: LibraryIndex | None = None
        self._index_at = 0.0

    def _headers(self, token: str | None = None) -> dict[str, str]:
        return {"Authorization": AUTH + (f', Token="{token}"' if token else "")}

    async def _request(self, method: str, path: str, *, token: str | None = None, **kwargs) -> httpx.Response:
        try:
            return await self.http.request(method, self.base_url + path, headers=self._headers(token), **kwargs)
        except httpx.TransportError as error:
            raise JellyfinUnreachable(str(error)) from error

    async def ping(self) -> bool:
        try:
            response = await self._request("GET", "/System/Info/Public", timeout=3)
        except JellyfinUnreachable:
            return False
        return response.status_code == 200

    @staticmethod
    def _user(data: dict) -> JellyfinUser:
        return JellyfinUser(
            id=data["Id"], name=data["Name"], is_admin=bool(data.get("Policy", {}).get("IsAdministrator", False))
        )

    def _check(self, response: httpx.Response) -> None:
        if response.status_code in (400, 401, 403):
            raise InvalidCredentials()
        if response.status_code >= 500:
            raise JellyfinUnreachable(f"HTTP {response.status_code}")
        response.raise_for_status()

    async def authenticate(self, username: str, password: str) -> JellyfinUser:
        response = await self._request("POST", "/Users/AuthenticateByName", json={"Username": username, "Pw": password})
        self._check(response)
        return self._user(response.json()["User"])

    async def user_from_token(self, token: str) -> JellyfinUser:
        """The user behind a Jellyfin access token (the app's own session), checked on Jellyfin itself."""
        response = await self._request("GET", "/Users/Me", token=token)
        self._check(response)
        return self._user(response.json())

    async def library_ids(self, collection_type: str) -> list[str]:
        response = await self._request("GET", "/Library/VirtualFolders", token=self.api_key)
        if response.status_code != 200:
            return []
        return [f["ItemId"] for f in response.json() if f.get("CollectionType") == collection_type and f.get("ItemId")]

    async def movie_library_ids(self) -> list[str]:
        return await self.library_ids("movies")

    async def refresh_movies(self) -> None:
        """Scans only the film libraries (a full scan also walks music and series and can take an hour)."""
        await self._refresh("movies")

    async def refresh_series(self) -> None:
        """Scans only the series libraries."""
        await self._refresh("tvshows")

    async def _refresh(self, collection_type: str) -> None:
        ids = await self.library_ids(collection_type)
        if not ids:
            response = await self._request("POST", "/Library/Refresh", token=self.api_key)
            if response.status_code >= 400:
                raise JellyfinError(f"Library refresh failed: HTTP {response.status_code}")
            return
        for item_id in ids:
            response = await self._request(
                "POST",
                f"/Items/{item_id}/Refresh",
                token=self.api_key,
                params={"Recursive": "true", "MetadataRefreshMode": "Default", "ImageRefreshMode": "Default"},
            )
            if response.status_code >= 400:
                raise JellyfinError(f"Library refresh failed: HTTP {response.status_code}")

    INDEX_SECONDS = 300

    async def library_index(self) -> LibraryIndex:
        """All the films, read in one call and kept five minutes (a request clears it, see forget_index)."""
        if self._index is not None and time.monotonic() - self._index_at < self.INDEX_SECONDS:
            return self._index
        index = LibraryIndex()
        if self.api_key:
            response = await self._request(
                "GET",
                "/Items",
                token=self.api_key,
                params={"IncludeItemTypes": "Movie", "Recursive": "true", "Fields": "ProviderIds"},
            )
            if response.status_code >= 400:
                raise JellyfinError(f"Library read failed: HTTP {response.status_code}")
            for item in response.json().get("Items", []):
                ids = {k.lower(): v for k, v in (item.get("ProviderIds") or {}).items()}
                index.add(
                    LibraryMovie(
                        id=item["Id"],
                        name=item.get("Name", ""),
                        year=item.get("ProductionYear"),
                        tmdb_id=ids.get("tmdb"),
                        imdb_id=ids.get("imdb"),
                        path=None,
                    )
                )
        self._index, self._index_at = index, time.monotonic()
        return index

    def forget_index(self) -> None:
        self._index = None

    async def search_movies(self, term: str, limit: int = 30) -> list[LibraryMovie]:
        if not self.api_key or not term.strip():
            return []
        response = await self._request(
            "GET",
            "/Items",
            token=self.api_key,
            params={
                "IncludeItemTypes": "Movie",
                "Recursive": "true",
                "SearchTerm": term,
                "Limit": str(limit),
                "Fields": "ProviderIds,Path,MediaSources",
            },
        )
        if response.status_code >= 400:
            return []
        movies = []
        for item in response.json().get("Items", []):
            ids = {k.lower(): v for k, v in (item.get("ProviderIds") or {}).items()}
            width = None
            for source in item.get("MediaSources") or []:
                for stream in source.get("MediaStreams") or []:
                    if stream.get("Type") == "Video" and stream.get("Width"):
                        width = max(width or 0, int(stream["Width"]))
            movies.append(
                LibraryMovie(
                    id=item["Id"],
                    name=item.get("Name", ""),
                    year=item.get("ProductionYear"),
                    tmdb_id=ids.get("tmdb"),
                    imdb_id=ids.get("imdb"),
                    path=item.get("Path"),
                    width=width,
                )
            )
        return movies

    async def find_movie(
        self, tmdb_id: int, imdb_id: str | None, titles: list[str], year: int | None
    ) -> LibraryMovie | None:
        """The film in the library: by TMDB or IMDb id first, then by title and year."""
        candidates: dict[str, LibraryMovie] = {}
        for title in dict.fromkeys(t for t in titles if t):
            for movie in await self.search_movies(title):
                candidates[movie.id] = movie
        for movie in candidates.values():
            if movie.tmdb_id == str(tmdb_id) or (imdb_id and movie.imdb_id == imdb_id):
                return movie
        wanted = {loose(t) for t in titles if t}
        for movie in candidates.values():
            if loose(movie.name) in wanted and (year is None or movie.year is None or abs(movie.year - year) <= 1):
                return movie
        return None

    # -- series ----------------------------------------------------------------------------------

    async def search_series(self, term: str, limit: int = 30) -> list[LibrarySeries]:
        if not self.api_key or not term.strip():
            return []
        response = await self._request(
            "GET",
            "/Items",
            token=self.api_key,
            params={
                "IncludeItemTypes": "Series",
                "Recursive": "true",
                "SearchTerm": term,
                "Limit": str(limit),
                "Fields": "ProviderIds,Path",
            },
        )
        if response.status_code >= 400:
            return []
        shows = []
        for item in response.json().get("Items", []):
            ids = {k.lower(): v for k, v in (item.get("ProviderIds") or {}).items()}
            shows.append(
                LibrarySeries(
                    id=item["Id"],
                    name=item.get("Name", ""),
                    year=item.get("ProductionYear"),
                    tmdb_id=ids.get("tmdb"),
                    tvdb_id=ids.get("tvdb"),
                    imdb_id=ids.get("imdb"),
                    path=item.get("Path"),
                )
            )
        return shows

    async def find_series(
        self, tmdb_id: int, tvdb_id: int | None, imdb_id: str | None, titles: list[str], year: int | None
    ) -> LibrarySeries | None:
        """The series in the library: by TMDB, TVDB or IMDb id first, then by title and year."""
        candidates: dict[str, LibrarySeries] = {}
        for title in dict.fromkeys(t for t in titles if t):
            for show in await self.search_series(title):
                candidates[show.id] = show
        for show in candidates.values():
            if (
                show.tmdb_id == str(tmdb_id)
                or (tvdb_id and show.tvdb_id == str(tvdb_id))
                or (imdb_id and show.imdb_id == imdb_id)
            ):
                return show
        wanted = {loose(t) for t in titles if t}
        for show in candidates.values():
            if loose(show.name) in wanted and (year is None or show.year is None or abs(show.year - year) <= 1):
                return show
        return None

    async def series_episodes(self, series_id: str) -> list[LibraryEpisode]:
        """The episodes that are really there as files (not the "missing" ones Jellyfin can list)."""
        response = await self._request(
            "GET",
            f"/Shows/{series_id}/Episodes",
            token=self.api_key,
            params={"Fields": "Path", "IsMissing": "false"},
        )
        if response.status_code >= 400:
            return []
        episodes = []
        for item in response.json().get("Items", []):
            if item.get("LocationType") == "Virtual" or item.get("IndexNumber") is None:
                continue
            episodes.append(
                LibraryEpisode(
                    season=item.get("ParentIndexNumber") or 0,
                    episode=item["IndexNumber"],
                    episode_end=item.get("IndexNumberEnd"),
                    path=item.get("Path"),
                )
            )
        return episodes
