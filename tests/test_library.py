from sala_server.clients.jellyfin import LibraryMovie
from sala_server.library import LibraryCache, LibrarySnapshot


def movie(id_, name, year, tmdb=None, imdb=None, **kw):
    return LibraryMovie(id_, name, year, tmdb, imdb, f"/media/film/{name}.mkv", **kw)


def test_snapshot_finds_by_id_even_with_another_name():
    lib = LibrarySnapshot(
        [movie("a", "The Godfather", 1972, "238", "tt0068646"), movie("b", "Ladri di biciclette", 1948)]
    )
    assert lib.find(238, None, ["Il padrino"], 1972).id == "a"
    assert lib.find(999, "tt0068646", ["Altro"], 1972).id == "a"
    # No id in Jellyfin: title and year, one year off allowed.
    assert lib.find(5156, None, ["Ladri di Biciclette!"], 1949).id == "b"
    assert lib.find(5156, None, ["Ladri di biciclette"], 1960) is None


def test_snapshot_does_not_match_a_remake_by_title():
    lib = LibrarySnapshot([movie("a", "Dune", 2021, "438631")])
    assert lib.find(841, None, ["Dune"], 1984) is None
    assert lib.find(841, None, ["Dune"], 2021) is None  # same title and year but another TMDB id


async def test_cache_reloads_after_ttl_and_forget():
    now = [0.0]
    calls = []

    async def load():
        calls.append(1)
        return []

    cache = LibraryCache(load, ttl_seconds=60, clock=lambda: now[0])
    await cache.get()
    await cache.get()
    assert len(calls) == 1
    now[0] = 61
    await cache.get()
    assert len(calls) == 2
    cache.forget()
    await cache.get()
    assert len(calls) == 3


async def test_library_list_marks_and_posters(ctx):
    admin = await ctx.login()
    await ctx.setup(admin)
    ctx.jellyfin.library.extend(
        [movie("jf-1", "Matrix", 1999, "603", "tt0133093", has_image=True), movie("jf-2", "Film di casa", 2020)]
    )
    body = (await ctx.client.get("/api/v1/library", headers=admin)).json()
    assert [m["name"] for m in body["movies"]] == ["Matrix", "Film di casa"]
    assert body["movies"][0]["tmdbId"] == 603 and body["movies"][0]["hasPoster"] is True
    assert body["movies"][1]["tmdbId"] is None

    results = (await ctx.client.get("/api/v1/catalog/search", params={"q": "matrix"}, headers=admin)).json()["results"]
    assert results[0]["inLibrary"] is True
    trending = (await ctx.client.get("/api/v1/catalog/trending", headers=admin)).json()["results"]
    assert trending[0]["inLibrary"] is True

    token = admin["Authorization"].removeprefix("Bearer ")
    img = await ctx.client.get("/api/v1/library/jf-1/poster", params={"token": token})
    assert img.status_code == 200 and img.headers["content-type"] == "image/jpeg"
    assert (await ctx.client.get("/api/v1/library/jf-1/poster")).status_code == 401
    assert (await ctx.client.get("/api/v1/library/nope/poster", params={"token": token})).status_code == 404

    blocked = await ctx.client.post("/api/v1/requests", json={"tmdbId": 603}, headers=admin)
    assert blocked.status_code == 409
    assert blocked.json()["error"]["code"] == "already_in_library"


async def test_library_unavailable(ctx):
    admin = await ctx.login()
    await ctx.setup(admin)
    ctx.jellyfin.up = False
    r = await ctx.client.get("/api/v1/library", headers=admin)
    assert r.status_code == 503
    results = (await ctx.client.get("/api/v1/catalog/search", params={"q": "matrix"}, headers=admin)).json()["results"]
    assert results[0]["inLibrary"] is False
