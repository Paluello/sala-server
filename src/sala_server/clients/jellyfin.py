"""The few Jellyfin endpoints Sala-server needs: sign-in, "is this film already here?", library refresh."""

from __future__ import annotations

from dataclasses import dataclass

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
    has_image: bool = False


def loose(text: str) -> str:
    return "".join(c for c in (text or "").casefold() if c.isalnum())


AUTH = f'MediaBrowser Client="Sala-server", Device="Sala-server", DeviceId="sala-server", Version="{__version__}"'


class JellyfinClient:
    def __init__(self, base_url: str, api_key: str = "", http: httpx.AsyncClient | None = None) -> None:
        self.base_url = base_url.rstrip("/")
        self.api_key = api_key
        self.http = http or httpx.AsyncClient(timeout=15)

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

    async def movie_library_ids(self) -> list[str]:
        response = await self._request("GET", "/Library/VirtualFolders", token=self.api_key)
        if response.status_code != 200:
            return []
        return [f["ItemId"] for f in response.json() if f.get("CollectionType") == "movies" and f.get("ItemId")]

    async def refresh_movies(self) -> None:
        """Scans only the film libraries (a full scan also walks music and series and can take an hour)."""
        ids = await self.movie_library_ids()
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

    async def library_movies(self) -> list[LibraryMovie]:
        """Every film in Jellyfin, light fields only: used for "I miei film" and the "ce l'hai" marks."""
        if not self.api_key:
            raise JellyfinError("No Jellyfin API key")
        response = await self._request(
            "GET",
            "/Items",
            token=self.api_key,
            params={
                "IncludeItemTypes": "Movie",
                "Recursive": "true",
                "SortBy": "SortName",
                "Fields": "ProviderIds,Path",
                "EnableImageTypes": "Primary",
                "ImageTypeLimit": "1",
                "EnableUserData": "false",
            },
            timeout=60,
        )
        self._check(response)
        movies = []
        for item in response.json().get("Items", []):
            ids = {k.lower(): v for k, v in (item.get("ProviderIds") or {}).items()}
            width = item.get("Width")
            movies.append(
                LibraryMovie(
                    id=item["Id"],
                    name=item.get("Name", ""),
                    year=item.get("ProductionYear"),
                    tmdb_id=ids.get("tmdb"),
                    imdb_id=ids.get("imdb"),
                    path=item.get("Path"),
                    width=int(width) if width else None,
                    has_image=bool((item.get("ImageTags") or {}).get("Primary")),
                )
            )
        return movies

    async def poster(self, item_id: str) -> tuple[bytes, str] | None:
        """A film's poster from Jellyfin, small, so the web page can show it without reaching Jellyfin itself."""
        response = await self._request(
            "GET",
            f"/Items/{item_id}/Images/Primary",
            token=self.api_key,
            params={"fillHeight": "450", "quality": "85"},
        )
        if response.status_code != 200:
            return None
        return response.content, response.headers.get("content-type", "image/jpeg")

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
