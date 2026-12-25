"""Requests: ask for a film, follow it, pick another copy, cancel, retry. Plus the live events stream."""

from __future__ import annotations

import asyncio
import json
from typing import Literal

from fastapi import APIRouter
from fastapi import Request as HttpRequest
from pydantic import BaseModel, Field
from sqlalchemy import select, true
from sse_starlette.sse import EventSourceResponse

from sala_server.deps import ServicesDep, SessionDep, StreamUserDep, UserDep, WorkerDep, api_error
from sala_server.models import Episode, Request, RequestKind, RequestState, User
from sala_server.routes.catalog import _movie, find_in_library
from sala_server.routes.series import aired, alive_requests, library_of, load_season, load_show
from sala_server.serialize import request_json
from sala_server.worker import ActionError

router = APIRouter()


class NewRequest(BaseModel):
    tmdb_id: int = Field(alias="tmdbId", gt=0)
    # "movie" (the default, as before series existed) or "tv".
    kind: Literal["movie", "tv"] = "movie"
    # True asks again for a film Jellyfin already has (a better copy): the old one goes to the trash.
    replace: bool = False
    # Films: only copies with this audio ("it"). For a film Jellyfin already has, that audio is added
    # to the file that is there, whatever `replace` says.
    language: str | None = Field(default=None, pattern="^[a-z]{2}$")
    # Series: the season (none = every season that has missing episodes), and optionally only these episodes.
    season: int | None = Field(default=None, ge=0, le=200)
    episodes: list[int] | None = Field(default=None, max_length=500)


class PickBody(BaseModel):
    copy_id: int = Field(alias="copyId")


def _visible(user: User):
    return true() if user.is_admin else Request.user_id == user.id


async def _load(session: SessionDep, user: User, request_id: int) -> Request:
    request = await session.get(Request, request_id)
    if request is None or (request.user_id != user.id and not user.is_admin):
        raise api_error(404, "not_found", "Richiesta non trovata")
    return request


def _action_error(error: ActionError):
    status = 404 if error.code == "not_found" else 409
    return api_error(status, error.code, error.message)


@router.post("/requests")
async def create_request(
    body: NewRequest, services: ServicesDep, session: SessionDep, user: UserDep, worker: WorkerDep
) -> dict:
    if body.kind == "tv":
        return await _create_seasons(body, services, session, user, worker)
    existing = await session.scalar(
        select(Request)
        .where(
            Request.kind == RequestKind.MOVIE,
            Request.tmdb_id == body.tmdb_id,
            Request.state.in_(RequestState.ALIVE),
        )
        .order_by(Request.id)
        .limit(1)
    )
    if existing:
        return {"created": False, "request": request_json(existing)}
    movie, _prefs = await _movie(services, session, body.tmdb_id)
    found = await find_in_library(services, movie)
    if found and not (body.replace or body.language):
        raise api_error(409, "already_in_library", "Questo film è già in Jellyfin")
    request = Request(
        user_id=user.id,
        tmdb_id=body.tmdb_id,
        imdb_id=movie.get("imdbId"),
        title=movie["title"],
        original_title=movie["originalTitle"],
        year=movie["year"],
        original_language=movie.get("originalLanguage"),
        poster_url=movie.get("posterUrl"),
        backdrop_url=movie.get("backdropUrl"),
        replaces_path=found.path if found else None,
        language=body.language,
        state=RequestState.QUEUED,
    )
    session.add(request)
    await session.commit()
    worker.poke()
    return {"created": True, "request": request_json(request)}


async def _create_seasons(
    body: NewRequest, services: ServicesDep, session: SessionDep, user: User, worker: WorkerDep
) -> dict:
    """One request per season with the episodes that are out and not in Jellyfin yet."""
    if not services.settings.series_enabled:
        raise api_error(409, "series_not_configured", "Il server non ha una cartella per le serie")
    show, _language = await load_show(services, session, body.tmdb_id)
    found, have = await library_of(services, show)
    alive = await alive_requests(session, body.tmdb_id)
    seasons = [s for s in show["seasons"] if s["season"] > 0 and aired(s.get("airDate"))]
    if body.season is not None:
        seasons = [s for s in show["seasons"] if s["season"] == body.season]
        if not seasons:
            raise api_error(404, "not_found", "Stagione non trovata")
    created: list[Request] = []
    existing: list[Request] = []
    for s in seasons:
        number = s["season"]
        if number in alive:
            existing.append(alive[number])
            continue
        episodes = await load_season(services, session, body.tmdb_id, number)
        wanted = [
            e
            for e in episodes
            if aired(e.get("airDate"))
            and e["episode"] not in have.get(number, set())
            and (body.episodes is None or e["episode"] in body.episodes)
        ]
        if not wanted:
            continue
        request = Request(
            user_id=user.id,
            kind=RequestKind.SEASON,
            tmdb_id=body.tmdb_id,
            season=number,
            imdb_id=show.get("imdbId"),
            tvdb_id=show.get("tvdbId"),
            title=show["title"],
            original_title=show["originalTitle"],
            year=show["year"],
            original_language=show.get("originalLanguage"),
            poster_url=s.get("posterUrl") or show.get("posterUrl"),
            backdrop_url=show.get("backdropUrl"),
            series_path=found.path if found else None,
            episode_total=s.get("episodeCount") or len(episodes),
            show_seasons=sum(1 for x in show["seasons"] if x["season"] > 0),
            state=RequestState.QUEUED,
            episodes=[
                Episode(episode=e["episode"], title=e.get("title") or "", air_date=e.get("airDate")) for e in wanted
            ],
        )
        created.append(request)
    if not created and not existing:
        raise api_error(409, "already_in_library", "Hai già tutti gli episodi usciti")
    # Only now: added in the loop, the first season would hold the database while TMDB answers for the others.
    session.add_all(created)
    await session.commit()
    if created:
        worker.poke()
    every = created + existing
    return {
        "created": bool(created),
        "request": request_json(every[0]),
        "requests": [request_json(r) for r in every],
    }


@router.get("/requests")
async def list_requests(session: SessionDep, user: UserDep, limit: int = 100) -> dict:
    rows = await session.scalars(
        select(Request).where(_visible(user)).order_by(Request.id.desc()).limit(max(1, min(limit, 500)))
    )
    return {"requests": [request_json(r) for r in rows]}


@router.get("/requests/{request_id}")
async def get_request(request_id: int, session: SessionDep, user: UserDep) -> dict:
    return request_json(await _load(session, user, request_id), with_copies=True)


@router.post("/requests/{request_id}/pick")
async def pick_copy(request_id: int, body: PickBody, session: SessionDep, user: UserDep, worker: WorkerDep) -> dict:
    request = await _load(session, user, request_id)
    try:
        await worker.pick(session, request, body.copy_id)
    except ActionError as error:
        raise _action_error(error) from error
    return request_json(request, with_copies=True)


@router.post("/requests/{request_id}/cancel")
async def cancel_request(request_id: int, session: SessionDep, user: UserDep, worker: WorkerDep) -> dict:
    request = await _load(session, user, request_id)
    try:
        await worker.cancel(session, request)
    except ActionError as error:
        raise _action_error(error) from error
    return request_json(request)


@router.post("/requests/{request_id}/retry")
async def retry_request(request_id: int, session: SessionDep, user: UserDep, worker: WorkerDep) -> dict:
    request = await _load(session, user, request_id)
    try:
        await worker.retry(session, request)
    except ActionError as error:
        raise _action_error(error) from error
    return request_json(request)


@router.get("/events")
async def events(http: HttpRequest, user: StreamUserDep, worker: WorkerDep) -> EventSourceResponse:
    """Server-Sent Events: "request" with the request's JSON every time it changes."""
    subscriber = worker.events.subscribe(user.id, user.is_admin)

    async def stream():
        try:
            yield {"event": "hello", "data": json.dumps({"userId": user.id})}
            while not await http.is_disconnected():
                try:
                    event, data = await asyncio.wait_for(subscriber.queue.get(), timeout=15)
                except TimeoutError:
                    continue
                yield {"event": event, "data": json.dumps(data)}
        finally:
            worker.events.unsubscribe(subscriber)

    return EventSourceResponse(stream(), ping=20)
