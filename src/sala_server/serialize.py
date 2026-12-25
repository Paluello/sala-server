"""JSON shapes the apps read."""

from __future__ import annotations

from typing import Any

from sala_server.models import Copy, EpisodeState, Request, RequestState


def copy_row_json(copy: Copy, chosen_id: int | None) -> dict[str, Any]:
    return {
        "id": copy.id,
        "title": copy.title,
        "sizeBytes": copy.size_bytes,
        "seeders": copy.seeders,
        "sourceName": copy.source_name,
        "score": copy.score,
        "autoOk": copy.auto_ok,
        "status": copy.status,
        "failure": copy.failure,
        "chosen": copy.id == chosen_id,
        **copy.detail,
    }


def request_json(request: Request, with_copies: bool = False) -> dict[str, Any]:
    data: dict[str, Any] = {
        "id": request.id,
        "tmdbId": request.tmdb_id,
        "title": request.title,
        "year": request.year,
        "posterUrl": request.poster_url,
        "backdropUrl": request.backdrop_url,
        "state": request.state,
        "group": RequestState.GROUPS.get(request.state, "coming"),
        "message": request.message,
        "progress": round(request.progress, 4),
        "downloadRate": request.download_rate,
        "peers": request.peers,
        "sizeBytes": request.size_bytes,
        "replaces": request.replaces_path is not None,
        "sharing": request.seeding,
        "language": request.language,
        "userId": request.user_id,
        "createdAt": request.created_at.isoformat() + "Z",
        "finishedAt": request.finished_at.isoformat() + "Z" if request.finished_at else None,
    }
    data["kind"] = request.kind
    if request.is_season:
        states = [e.state for e in request.episodes]
        data.update(
            season=request.season,
            label=f"Stagione {request.season}" if request.season else "Speciali",
            episodeCount=len(states),
            episodesReady=states.count(EpisodeState.READY),
            episodesMissing=states.count(EpisodeState.MISSING),
            canRetry=request.state in (RequestState.FAILED, RequestState.CANCELLED)
            or (request.state == RequestState.READY and EpisodeState.MISSING in states),
        )
        if with_copies:
            data["episodes"] = [
                {"episode": e.episode, "title": e.title, "airDate": e.air_date, "state": e.state}
                for e in request.episodes
            ]
    if with_copies:
        data["copies"] = [copy_row_json(c, request.copy_id) for c in request.copies]
    return data
