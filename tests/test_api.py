from sala_server.clients.jellyfin import LibraryMovie
from tests.conftest import copy


async def test_health_before_setup(ctx):
    body = (await ctx.client.get("/api/v1/health")).json()
    assert body["name"] == "Sala-server"
    assert body["setupNeeded"] is True
    assert body["catalog"] == "not_configured"
    assert body["sources"] == 0


async def test_login(ctx):
    bad = await ctx.client.post("/api/v1/auth/login", json={"username": "mattia", "password": "no"})
    assert bad.status_code == 401
    assert bad.json()["error"]["code"] == "invalid_credentials"
    headers = await ctx.login()
    assert (await ctx.client.get("/api/v1/auth/me", headers=headers)).json()["isAdmin"] is True
    token = await ctx.client.post("/api/v1/auth/jellyfin", json={"token": "jf-token-mattia"})
    assert token.status_code == 200
    assert (await ctx.client.get("/api/v1/auth/me")).status_code == 401


async def test_first_start_preferences(ctx):
    admin = await ctx.login()
    body = {"audioLanguages": ["IT", "en", "it"], "acceptOriginalLanguage": True, "maxGb2160": 20}
    saved = (await ctx.client.put("/api/v1/settings/preferences", json=body, headers=admin)).json()
    assert saved["audioLanguages"] == ["it", "en"]
    assert saved["configured"] is True
    assert saved["maxGb2160"] == 20
    assert (await ctx.client.get("/api/v1/health")).json()["setupNeeded"] is False

    wrong = await ctx.client.put("/api/v1/settings/preferences", json={"audioLanguages": ["ita"]}, headers=admin)
    assert wrong.status_code == 422
    assert "two-letter" in wrong.json()["error"]["message"]
    none = {"audioLanguages": [], "acceptOriginalLanguage": False}
    assert (await ctx.client.put("/api/v1/settings/preferences", json=none, headers=admin)).status_code == 422


async def test_only_admins_change_settings(ctx):
    anna = await ctx.login("anna", "pw")
    r = await ctx.client.put("/api/v1/settings/preferences", json={"audioLanguages": ["it"]}, headers=anna)
    assert r.status_code == 403
    assert (await ctx.client.get("/api/v1/sources", headers=anna)).status_code == 403
    assert (await ctx.client.get("/api/v1/settings/preferences", headers=anna)).status_code == 200


async def test_tmdb_key_is_checked_and_never_returned(ctx):
    admin = await ctx.login()
    bad = await ctx.client.put("/api/v1/settings/tmdb", json={"apiKey": "wrong-key-wrong-key"}, headers=admin)
    assert bad.status_code == 422
    ok = await ctx.client.put("/api/v1/settings/tmdb", json={"apiKey": "valid-tmdb-key-123456"}, headers=admin)
    assert ok.json() == {"configured": True}
    assert (await ctx.client.get("/api/v1/settings/tmdb", headers=admin)).json() == {"configured": True}


async def test_sources_crud(ctx):
    admin = await ctx.login()
    bad = await ctx.client.post("/api/v1/sources", json={"name": "x", "url": "ftp://a/b/c"}, headers=admin)
    assert bad.status_code == 422
    created = (
        await ctx.client.post(
            "/api/v1/sources", json={"name": "Casa", "url": "http://indexer:9117/api", "apiKey": "k"}, headers=admin
        )
    ).json()
    assert created["hasApiKey"] is True and "apiKey" not in created
    sid = created["id"]
    updated = await ctx.client.put(
        f"/api/v1/sources/{sid}", json={"name": "Casa 2", "url": "http://indexer:9117/api"}, headers=admin
    )
    assert updated.json()["hasApiKey"] is True  # empty key keeps the saved one
    assert (await ctx.client.post(f"/api/v1/sources/{sid}/test", headers=admin)).json()["ok"] is True
    ctx.torznab.failing.add("Casa 2")
    assert (await ctx.client.post(f"/api/v1/sources/{sid}/test", headers=admin)).json()["ok"] is False
    assert (await ctx.client.delete(f"/api/v1/sources/{sid}", headers=admin)).status_code == 204
    assert (await ctx.client.get("/api/v1/sources", headers=admin)).json() == []


async def test_catalog_needs_the_key(ctx):
    headers = await ctx.login()
    r = await ctx.client.get("/api/v1/catalog/search", params={"q": "matrix"}, headers=headers)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "catalog_not_configured"


async def test_search_and_movie_page(ctx):
    admin = await ctx.login()
    await ctx.setup(admin, catalogLanguage="it-IT")
    results = (await ctx.client.get("/api/v1/catalog/search", params={"q": "matrix"}, headers=admin)).json()
    assert results["results"][0]["title"] == "Matrix"
    assert results["results"][0]["inLibrary"] is False
    assert ctx.tmdb.languages[-1] == "it-IT"

    page = (await ctx.client.get("/api/v1/movies/603", headers=admin)).json()
    assert page["inLibrary"] is None
    ctx.jellyfin.library.append(LibraryMovie("jf-1", "Matrix", 1999, "603", "tt0133093", "/movies/m.mkv", 1920))
    ctx.app.state.services.library.forget()  # what the worker does when a film arrives
    page = (await ctx.client.get("/api/v1/movies/603", headers=admin)).json()
    assert page["inLibrary"] == {"jellyfinId": "jf-1", "name": "Matrix", "year": 1999, "width": 1920}
    results = (await ctx.client.get("/api/v1/catalog/search", params={"q": "matrix"}, headers=admin)).json()
    assert results["results"][0]["inLibrary"] is True
    assert (await ctx.client.get("/api/v1/movies/1", headers=admin)).status_code == 404


async def test_trending_for_the_home_page(ctx):
    admin = await ctx.login()
    r = await ctx.client.get("/api/v1/catalog/trending", headers=admin)
    assert r.status_code == 409
    await ctx.setup(admin, catalogLanguage="it-IT")
    results = (await ctx.client.get("/api/v1/catalog/trending", headers=admin)).json()["results"]
    assert results[0]["title"] == "Matrix"
    assert results[0]["backdropUrl"].endswith("b.jpg")
    assert ctx.tmdb.languages[-1] == "it-IT"


async def test_copies_best_first(ctx):
    admin = await ctx.login()
    await ctx.setup(admin)
    ctx.torznab.copies = [
        copy("The.Matrix.1999.1080p.BluRay.x264-A", infohash="a" * 40),
        copy("Matrix.1999.ITA.ENG.1080p.BluRay.x264-B", infohash="b" * 40),
        copy("Matrix.1999.ITA.2160p.BluRay.REMUX", gb=70, infohash="c" * 40),
        copy("Matrix.1999.HDCAM.ITA", infohash="d" * 40),
    ]
    body = (await ctx.client.get("/api/v1/movies/603/copies", headers=admin)).json()
    assert ctx.torznab.queries[-1] == {
        "imdb_id": "tt0133093",
        "title": "The Matrix",
        "year": 1999,
        "local_title": "Matrix",
    }
    assert body["chosenId"] == "b" * 40
    assert body["needsChoice"] is False
    first = body["copies"][0]
    assert first["audio"] == "it" and first["resolution"] == 1080
    assert "Audio in italiano e inglese" in first["reasons"]
    assert "Condivisa da 50 persone" in first["reasons"]
    remux = next(c for c in body["copies"] if c["id"] == "c" * 40)
    assert remux["autoOk"] is False


async def test_copies_needs_a_choice_and_reports_broken_sources(ctx):
    admin = await ctx.login()
    await ctx.setup(admin)
    ctx.torznab.copies = [copy("Matrix.1999.GERMAN.1080p.BluRay")]
    ctx.torznab.failing.add("Casa")
    body = (await ctx.client.get("/api/v1/movies/603/copies", headers=admin)).json()
    assert body["chosenId"] is None
    assert body["needsChoice"] is True
    assert body["sourceErrors"] == [{"source": "Casa", "message": "La fonte non risponde"}]


async def test_copies_without_sources(ctx):
    admin = await ctx.login()
    await ctx.client.put("/api/v1/settings/tmdb", json={"apiKey": "valid-tmdb-key-123456"}, headers=admin)
    r = await ctx.client.get("/api/v1/movies/603/copies", headers=admin)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "no_sources"


async def test_settings_page_is_served(ctx):
    page = await ctx.client.get("/")
    assert page.status_code == 200
    assert "<title>Sala</title>" in page.text
    assert (await ctx.client.get("/app.js")).status_code == 200


async def test_events_accept_token_in_query(ctx):
    from sala_server.deps import stream_user

    headers = await ctx.login()
    token = headers["Authorization"].split()[1]
    services = ctx.app.state.services
    async with services.sessions() as session:
        user = await stream_user(services, session, None, token)
    assert user.id == "u-mattia"


def test_library_index_matches_ids_and_titles():
    from sala_server.library import LibrarySnapshot

    index = LibrarySnapshot(
        [
            LibraryMovie("1", "Il sorpasso", 1962, "5156", None, None),
            LibraryMovie("2", "La dolce vita", 1960, None, "tt0053779", None),
        ]
    )
    assert index.find(5156, None, ["Altro titolo"], 1962)
    assert index.find(999, "tt0053779", ["x"], None)
    assert index.find(1, None, ["La Dolce Vita"], 1961)
    assert not index.find(1, None, ["La dolce vita"], 1990)
    assert not index.find(2, None, ["Matrix"], 1999)
