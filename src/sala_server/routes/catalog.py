"""Catalog search, a film's page, and the copies found for it, best first with their reasons."""

from __future__ import annotations

import logging
from typing import Any, Literal

from fastapi import APIRouter, Query
from sqlalchemy import select

from sala_server.clients.jellyfin import JellyfinError, LibraryMovie
from sala_server.clients.tmdb import CatalogNotConfigured, CatalogUnavailable, NotFound
from sala_server.deps import ServicesDep, SessionDep, UserDep, api_error
from sala_server.library import LibrarySnapshot
from sala_server.models import Source
from sala_server.preferences import load_preferences
from sala_server.routes.settings import source_config
from sala_server.scoring import ScoredCopy, language_name, rank_copies

router = APIRouter()
log = logging.getLogger(__name__)


async def _key(services: ServicesDep, session: SessionDep) -> str:
    key = await services.tmdb_key(session)
    if not key:
        raise api_error(409, "catalog_not_configured", "Manca la chiave di TMDB nelle impostazioni del server")
    return key


def _catalog_error(error: Exception):
    if isinstance(error, NotFound):
        return api_error(404, "not_found", "Film non trovato")
    if isinstance(error, CatalogNotConfigured):
        return api_error(409, "catalog_not_configured", "TMDB non accetta la chiave salvata")
    return api_error(502, "catalog_unavailable", "TMDB non risponde, riprova tra poco")


async def snapshot(services: ServicesDep) -> LibrarySnapshot | None:
    """The films already in Jellyfin, or None when Jellyfin cannot be asked (no key, down)."""
    try:
        return await services.library.get()
    except Exception:
        log.warning("Could not read the Jellyfin film library", exc_info=True)
        return None


async def find_in_library(services: ServicesDep, movie: dict[str, Any]) -> LibraryMovie | None:
    """Whole-library lookup by id first (catches films Jellyfin names in another language), then Jellyfin search."""
    titles = [movie["title"], movie["originalTitle"]]
    library = await snapshot(services)
    if library:
        found = library.find(movie["tmdbId"], movie.get("imdbId"), titles, movie["year"])
        if found:
            return found
    try:
        return await services.jellyfin.find_movie(movie["tmdbId"], movie.get("imdbId"), titles, movie["year"])
    except JellyfinError:
        return None


async def mark_owned(services: ServicesDep, results: list[dict[str, Any]]) -> list[dict[str, Any]]:
    library = await snapshot(services)
    if library is None:  # Jellyfin down: the search still works, without the marks.
        return [{**m, "inLibrary": False} for m in results]
    return [
        {
            **m,
            "inLibrary": library.find(m["tmdbId"], None, [m.get("title"), m.get("originalTitle")], m.get("year"))
            is not None,
        }
        for m in results
    ]


def library_json(movie: LibraryMovie | None) -> dict[str, Any] | None:
    if movie is None:
        return None
    return {"jellyfinId": movie.id, "name": movie.name, "year": movie.year, "width": movie.width}


async def _movie(services: ServicesDep, session: SessionDep, tmdb_id: int) -> tuple[dict[str, Any], Any]:
    key = await _key(services, session)
    prefs = await load_preferences(session)
    try:
        movie = await services.tmdb.movie(key, tmdb_id, prefs.catalog_language)
    except (NotFound, CatalogNotConfigured, CatalogUnavailable) as error:
        raise _catalog_error(error) from error
    return movie, prefs


@router.get("/catalog/search")
async def search(
    services: ServicesDep,
    session: SessionDep,
    _user: UserDep,
    q: str = Query(min_length=1, max_length=200),
    kind: Literal["movie", "tv", "all"] = "movie",
) -> dict:
    """Films (the default, as for the apps written before series), series, or both together."""
    key = await _key(services, session)
    prefs = await load_preferences(session)
    try:
        if kind == "tv":
            results = await services.tmdb.search_tv(key, q, prefs.catalog_language)
        elif kind == "all":
            results = await services.tmdb.search_all(key, q, prefs.catalog_language)
        else:
            results = await services.tmdb.search(key, q, prefs.catalog_language)
    except (CatalogNotConfigured, CatalogUnavailable) as error:
        raise _catalog_error(error) from error
    # Films only: a series is "in the library" season by season, which its own page shows.
    films = await mark_owned(services, [m for m in results if m.get("kind", "movie") == "movie"])
    marked = iter(films)
    return {"results": [next(marked) if m.get("kind", "movie") == "movie" else m for m in results]}


@router.get("/catalog/trending")
async def trending(
    services: ServicesDep, session: SessionDep, _user: UserDep, kind: Literal["movie", "tv"] = "movie"
) -> dict:
    key = await _key(services, session)
    prefs = await load_preferences(session)
    try:
        if kind == "tv":
            results = await services.tmdb.trending_tv(key, prefs.catalog_language)
        else:
            results = await services.tmdb.trending(key, prefs.catalog_language)
    except (CatalogNotConfigured, CatalogUnavailable) as error:
        raise _catalog_error(error) from error
    return {"results": await mark_owned(services, results)}


@router.get("/movies/{tmdb_id}")
async def movie_page(tmdb_id: int, services: ServicesDep, session: SessionDep, _user: UserDep) -> dict:
    movie, _prefs = await _movie(services, session, tmdb_id)
    return {**movie, "inLibrary": library_json(await find_in_library(services, movie))}


def copy_json(scored: ScoredCopy) -> dict[str, Any]:
    info, copy = scored.info, scored.copy
    return {
        "id": copy.infohash or None,
        "title": copy.title,
        "sizeBytes": copy.size_bytes,
        "seeders": copy.seeders,
        "sourceName": copy.source_name,
        "resolution": info.resolution,
        "kind": info.source,
        "codec": info.codec,
        "hdr": info.hdr,
        "dolbyVision": info.dolby_vision,
        "audio": scored.audio_guess,
        "audioName": language_name(scored.audio_guess) if scored.audio_guess else None,
        "audioLanguages": info.audio_languages,
        "bothLanguages": scored.both_languages,
        "subtitleLanguages": info.subtitle_languages,
        "score": scored.score,
        "autoOk": scored.auto_ok,
        "reasons": scored.reasons,
        "problems": scored.problems,
    }


@router.get("/movies/{tmdb_id}/copies")
async def movie_copies(tmdb_id: int, services: ServicesDep, session: SessionDep, _user: UserDep) -> dict:
    """Asks every source, scores what comes back. The first copy with autoOk is the one Sala would pick."""
    movie, prefs = await _movie(services, session, tmdb_id)
    rows = list(await session.scalars(select(Source).where(Source.enabled.is_(True)).order_by(Source.id)))
    if not rows:
        raise api_error(409, "no_sources", "Non c'è ancora nessuna fonte nelle impostazioni del server")
    copies, errors = await services.torznab.search_all(
        [source_config(s) for s in rows],
        imdb_id=movie.get("imdbId"),
        title=movie["originalTitle"] or movie["title"],
        year=movie["year"],
        local_title=movie["title"],
    )
    ranked = rank_copies(copies, prefs, movie.get("originalLanguage"), movie["year"])
    chosen = next((c for c in ranked if c.auto_ok), None)
    asks = prefs.ask_without_both and prefs.language_pair(movie.get("originalLanguage")) is not None
    if chosen and asks and not chosen.both_languages:
        chosen = next((c for c in ranked if c.auto_ok and c.both_languages), None)
    return {
        "movie": {"tmdbId": tmdb_id, "title": movie["title"], "year": movie["year"]},
        "chosenId": chosen.copy.infohash if chosen else None,
        "needsChoice": chosen is None and bool(ranked),
        "copies": [copy_json(c) for c in ranked[:50]],
        "sourceErrors": [{"source": name, "message": message} for name, message in errors.items()],
    }
