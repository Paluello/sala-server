import shutil

from sala_server.clients.jellyfin import LibraryEpisode, LibrarySeries
from tests.conftest import SHOW, copy

GB = 1024**3
SHOW_ID = SHOW["tmdbId"]
FOLDER = "Scissione (2022) [tmdbid-95396]"


def pack_files(prefix: str = "Severance.S02.1080p", episodes=range(1, 11)):
    files = [(f"{prefix}/Severance.S02E{n:02d}.1080p.ITA.ENG.mkv", 2 * GB) for n in episodes]
    files.append((f"{prefix}/Severance.S02E05.ita.srt", 100))
    files.append((f"{prefix}/Sample/Severance.S02E01.sample.mkv", 10_000))
    return files


def have_season_one_and_three_of_two(ctx, path: str | None = None):
    ctx.jellyfin.series = [LibrarySeries("jf-sev", "Scissione", 2022, str(SHOW_ID), "371980", None, path)]
    ctx.jellyfin.episodes = [LibraryEpisode(1, n, None, None) for n in range(1, 10)] + [
        LibraryEpisode(2, n, None, None) for n in (1, 2, 3)
    ]


async def ask(ctx, headers, **body):
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": SHOW_ID, "kind": "tv", **body}, headers=headers)
    assert r.status_code == 200, r.text
    return r.json()


async def test_search_finds_films_and_series(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    r = await ctx.client.get("/api/v1/catalog/search", params={"q": "sev", "kind": "all"}, headers=headers)
    assert [x["kind"] for x in r.json()["results"]] == ["movie", "tv"]
    # The apps written before series still get films only.
    r = await ctx.client.get("/api/v1/catalog/search", params={"q": "sev"}, headers=headers)
    assert all("kind" not in x or x["kind"] == "movie" for x in r.json()["results"])
    r = await ctx.client.get("/api/v1/catalog/trending", params={"kind": "tv"}, headers=headers)
    assert r.json()["results"][0]["kind"] == "tv"


async def test_series_and_season_pages(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    have_season_one_and_three_of_two(ctx)
    r = await ctx.client.get(f"/api/v1/series/{SHOW_ID}", headers=headers)
    assert r.status_code == 200, r.text
    page = r.json()
    assert page["inLibrary"]["jellyfinId"] == "jf-sev"
    seasons = {s["season"]: s for s in page["seasons"]}
    assert seasons[1]["inLibrary"] == 9 and seasons[2]["inLibrary"] == 3
    assert seasons[3]["aired"] is False

    r = await ctx.client.get(f"/api/v1/series/{SHOW_ID}/seasons/2", headers=headers)
    states = {e["episode"]: e["state"] for e in r.json()["episodes"]}
    assert states[1] == "inLibrary" and states[4] == "missing" and states[10] == "notAired"


async def test_season_pack_only_missing_episodes(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    have_season_one_and_three_of_two(ctx)
    ctx.torznab.copies = [
        copy("Severance.S02.1080p.ATVP.WEB-DL.ITA.ENG-G", gb=20, seeders=80),
        copy("Severance.S02E04.1080p.WEB-DL.ITA.ENG-G", gb=2, seeders=200),
        copy("Severance.S01.1080p.WEB-DL.ITA-G", gb=18, seeders=300),
    ]
    data = await ask(ctx, headers, season=2)
    assert data["created"] is True
    req = data["request"]
    assert req["kind"] == "season" and req["season"] == 2 and req["episodeCount"] == 6  # E04-E09, E10 not out
    rid = req["id"]

    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["state"] == "downloading"
    chosen = next(c for c in req["copies"] if c["chosen"])
    assert chosen["title"].startswith("Severance.S02.1080p")
    assert "Tutti gli episodi che mancano" in chosen["reasons"]
    assert all("S01" not in c["title"] for c in req["copies"])  # the wrong season is left out
    assert ctx.torznab.season_queries[0] == {"tvdb_id": 371980, "title": "Severance", "season": 2, "episodes": None}

    await ctx.tick()
    infohash = ctx.engine.only()
    assert ctx.engine.paths[infohash] == ctx.settings.series_dir / ".sala-download" / f"r{rid}"
    ctx.engine.metadata(infohash, pack_files())
    await ctx.tick()
    wanted = ctx.engine.wanted[infohash]
    assert {p.split("/")[-1] for p in wanted} == {
        *(f"Severance.S02E{n:02d}.1080p.ITA.ENG.mkv" for n in range(4, 10)),
        "Severance.S02E05.ita.srt",
    }
    assert (await ctx.get(rid, headers))["sizeBytes"] == 6 * 2 * GB + 100

    ctx.engine.finish(infohash)
    await ctx.tick(3)
    req = await ctx.get(rid, headers)
    assert req["state"] == "ready", req
    assert req["episodesReady"] == 6 and req["message"] is None
    season_dir = ctx.settings.series_dir / FOLDER / "Season 02"
    assert sorted(p.name for p in season_dir.iterdir()) == sorted(
        [f"Scissione S02E{n:02d}.mkv" for n in range(4, 10)] + ["Scissione S02E05.it.srt"]
    )
    assert ctx.jellyfin.series_refresh_calls == 1 and ctx.jellyfin.refresh_calls == 0
    assert req["sharing"] is True


async def test_existing_folder_and_season_folder_are_kept(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    own = ctx.settings.series_dir / "Severance"
    (own / "Stagione 2").mkdir(parents=True)
    have_season_one_and_three_of_two(ctx, path=str(own))
    ctx.torznab.copies = [copy("Severance.S02.1080p.WEB-DL.ITA.ENG-G", gb=20)]
    rid = (await ask(ctx, headers, season=2, episodes=[4]))["request"]["id"]
    await ctx.tick(2)
    infohash = ctx.engine.only()
    ctx.engine.metadata(infohash, pack_files())
    await ctx.tick()
    ctx.engine.finish(infohash)
    await ctx.tick(3)
    assert (await ctx.get(rid, headers))["state"] == "ready"
    assert (own / "Stagione 2" / "Scissione S02E04.mkv").exists()
    assert not (ctx.settings.series_dir / FOLDER).exists()


async def test_pack_without_an_episode_then_single_episode(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    have_season_one_and_three_of_two(ctx)
    ctx.torznab.copies = [
        copy("Severance.S02.1080p.WEB-DL.ITA.ENG-G", gb=20, seeders=80),
        copy("Severance.S02E09.1080p.WEB-DL.ITA-H", gb=2, seeders=20),
    ]
    rid = (await ask(ctx, headers, season=2))["request"]["id"]
    await ctx.tick(2)
    first = ctx.engine.only()
    ctx.engine.metadata(first, pack_files(episodes=range(1, 9)))  # E09 is not in the pack
    await ctx.tick()
    ctx.engine.finish(first)
    await ctx.tick(2)  # finished, then imported: E04-E08 in, next copy for E09
    req = await ctx.get(rid, headers)
    assert req["state"] == "downloading" and req["episodesReady"] == 5
    assert req["message"] == "5 episodi pronti, cerco gli altri"
    assert (first, True) in ctx.engine.removed

    await ctx.tick()
    second = ctx.engine.only()
    ctx.engine.metadata(second, [("Severance.S02E09.1080p.WEB-DL.ITA-H.mkv", 2 * GB)])
    await ctx.tick()
    ctx.engine.finish(second)
    await ctx.tick(3)
    req = await ctx.get(rid, headers)
    assert req["state"] == "ready" and req["episodesReady"] == 6, req
    assert (ctx.settings.series_dir / FOLDER / "Season 02" / "Scissione S02E09.mkv").exists()


async def test_missing_episodes_then_retry(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    have_season_one_and_three_of_two(ctx)
    ctx.torznab.copies = [copy("Severance.S02.1080p.WEB-DL.ITA.ENG-G", gb=20)]
    rid = (await ask(ctx, headers, season=2))["request"]["id"]
    await ctx.tick(2)
    infohash = ctx.engine.only()
    ctx.engine.metadata(infohash, pack_files(episodes=range(1, 8)))
    await ctx.tick()
    ctx.engine.finish(infohash)
    await ctx.tick(3)
    req = await ctx.get(rid, headers)
    assert req["state"] == "ready"
    assert req["episodesReady"] == 4 and req["episodesMissing"] == 2
    assert req["message"] == "Mancano E08 e E09: nessuno li condivide adesso"
    assert req["canRetry"] is True

    ctx.torznab.copies = [copy("Severance.S02E08.1080p.ITA-H", gb=2), copy("Severance.S02E09.1080p.ITA-H", gb=2)]
    r = await ctx.client.post(f"/api/v1/requests/{rid}/retry", headers=headers)
    assert r.status_code == 200, r.text
    await ctx.tick()
    assert ctx.torznab.season_queries[-1]["episodes"] == [8, 9]
    req = await ctx.get(rid, headers)
    assert req["state"] == "downloading"
    assert {c["title"] for c in req["copies"]} == {"Severance.S02E08.1080p.ITA-H", "Severance.S02E09.1080p.ITA-H"}


async def test_copy_without_wanted_episodes_is_skipped(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    have_season_one_and_three_of_two(ctx)
    ctx.torznab.copies = [copy("Severance.S02.1080p.WEB-DL.ITA.ENG-G", gb=20)]
    rid = (await ask(ctx, headers, season=2))["request"]["id"]
    await ctx.tick(2)
    infohash = ctx.engine.only()
    ctx.engine.metadata(infohash, [("Severance.S02/Severance.S02E01.mkv", 2 * GB)])
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["state"] == "failed"
    assert req["message"].startswith("Non contiene gli episodi che mancano")


async def test_every_season_with_missing_episodes(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    ctx.jellyfin.series = []  # nothing in Jellyfin yet
    data = await ask(ctx, headers)
    assert [r["season"] for r in data["requests"]] == [1, 2]  # no specials, season 3 not out
    again = await ask(ctx, headers, season=1)
    assert again["created"] is False and again["request"]["season"] == 1


async def test_nothing_missing(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    have_season_one_and_three_of_two(ctx)
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": SHOW_ID, "kind": "tv", "season": 1}, headers=headers)
    assert r.status_code == 409 and r.json()["error"]["code"] == "already_in_library"


async def test_series_need_a_folder(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    shutil.rmtree(ctx.settings.series_dir)
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": SHOW_ID, "kind": "tv"}, headers=headers)
    assert r.status_code == 409 and r.json()["error"]["code"] == "series_not_configured"


async def test_size_is_judged_per_episode(ctx):
    headers = await ctx.login()
    await ctx.setup(headers)
    have_season_one_and_three_of_two(ctx)
    ctx.torznab.copies = [copy("Severance.S02.1080p.WEB-DL.ITA.ENG-G", gb=60)]  # 6 GB an episode
    rid = (await ask(ctx, headers, season=2))["request"]["id"]
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["state"] == "needs_pick"
    assert "Pesa 6.0 GB a episodio, oltre il limite di 4 GB" in req["copies"][0]["problems"]
