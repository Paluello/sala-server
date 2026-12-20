"""The films already in Jellyfin: the list for "I miei film" and their posters, passed through Sala-server."""

from __future__ import annotations

from fastapi import APIRouter, Response

from sala_server.deps import ServicesDep, StreamUserDep, UserDep, api_error
from sala_server.routes.catalog import snapshot

router = APIRouter()


@router.get("/library")
async def library(services: ServicesDep, _user: UserDep) -> dict:
    """Every film in Jellyfin, by name. tmdbId is null when Jellyfin could not tie the file to TMDB."""
    found = await snapshot(services)
    if found is None:
        raise api_error(
            503, "library_unavailable", "Sala-server non riesce a leggere i film di Jellyfin: controlla la chiave API"
        )
    return {
        "movies": [
            {
                "jellyfinId": m.id,
                "name": m.name,
                "year": m.year,
                "tmdbId": int(m.tmdb_id) if m.tmdb_id and m.tmdb_id.isdigit() else None,
                "imdbId": m.imdb_id,
                "width": m.width,
                "hasPoster": m.has_image,
            }
            for m in found.movies
        ]
    }


@router.get("/library/{jellyfin_id}/poster")
async def poster(jellyfin_id: str, services: ServicesDep, _user: StreamUserDep) -> Response:
    """Takes ?token= too: an <img> cannot send headers. The browser may not reach Jellyfin directly (Tailscale)."""
    if not jellyfin_id.replace("-", "").isalnum():
        raise api_error(404, "not_found", "Immagine non trovata")
    try:
        image = await services.jellyfin.poster(jellyfin_id)
    except Exception:
        image = None
    if image is None:
        raise api_error(404, "not_found", "Immagine non trovata")
    content, media_type = image
    return Response(content, media_type=media_type, headers={"Cache-Control": "private, max-age=86400"})
