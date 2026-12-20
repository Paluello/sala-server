"""Requests: ask for a film, follow it, pick another copy, cancel, retry. Plus the live events stream."""

from __future__ import annotations

import asyncio
import json

from fastapi import APIRouter
from fastapi import Request as HttpRequest
from pydantic import BaseModel, Field
from sqlalchemy import select, true
from sse_starlette.sse import EventSourceResponse

from sala_server.clients.jellyfin import JellyfinError
from sala_server.deps import ServicesDep, SessionDep, StreamUserDep, UserDep, WorkerDep, api_error
from sala_server.models import Request, RequestState, User
from sala_server.routes.catalog import _movie
from sala_server.serialize import request_json
from sala_server.worker import ActionError

router = APIRouter()


class NewRequest(BaseModel):
    tmdb_id: int = Field(alias="tmdbId", gt=0)
    # True asks again for a film Jellyfin already has (a better copy): the old one goes to the trash.
    replace: bool = False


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
    existing = await session.scalar(
        select(Request)
        .where(Request.tmdb_id == body.tmdb_id, Request.state.in_(RequestState.ALIVE))
        .order_by(Request.id)
        .limit(1)
    )
    if existing:
        return {"created": False, "request": request_json(existing)}
    movie, _prefs = await _movie(services, session, body.tmdb_id)
    try:
        found = await services.jellyfin.find_movie(
            body.tmdb_id, movie.get("imdbId"), [movie["title"], movie["originalTitle"]], movie["year"]
        )
    except JellyfinError:
        found = None
    if found and not body.replace:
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
        state=RequestState.QUEUED,
    )
    session.add(request)
    await session.commit()
    worker.poke()
    return {"created": True, "request": request_json(request)}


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
