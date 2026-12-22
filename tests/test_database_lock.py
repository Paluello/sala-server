"""While Sala waits for an answer from outside, others can write: SQLite has one writer at a time, and a
search in the sources can last longer than the five seconds the others wait ("database is locked")."""

from __future__ import annotations

import sqlite3

import pytest

from sala_server.models import RequestState
from tests.conftest import SHOW, copy


def write_now(settings) -> None:
    """Fails at once if somebody holds the database."""
    connection = sqlite3.connect(settings.database_path, timeout=0)
    try:
        connection.execute("UPDATE users SET name = name")
        connection.commit()
    finally:
        connection.close()


def writing_during(target, name: str, settings, calls: list[str]):
    original = getattr(target, name)

    async def wrapped(*args, **kwargs):
        write_now(settings)
        calls.append(name)
        return await original(*args, **kwargs)

    setattr(target, name, wrapped)


@pytest.mark.parametrize(
    ("body", "search"),
    [
        ({"tmdbId": 603}, "search_all"),
        ({"tmdbId": SHOW["tmdbId"], "kind": "tv", "season": 1}, "search_all_seasons"),
    ],
)
async def test_a_search_does_not_hold_the_database(ctx, body, search):
    headers = await ctx.login()
    await ctx.setup(headers)
    ctx.torznab.copies = [copy("Matrix.1999.ITA.1080p.BluRay.x264-A")]
    r = await ctx.client.post("/api/v1/requests", json=body, headers=headers)
    calls: list[str] = []
    writing_during(ctx.torznab, search, ctx.settings, calls)
    await ctx.tick()
    assert calls == [search]
    request = await ctx.get(r.json()["request"]["id"], headers)
    assert "locked" not in (request["message"] or "")


async def test_asking_for_a_whole_series_does_not_hold_the_database(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    calls: list[str] = []
    writing_during(ctx.tmdb, "season", ctx.settings, calls)
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": SHOW["tmdbId"], "kind": "tv"}, headers=headers)
    assert r.status_code == 200, r.text
    assert len(calls) == 2


async def test_a_search_cut_by_a_restart_starts_again(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    ctx.torznab.copies = [copy("Matrix.1999.ITA.1080p.BluRay.x264-A")]
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": 603}, headers=headers)
    connection = sqlite3.connect(ctx.settings.database_path)
    connection.execute("UPDATE requests SET state = ?", (RequestState.SEARCHING,))
    connection.commit()
    connection.close()
    await ctx.tick()
    assert (await ctx.get(r.json()["request"]["id"], headers))["state"] == "downloading"
