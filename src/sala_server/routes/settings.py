"""Settings page and first start: languages and limits, the TMDB key, sources."""

from __future__ import annotations

from fastapi import APIRouter
from pydantic import BaseModel, Field, field_validator
from sqlalchemy import select

from sala_server.clients.tmdb import CatalogNotConfigured, CatalogUnavailable
from sala_server.clients.torznab import SourceConfig, SourceError
from sala_server.deps import AdminDep, ServicesDep, SessionDep, UserDep, api_error
from sala_server.models import Setting, Source
from sala_server.preferences import Preferences, load_preferences, save_preferences
from sala_server.services import TMDB_KEY

router = APIRouter()


@router.get("/settings/preferences")
async def get_preferences(session: SessionDep, _user: UserDep) -> dict:
    return (await load_preferences(session)).model_dump(by_alias=True)


@router.put("/settings/preferences")
async def put_preferences(body: Preferences, session: SessionDep, _admin: AdminDep) -> dict:
    if not body.audio_languages and not body.accept_original_language:
        raise api_error(422, "no_language", "Scegli almeno una lingua dell'audio o accetta la lingua originale")
    body.configured = True
    await save_preferences(session, body)
    return body.model_dump(by_alias=True)


class TmdbBody(BaseModel):
    api_key: str = Field(alias="apiKey", min_length=16, max_length=512)


@router.get("/settings/tmdb")
async def get_tmdb(services: ServicesDep, session: SessionDep, _admin: AdminDep) -> dict:
    return {"configured": bool(await services.tmdb_key(session))}


@router.put("/settings/tmdb")
async def put_tmdb(body: TmdbBody, services: ServicesDep, session: SessionDep, _admin: AdminDep) -> dict:
    key = body.api_key.strip()
    try:
        await services.tmdb.search(key, "test", "en-US")
    except CatalogNotConfigured as error:
        raise api_error(422, "invalid_key", "TMDB non accetta questa chiave") from error
    except CatalogUnavailable as error:
        raise api_error(502, "catalog_unavailable", "TMDB non risponde, riprova tra poco") from error
    row = await session.get(Setting, TMDB_KEY)
    if row is None:
        session.add(Setting(key=TMDB_KEY, value={"apiKey": key}))
    else:
        row.value = {"apiKey": key}
    await session.commit()
    return {"configured": True}


class SourceBody(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    url: str = Field(min_length=8, max_length=2000)
    api_key: str = Field(default="", alias="apiKey", max_length=512)
    enabled: bool = True

    @field_validator("url")
    @classmethod
    def _http(cls, value: str) -> str:
        value = value.strip()
        if not value.startswith(("http://", "https://")):
            raise ValueError("L'indirizzo deve cominciare con http:// o https://")
        return value


def source_json(source: Source) -> dict:
    # The key never goes back out: the page only shows whether there is one.
    return {
        "id": source.id,
        "name": source.name,
        "kind": source.kind,
        "url": source.url,
        "hasApiKey": bool(source.api_key),
        "enabled": source.enabled,
    }


def source_config(source: Source) -> SourceConfig:
    return SourceConfig(id=source.id, name=source.name, url=source.url, api_key=source.api_key)


async def _load_source(session: SessionDep, source_id: int) -> Source:
    source = await session.get(Source, source_id)
    if source is None:
        raise api_error(404, "not_found", "Fonte non trovata")
    return source


@router.get("/sources")
async def list_sources(session: SessionDep, _admin: AdminDep) -> list[dict]:
    rows = await session.scalars(select(Source).order_by(Source.id))
    return [source_json(s) for s in rows]


@router.post("/sources", status_code=201)
async def add_source(body: SourceBody, session: SessionDep, _admin: AdminDep) -> dict:
    source = Source(name=body.name.strip(), url=body.url, api_key=body.api_key.strip(), enabled=body.enabled)
    session.add(source)
    await session.commit()
    return source_json(source)


@router.put("/sources/{source_id}")
async def update_source(source_id: int, body: SourceBody, session: SessionDep, _admin: AdminDep) -> dict:
    source = await _load_source(session, source_id)
    source.name, source.url, source.enabled = body.name.strip(), body.url, body.enabled
    if body.api_key:  # empty keeps the saved key, since the page never sees it
        source.api_key = body.api_key.strip()
    await session.commit()
    return source_json(source)


@router.delete("/sources/{source_id}", status_code=204)
async def delete_source(source_id: int, session: SessionDep, _admin: AdminDep) -> None:
    await session.delete(await _load_source(session, source_id))
    await session.commit()


@router.post("/sources/{source_id}/test")
async def test_source(source_id: int, services: ServicesDep, session: SessionDep, _admin: AdminDep) -> dict:
    source = await _load_source(session, source_id)
    try:
        await services.torznab.test(source_config(source))
    except SourceError as error:
        return {"ok": False, "message": str(error)}
    return {"ok": True, "message": "La fonte risponde"}
