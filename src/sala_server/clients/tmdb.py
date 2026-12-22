"""The film catalog: TMDB, with a free key per installation (attribution on the About page)."""

from __future__ import annotations

from typing import Any

import httpx


class CatalogError(Exception):
    pass


class CatalogNotConfigured(CatalogError):
    pass


class CatalogUnavailable(CatalogError):
    pass


class NotFound(CatalogError):
    pass


def _year(date: str | None) -> int | None:
    return int(date[:4]) if date and len(date) >= 4 and date[:4].isdigit() else None


class TmdbClient:
    def __init__(self, base_url: str, image_url: str, http: httpx.AsyncClient | None = None) -> None:
        self.base_url = base_url.rstrip("/")
        self.image_url = image_url.rstrip("/")
        self.http = http or httpx.AsyncClient(timeout=15)

    def _auth(self, key: str) -> tuple[dict[str, str], dict[str, str]]:
        """A v4 read token goes in the header; a v3 key goes in the query string."""
        if not key:
            raise CatalogNotConfigured()
        if key.startswith("eyJ"):
            return {"Authorization": f"Bearer {key}"}, {}
        return {}, {"api_key": key}

    async def _get(self, key: str, path: str, params: dict[str, str]) -> dict[str, Any]:
        headers, auth_params = self._auth(key)
        try:
            response = await self.http.get(self.base_url + path, headers=headers, params={**params, **auth_params})
        except httpx.TransportError as error:
            raise CatalogUnavailable(str(error)) from error
        if response.status_code == 404:
            raise NotFound(path)
        if response.status_code == 401:
            raise CatalogNotConfigured()
        if response.status_code >= 400:
            raise CatalogUnavailable(f"HTTP {response.status_code}")
        return response.json()

    def poster(self, path: str | None, size: str = "w500") -> str | None:
        return f"{self.image_url}/{size}{path}" if path else None

    def _summary(self, item: dict[str, Any]) -> dict[str, Any]:
        return {
            "tmdbId": item["id"],
            "title": item.get("title") or item.get("original_title") or "",
            "originalTitle": item.get("original_title") or "",
            "year": _year(item.get("release_date")),
            "originalLanguage": item.get("original_language"),
            "overview": item.get("overview") or "",
            "posterUrl": self.poster(item.get("poster_path")),
            "backdropUrl": self.poster(item.get("backdrop_path"), "w1280"),
        }

    async def search(self, key: str, query: str, language: str, page: int = 1) -> list[dict[str, Any]]:
        data = await self._get(
            key, "/search/movie", {"query": query, "language": language, "include_adult": "false", "page": str(page)}
        )
        return [self._summary(item) for item in data.get("results", [])]

    async def trending(self, key: str, language: str) -> list[dict[str, Any]]:
        """The films most watched this week on TMDB: what the home page shows before anyone searches."""
        data = await self._get(key, "/trending/movie/week", {"language": language})
        return [self._summary(item) for item in data.get("results", [])]

    async def movie(self, key: str, tmdb_id: int, language: str) -> dict[str, Any]:
        data = await self._get(key, f"/movie/{tmdb_id}", {"language": language, "append_to_response": "external_ids"})
        movie = self._summary(data)
        movie.update(
            imdbId=data.get("imdb_id") or (data.get("external_ids") or {}).get("imdb_id"),
            runtimeMinutes=data.get("runtime"),
            genres=[g["name"] for g in data.get("genres", [])],
        )
        return movie

    # -- series ----------------------------------------------------------------------------------

    def _tv_summary(self, item: dict[str, Any]) -> dict[str, Any]:
        return {
            "kind": "tv",
            "tmdbId": item["id"],
            "title": item.get("name") or item.get("original_name") or "",
            "originalTitle": item.get("original_name") or "",
            "year": _year(item.get("first_air_date")),
            "originalLanguage": item.get("original_language"),
            "overview": item.get("overview") or "",
            "posterUrl": self.poster(item.get("poster_path")),
            "backdropUrl": self.poster(item.get("backdrop_path"), "w1280"),
        }

    async def search_all(self, key: str, query: str, language: str, page: int = 1) -> list[dict[str, Any]]:
        """Films and series together, in TMDB's order; people are left out."""
        data = await self._get(
            key, "/search/multi", {"query": query, "language": language, "include_adult": "false", "page": str(page)}
        )
        results = []
        for item in data.get("results", []):
            if item.get("media_type") == "movie":
                results.append({"kind": "movie", **self._summary(item)})
            elif item.get("media_type") == "tv":
                results.append(self._tv_summary(item))
        return results

    async def search_tv(self, key: str, query: str, language: str, page: int = 1) -> list[dict[str, Any]]:
        data = await self._get(
            key, "/search/tv", {"query": query, "language": language, "include_adult": "false", "page": str(page)}
        )
        return [self._tv_summary(item) for item in data.get("results", [])]

    async def trending_tv(self, key: str, language: str) -> list[dict[str, Any]]:
        data = await self._get(key, "/trending/tv/week", {"language": language})
        return [self._tv_summary(item) for item in data.get("results", [])]

    async def tv(self, key: str, tmdb_id: int, language: str) -> dict[str, Any]:
        data = await self._get(key, f"/tv/{tmdb_id}", {"language": language, "append_to_response": "external_ids"})
        show = self._tv_summary(data)
        external = data.get("external_ids") or {}
        show.update(
            imdbId=external.get("imdb_id"),
            tvdbId=external.get("tvdb_id"),
            status=data.get("status"),
            inProduction=bool(data.get("in_production")),
            genres=[g["name"] for g in data.get("genres", [])],
            seasons=[
                {
                    "season": s["season_number"],
                    "name": s.get("name") or f"Stagione {s['season_number']}",
                    "episodeCount": s.get("episode_count") or 0,
                    "airDate": s.get("air_date"),
                    "posterUrl": self.poster(s.get("poster_path")),
                }
                for s in data.get("seasons", [])
                if s.get("season_number") is not None
            ],
        )
        return show

    async def season(self, key: str, tmdb_id: int, season: int, language: str) -> list[dict[str, Any]]:
        """The episodes of one season, with their air date (None when not announced yet)."""
        data = await self._get(key, f"/tv/{tmdb_id}/season/{season}", {"language": language})
        return [
            {
                "episode": e["episode_number"],
                "title": e.get("name") or "",
                "airDate": e.get("air_date"),
                "overview": e.get("overview") or "",
                "stillUrl": self.poster(e.get("still_path"), "w300"),
                "runtimeMinutes": e.get("runtime"),
            }
            for e in data.get("episodes", [])
            if e.get("episode_number") is not None
        ]
