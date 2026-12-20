"""A series' page and its seasons: what TMDB lists, what Jellyfin already has, what is being received."""

from __future__ import annotations

from datetime import date
from typing import Any

from fastapi import APIRouter
from sqlalchemy import select

from sala_server.clients.jellyfin import JellyfinError, LibrarySeries
from sala_server.clients.tmdb import CatalogNotConfigured, CatalogUnavailable, NotFound
from sala_server.deps import ServicesDep, SessionDep, UserDep, api_error
from sala_server.models import EpisodeState, Request, RequestKind, RequestState
from sala_server.preferences import load_preferences
from sala_server.routes.catalog import _catalog_error, _key

router = APIRouter()


def aired(air_date: str | None, today: date | None = None) -> bool:
    """Out already: TMDB gives a date and it is not in the future."""
    if not air_date:
        return False
    try:
        return date.fromisoformat(air_date) <= (today or date.today())
    except ValueError:
        return False


async def load_show(services: ServicesDep, session: SessionDep, tmdb_id: int) -> tuple[dict[str, Any], str]:
    key = await _key(services, session)
    prefs = await load_preferences(session)
    try:
        show = await services.tmdb.tv(key, tmdb_id, prefs.catalog_language)
    except (NotFound, CatalogNotConfigured, CatalogUnavailable) as error:
        if isinstance(error, NotFound):
            raise api_error(404, "not_found", "Serie non trovata") from error
        raise _catalog_error(error) from error
    return show, prefs.catalog_language


async def load_season(services: ServicesDep, session: SessionDep, tmdb_id: int, season: int) -> list[dict[str, Any]]:
    key = await _key(services, session)
    prefs = await load_preferences(session)
    try:
        return await services.tmdb.season(key, tmdb_id, season, prefs.catalog_language)
    except NotFound as error:
        raise api_error(404, "not_found", "Stagione non trovata") from error
    except (CatalogNotConfigured, CatalogUnavailable) as error:
        raise _catalog_error(error) from error


async def library_of(services: ServicesDep, show: dict[str, Any]) -> tuple[LibrarySeries | None, dict[int, set[int]]]:
    """The series in Jellyfin, if there, and per season the episode numbers it has as files."""
    try:
        found = await services.jellyfin.find_series(
            show["tmdbId"], show.get("tvdbId"), show.get("imdbId"), [show["title"], show["originalTitle"]], show["year"]
        )
        if found is None:
            return None, {}
        have: dict[int, set[int]] = {}
        for episode in await services.jellyfin.series_episodes(found.id):
            have.setdefault(episode.season, set()).update(episode.numbers)
        return found, have
    except JellyfinError:
        return None, {}


async def alive_requests(session: SessionDep, tmdb_id: int) -> dict[int, Request]:
    """Season -> the request still working on it."""
    rows = await session.scalars(
        select(Request).where(
            Request.kind == RequestKind.SEASON, Request.tmdb_id == tmdb_id, Request.state.in_(RequestState.ALIVE)
        )
    )
    return {r.season: r for r in rows if r.season is not None}


def _request_brief(request: Request | None) -> dict[str, Any] | None:
    if request is None:
        return None
    return {"id": request.id, "state": request.state, "progress": round(request.progress, 4)}


@router.get("/series/{tmdb_id}")
async def series_page(tmdb_id: int, services: ServicesDep, session: SessionDep, _user: UserDep) -> dict:
    """The series and its seasons, each with how many episodes Jellyfin already has."""
    show, _language = await load_show(services, session, tmdb_id)
    found, have = await library_of(services, show)
    requests = await alive_requests(session, tmdb_id)
    seasons = []
    for s in show.pop("seasons"):
        number = s["season"]
        in_library = len(have.get(number, set()))
        seasons.append(
            {
                **s,
                "inLibrary": in_library,
                "aired": aired(s.get("airDate")),
                "request": _request_brief(requests.get(number)),
            }
        )
    return {
        **show,
        "seasons": seasons,
        "inLibrary": {"jellyfinId": found.id, "name": found.name, "year": found.year} if found else None,
        "seriesEnabled": services.settings.series_enabled,
    }


@router.get("/series/{tmdb_id}/seasons/{season}")
async def season_page(tmdb_id: int, season: int, services: ServicesDep, session: SessionDep, _user: UserDep) -> dict:
    """Every episode of a season: out or not, in Jellyfin or not, being received or not."""
    show, _language = await load_show(services, session, tmdb_id)
    episodes = await load_season(services, session, tmdb_id, season)
    _found, have = await library_of(services, show)
    request = (await alive_requests(session, tmdb_id)).get(season)
    asked = {e.episode: e.state for e in request.episodes} if request else {}
    out = []
    for e in episodes:
        number = e["episode"]
        state = "inLibrary" if number in have.get(season, set()) else None
        if state is None and number in asked:
            state = "coming" if asked[number] == EpisodeState.WANTED else asked[number]
        if state is None:
            state = "missing" if aired(e.get("airDate")) else "notAired"
        out.append({**e, "state": state})
    return {
        "tmdbId": tmdb_id,
        "title": show["title"],
        "season": season,
        "episodes": out,
        "request": _request_brief(request),
    }
