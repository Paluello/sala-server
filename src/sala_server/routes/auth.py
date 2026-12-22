from __future__ import annotations

from fastapi import APIRouter, Request
from pydantic import BaseModel, Field
from sqlalchemy import func, select

from sala_server import __version__
from sala_server.clients.jellyfin import InvalidCredentials, JellyfinUnreachable, JellyfinUser
from sala_server.deps import ServicesDep, SessionDep, UserDep, api_error
from sala_server.models import Source, User, utcnow
from sala_server.preferences import load_preferences
from sala_server.security import issue_token

router = APIRouter()


class LoginBody(BaseModel):
    username: str
    password: str = ""


class TokenLoginBody(BaseModel):
    token: str = Field(min_length=8, max_length=512)


def user_json(user: User) -> dict:
    return {"id": user.id, "name": user.name, "isAdmin": user.is_admin}


@router.get("/health")
async def health(request: Request, services: ServicesDep, session: SessionDep) -> dict:
    """Open to everyone, so an app can tell a Sala-server apart before signing in."""
    prefs = await load_preferences(session)
    sources = await session.scalar(select(func.count()).select_from(Source).where(Source.enabled.is_(True)))
    return {
        "name": "Sala-server",
        "version": __version__,
        "apiVersion": 1,
        "jellyfin": "ok" if await services.jellyfin.ping() else "unreachable",
        "catalog": "ok" if await services.tmdb_key(session) else "not_configured",
        "sources": sources or 0,
        "setupNeeded": not prefs.configured,
        "bridge": getattr(getattr(request.app.state, "bridge", None), "status", "off"),
        "vpn": "off" if services.vpn is None else ("down" if request.app.state.worker.vpn_down else "ok"),
    }


@router.post("/auth/login")
async def login(body: LoginBody, services: ServicesDep, session: SessionDep) -> dict:
    try:
        account = await services.jellyfin.authenticate(body.username, body.password)
    except InvalidCredentials as error:
        raise api_error(401, "invalid_credentials", "Nome utente o password di Jellyfin sbagliati") from error
    except JellyfinUnreachable as error:
        raise api_error(503, "jellyfin_unreachable", "Sala-server non riesce a raggiungere Jellyfin") from error
    return await _sign_in(account, services, session)


@router.post("/auth/jellyfin")
async def login_with_jellyfin_token(body: TokenLoginBody, services: ServicesDep, session: SessionDep) -> dict:
    """Sign in with the Jellyfin session the app already has, so nobody types a password twice."""
    try:
        account = await services.jellyfin.user_from_token(body.token)
    except InvalidCredentials as error:
        raise api_error(401, "invalid_credentials", "Questa sessione di Jellyfin non vale su questo server") from error
    except JellyfinUnreachable as error:
        raise api_error(503, "jellyfin_unreachable", "Sala-server non riesce a raggiungere Jellyfin") from error
    return await _sign_in(account, services, session)


async def _sign_in(account: JellyfinUser, services: ServicesDep, session: SessionDep) -> dict:
    user = await session.get(User, account.id)
    if user is None:
        user = User(id=account.id, name=account.name, is_admin=account.is_admin)
        session.add(user)
    user.name, user.is_admin, user.last_seen = account.name, account.is_admin, utcnow()
    await session.commit()
    token = issue_token(user.id, services.settings.signing_key, services.settings.token_days)
    return {"token": token, "user": user_json(user)}


@router.get("/auth/me")
async def me(user: UserDep) -> dict:
    return user_json(user)


@router.get("/bridge")
async def bridge_info(request: Request, user: UserDep) -> dict:
    """What the app keeps (at home) to reach this server and Jellyfin from outside through iroh."""
    bridge = getattr(request.app.state, "bridge", None)
    if bridge is None:
        raise api_error(404, "bridge_off", "Il ponte è spento su questo server (SALA_BRIDGE_ENABLED)")
    return bridge.info()
