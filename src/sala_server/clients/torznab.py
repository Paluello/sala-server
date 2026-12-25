"""Searching the Torznab/RSS addresses that whoever installs Sala-server adds. Nothing is preset."""

from __future__ import annotations

import asyncio
import re
import unicodedata
from dataclasses import dataclass
from xml.etree.ElementTree import Element

import httpx
from defusedxml import ElementTree

from sala_server.scoring import Copy

TORZNAB_NS = "http://torznab.com/schemas/2015/feed"
MOVIE_CATEGORY = "2000"
TV_CATEGORY = "5000"
BTIH = re.compile(r"xt=urn:btih:([0-9a-fA-F]{40}|[A-Za-z2-7]{32})")


class SourceError(Exception):
    pass


@dataclass(frozen=True)
class SourceConfig:
    id: int | None
    name: str
    url: str
    api_key: str = ""


def _attrs(item: Element) -> dict[str, str]:
    return {a.get("name", "").lower(): a.get("value", "") for a in item.findall(f"{{{TORZNAB_NS}}}attr")}


def _int(value: str | None) -> int:
    try:
        return int(float(value or 0))
    except ValueError:
        return 0


def parse_feed(xml: bytes, source: SourceConfig) -> list[Copy]:
    try:
        root = ElementTree.fromstring(xml)
    except ElementTree.ParseError as error:
        raise SourceError("La risposta non è un feed valido") from error
    if root.tag == "error":
        raise SourceError(root.get("description") or "La fonte ha risposto con un errore")
    copies = []
    for item in root.iter("item"):
        attrs = _attrs(item)
        title = (item.findtext("title") or "").strip()
        enclosure = item.find("enclosure")
        link = attrs.get("magneturl") or (item.findtext("link") or "").strip()
        if not link and enclosure is not None:
            link = enclosure.get("url", "")
        if not title or not link:
            continue
        size = _int(
            attrs.get("size") or item.findtext("size") or (enclosure.get("length") if enclosure is not None else None)
        )
        infohash = attrs.get("infohash") or None
        if not infohash:
            match = BTIH.search(link)
            infohash = match.group(1) if match else None
        copies.append(
            Copy(
                title=title,
                size_bytes=size,
                seeders=_int(attrs.get("seeders")),
                peers=_int(attrs.get("peers")),
                link=link,
                infohash=infohash.lower() if infohash else None,
                source_id=source.id,
                source_name=source.name,
            )
        )
    return copies


def title_words(text: str) -> list[str]:
    """Lower case words without accents: "L'età" and "L.eta" are the same."""
    plain = "".join(c for c in unicodedata.normalize("NFKD", text) if not unicodedata.combining(c))
    return re.findall(r"\w+", plain.lower().replace("_", " "))


def names_film(copy_title: str, title: str) -> bool:
    """The copy's name has the film's title in it, word by word. A plain search also returns loose matches."""
    words, wanted = title_words(copy_title), title_words(title)
    return bool(wanted) and any(words[i : i + len(wanted)] == wanted for i in range(len(words)))


def _by_title(title: str, year: int | None) -> dict[str, str]:
    return {"t": "search", "q": f"{title} {year}" if year else title, "cat": MOVIE_CATEGORY}


class TorznabClient:
    def __init__(self, timeout: float = 25.0, http: httpx.AsyncClient | None = None) -> None:
        self.http = http or httpx.AsyncClient(timeout=timeout, follow_redirects=True)

    async def _fetch(self, source: SourceConfig, params: dict[str, str]) -> list[Copy]:
        if source.api_key:
            params = {**params, "apikey": source.api_key}
        try:
            response = await self.http.get(source.url, params=params)
        except httpx.HTTPError as error:
            raise SourceError("La fonte non risponde") from error
        if response.status_code in (401, 403):
            raise SourceError("La fonte rifiuta la chiave")
        if response.status_code >= 400:
            raise SourceError(f"La fonte ha risposto HTTP {response.status_code}")
        return parse_feed(response.content, source)

    async def search_movie(
        self,
        source: SourceConfig,
        *,
        imdb_id: str | None,
        title: str,
        year: int | None,
        local_title: str | None = None,
    ) -> list[Copy]:
        """By IMDb id when the source supports it, then by title and year. Copies named with the title of the
        catalog's language ("Il cavaliere oscuro") often escape both, so that title is always searched too."""
        if not local_title or title_words(local_title) == title_words(title):
            return await self._search_movie(source, imdb_id, title, year)
        copies, local = await asyncio.gather(
            self._search_movie(source, imdb_id, title, year),
            self._fetch(source, _by_title(local_title, year)),
            return_exceptions=True,
        )
        if isinstance(copies, BaseException):
            raise copies
        if isinstance(local, SourceError):
            return copies
        if isinstance(local, BaseException):
            raise local
        return copies + [c for c in local if names_film(c.title, local_title)]

    async def _search_movie(
        self, source: SourceConfig, imdb_id: str | None, title: str, year: int | None
    ) -> list[Copy]:
        copies: list[Copy] = []
        if imdb_id:
            try:
                copies = await self._fetch(source, {"t": "movie", "imdbid": imdb_id, "cat": MOVIE_CATEGORY})
            except SourceError:
                copies = []
        if not copies:
            copies = await self._fetch(source, _by_title(title, year))
        return copies

    async def search_season(
        self,
        source: SourceConfig,
        *,
        tvdb_id: int | None,
        imdb_id: str | None,
        title: str,
        season: int,
        episodes: list[int] | None = None,
    ) -> list[Copy]:
        """A season: by TVDB or IMDb id when the source supports it, then by title, then as a plain
        search ("Title S02"). With a few `episodes`, each is also asked for on its own, since some
        sources only list season packs for a season query."""
        base = {"t": "tvsearch", "season": str(season), "cat": TV_CATEGORY}
        copies: list[Copy] = []
        ids = {"tvdbid": str(tvdb_id)} if tvdb_id else {"imdbid": imdb_id} if imdb_id else {}
        if ids:
            try:
                copies = await self._fetch(source, {**base, **ids})
            except SourceError:
                copies = []
        if not copies:
            try:
                copies = await self._fetch(source, {**base, "q": title})
            except SourceError:
                copies = []
        if not copies:
            copies = await self._fetch(source, {"t": "search", "q": f"{title} S{season:02d}", "cat": TV_CATEGORY})
        for episode in (episodes or [])[:3]:
            try:
                copies += await self._fetch(source, {**base, "q": title, "ep": str(episode)})
            except SourceError:
                pass
        return copies

    async def search_all_seasons(
        self,
        sources: list[SourceConfig],
        *,
        tvdb_id: int | None,
        imdb_id: str | None,
        title: str,
        season: int,
        episodes: list[int] | None = None,
    ) -> tuple[list[Copy], dict[str, str]]:
        """Every source at once, like search_all."""
        results = await asyncio.gather(
            *(
                self.search_season(s, tvdb_id=tvdb_id, imdb_id=imdb_id, title=title, season=season, episodes=episodes)
                for s in sources
            ),
            return_exceptions=True,
        )
        return _collect(sources, results)

    async def test(self, source: SourceConfig) -> None:
        """Asks the source what it can do; raises SourceError when it does not answer like a Torznab feed."""
        try:
            response = await self.http.get(
                source.url, params={"t": "caps", **({"apikey": source.api_key} if source.api_key else {})}
            )
        except httpx.HTTPError as error:
            raise SourceError("La fonte non risponde") from error
        if response.status_code >= 400:
            raise SourceError(f"La fonte ha risposto HTTP {response.status_code}")
        try:
            root = ElementTree.fromstring(response.content)
        except ElementTree.ParseError as error:
            raise SourceError("La risposta non è un feed Torznab") from error
        if root.tag == "error":
            raise SourceError(root.get("description") or "La fonte ha risposto con un errore")

    async def search_all(
        self,
        sources: list[SourceConfig],
        *,
        imdb_id: str | None,
        title: str,
        year: int | None,
        local_title: str | None = None,
    ) -> tuple[list[Copy], dict[str, str]]:
        """Every source at once. Returns the copies and, per source name, the error of the ones that failed."""
        results = await asyncio.gather(
            *(self.search_movie(s, imdb_id=imdb_id, title=title, year=year, local_title=local_title) for s in sources),
            return_exceptions=True,
        )
        return _collect(sources, results)


def _collect(sources: list[SourceConfig], results: list) -> tuple[list[Copy], dict[str, str]]:
    """The copies and, per source name, the error of the ones that failed."""
    copies: list[Copy] = []
    errors: dict[str, str] = {}
    for source, result in zip(sources, results, strict=True):
        if isinstance(result, SourceError):
            errors[source.name] = str(result)
        elif isinstance(result, BaseException):
            errors[source.name] = "Errore inatteso"
        else:
            copies.extend(result)
    return copies, errors
