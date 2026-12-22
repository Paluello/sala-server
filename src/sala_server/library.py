"""The films already in Jellyfin, kept for a couple of minutes so pages can mark them without asking each time."""

from __future__ import annotations

import asyncio
import time
from collections.abc import Callable
from dataclasses import dataclass, field

from sala_server.clients.jellyfin import LibraryMovie, loose


@dataclass
class LibrarySnapshot:
    movies: list[LibraryMovie]
    by_tmdb: dict[str, LibraryMovie] = field(default_factory=dict)
    by_imdb: dict[str, LibraryMovie] = field(default_factory=dict)
    by_title: dict[str, list[LibraryMovie]] = field(default_factory=dict)

    def __post_init__(self) -> None:
        for movie in self.movies:
            if movie.tmdb_id:
                self.by_tmdb.setdefault(movie.tmdb_id, movie)
            if movie.imdb_id:
                self.by_imdb.setdefault(movie.imdb_id, movie)
            self.by_title.setdefault(loose(movie.name), []).append(movie)

    def find(
        self,
        tmdb_id: int | str | None,
        imdb_id: str | None = None,
        titles: list[str] | None = None,
        year: int | None = None,
    ) -> LibraryMovie | None:
        """By TMDB or IMDb id first, then by title and year (one year off is fine: release dates differ)."""
        if tmdb_id is not None and str(tmdb_id) in self.by_tmdb:
            return self.by_tmdb[str(tmdb_id)]
        if imdb_id and imdb_id in self.by_imdb:
            return self.by_imdb[imdb_id]
        for title in titles or []:
            for movie in self.by_title.get(loose(title), []):
                # Only films Jellyfin could not tie to an id: a film with another TMDB id is another film.
                if movie.tmdb_id and tmdb_id is not None:
                    continue
                if year is None or movie.year is None or abs(movie.year - year) <= 1:
                    return movie
        return None


class LibraryCache:
    def __init__(self, load: Callable, ttl_seconds: float = 120, clock: Callable[[], float] = time.monotonic) -> None:
        self._load = load
        self._ttl = ttl_seconds
        self._clock = clock
        self._snapshot: LibrarySnapshot | None = None
        self._at = 0.0
        self._lock = asyncio.Lock()

    def forget(self) -> None:
        self._snapshot = None

    async def get(self) -> LibrarySnapshot:
        async with self._lock:
            if self._snapshot is None or self._clock() - self._at > self._ttl:
                self._snapshot = LibrarySnapshot(await self._load())
                self._at = self._clock()
            return self._snapshot
