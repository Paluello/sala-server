"""FastAPI dependencies: services, database session, signed-in user."""

from __future__ import annotations

from collections.abc import AsyncIterator
from datetime import timedelta
from typing import Annotated

from fastapi import Depends, HTTPException, Query, Request
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.ext.asyncio import AsyncSession

from sala_server.models import User, utcnow
from sala_server.security import InvalidToken, read_token
from sala_server.services import Services
from sala_server.worker import Worker

bearer = HTTPBearer(auto_error=False)
# Not at every request: each write waits for the others, and a page asks for many things at once.
LAST_SEEN_EVERY = timedelta(minutes=5)


def api_error(status: int, code: str, message: str) -> HTTPException:
    return HTTPException(status_code=status, detail={"code": code, "message": message})


def get_services(request: Request) -> Services:
    return request.app.state.services


def get_worker(request: Request) -> Worker:
    return request.app.state.worker


async def get_session(services: Annotated[Services, Depends(get_services)]) -> AsyncIterator[AsyncSession]:
    async with services.sessions() as session:
        yield session


async def current_user(
    services: Annotated[Services, Depends(get_services)],
    session: Annotated[AsyncSession, Depends(get_session)],
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)],
) -> User:
    if credentials is None:
        raise api_error(401, "not_signed_in", "Accedi prima")
    return await _user_from_token(services, session, credentials.credentials)


async def stream_user(
    services: Annotated[Services, Depends(get_services)],
    session: Annotated[AsyncSession, Depends(get_session)],
    credentials: Annotated[HTTPAuthorizationCredentials | None, Depends(bearer)],
    token: Annotated[str | None, Query(max_length=1024)] = None,
) -> User:
    """Like current_user, but also takes ?token=, since a browser's EventSource cannot send headers."""
    value = credentials.credentials if credentials else token
    if not value:
        raise api_error(401, "not_signed_in", "Accedi prima")
    return await _user_from_token(services, session, value)


async def _user_from_token(services: Services, session: AsyncSession, token: str) -> User:
    try:
        user_id = read_token(token, services.settings.signing_key)
    except InvalidToken as error:
        raise api_error(401, "invalid_token", "La sessione è scaduta, accedi di nuovo") from error
    user = await session.get(User, user_id)
    if user is None:
        raise api_error(401, "invalid_token", "La sessione è scaduta, accedi di nuovo")
    now = utcnow()
    if now - user.last_seen > LAST_SEEN_EVERY:
        user.last_seen = now
        await session.commit()
    return user


async def admin_user(user: Annotated[User, Depends(current_user)]) -> User:
    if not user.is_admin:
        raise api_error(403, "admin_only", "Solo chi amministra Jellyfin può cambiare le impostazioni")
    return user


ServicesDep = Annotated[Services, Depends(get_services)]
WorkerDep = Annotated[Worker, Depends(get_worker)]
SessionDep = Annotated[AsyncSession, Depends(get_session)]
UserDep = Annotated[User, Depends(current_user)]
StreamUserDep = Annotated[User, Depends(stream_user)]
AdminDep = Annotated[User, Depends(admin_user)]
