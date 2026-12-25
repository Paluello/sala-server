import asyncio
from pathlib import Path

from sala_server.clients.jellyfin import LibraryMovie
from sala_server.dub import DifferentCut, DubError
from tests.conftest import copy

GB = 1024**3
FILM = [("Matrix.1999.ITA.1080p/Matrix.1999.ITA.1080p.mkv", 8 * GB), ("Matrix.1999.ITA.1080p/Matrix.ita.srt", 100)]
FOLDER = "Matrix (1999) [tmdbid-603]"


async def start(ctx, *copies, **prefs):
    headers = await ctx.login()
    await ctx.setup(headers, **prefs)
    ctx.torznab.copies = list(copies) or [copy("Matrix.1999.ITA.1080p.BluRay.x264-A")]
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": 603}, headers=headers)
    assert r.status_code == 200, r.text
    assert r.json()["created"] is True
    assert r.json()["request"]["backdropUrl"].endswith("b.jpg")
    return headers, r.json()["request"]["id"]


async def test_from_request_to_jellyfin(ctx):
    headers, rid = await start(ctx)
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["state"] == "downloading"
    assert req["copies"][0]["chosen"] is True
    assert "Audio in italiano" in req["copies"][0]["reasons"]

    await ctx.tick()  # added to the engine
    infohash = ctx.engine.only()
    assert ctx.engine.paths[infohash] == ctx.settings.downloads_dir / f"r{rid}"
    ctx.engine.metadata(infohash, FILM, peers=38)
    ctx.engine.progress(infohash, 0.4)
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["progress"] == 0.4
    assert req["message"] == "Lo ricevi da 38 persone"
    assert req["group"] == "coming"

    ctx.engine.finish(infohash)
    await ctx.tick(3)  # importing, refreshing, ready
    req = await ctx.get(rid, headers)
    assert req["state"] == "ready", req
    assert req["group"] == "ready"
    assert req["sharing"] is True
    target = ctx.settings.movies_dir / FOLDER / f"{FOLDER}.mkv"
    assert target.samefile(ctx.settings.downloads_dir / f"r{rid}" / FILM[0][0])
    assert (ctx.settings.movies_dir / FOLDER / f"{FOLDER}.it.srt").exists()
    assert ctx.jellyfin.refresh_calls == 1

    # Shares until the hours chosen, then the download goes and the film in the library stays.
    ctx.clock.advance(hours=73)
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["sharing"] is False
    assert ctx.engine.removed == [(infohash, True)]
    assert not (ctx.settings.downloads_dir / f"r{rid}").exists()
    assert target.read_bytes() == b"x" * 16


async def test_share_stops_at_ratio(ctx):
    headers, rid = await start(ctx)
    await ctx.tick(2)
    infohash = ctx.engine.only()
    ctx.engine.metadata(infohash, FILM)
    ctx.engine.finish(infohash)
    await ctx.tick(3)
    status = ctx.engine.torrents[infohash]
    status.uploaded_bytes = status.total_bytes  # ratio 1.0
    await ctx.tick()
    assert (await ctx.get(rid, headers))["sharing"] is False


async def test_one_request_per_film(ctx):
    headers, rid = await start(ctx)
    again = await ctx.client.post("/api/v1/requests", json={"tmdbId": 603}, headers=await ctx.login("anna", "pw"))
    assert again.json()["created"] is False
    assert again.json()["request"]["id"] == rid
    anna = await ctx.login("anna", "pw")
    assert (await ctx.client.get(f"/api/v1/requests/{rid}", headers=anna)).status_code == 404
    assert len((await ctx.client.get("/api/v1/requests", headers=headers)).json()["requests"]) == 1


async def test_needs_a_choice_then_pick(ctx):
    headers, rid = await start(ctx, copy("Matrix.1999.ITA.2160p.BluRay.REMUX", gb=70), copy("Matrix.1999.GERMAN.1080p"))
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["state"] == "needs_pick"
    assert req["group"] == "choose"
    remux = req["copies"][0]
    assert "Pesa 70 GB, oltre il limite di 25 GB" in remux["problems"]
    picked = await ctx.client.post(f"/api/v1/requests/{rid}/pick", json={"copyId": remux["id"]}, headers=headers)
    assert picked.status_code == 200, picked.text
    assert picked.json()["state"] == "downloading"
    await ctx.tick()
    assert ctx.engine.added == [f"magnet:?xt=urn:btih:{ctx.engine.only()}"]


async def test_bad_copy_moves_to_the_next(ctx):
    first = copy("Matrix.1999.ITA.1080p.BluRay.x264-A", seeders=500)
    second = copy("Matrix.1999.ITA.1080p.WEB-DL.x264-B", seeders=40)
    headers, rid = await start(ctx, first, second)
    await ctx.tick(2)
    ctx.engine.metadata(first.infohash, [("Matrix.1999.ITA.1080p.exe", 900 * 1024**2)])
    await ctx.tick()
    req = await ctx.get(rid, headers)
    failed = next(c for c in req["copies"] if c["title"] == first.title)
    assert failed["status"] == "failed"
    assert failed["failure"] == "Contiene programmi invece di un film"
    assert req["message"].endswith("provo un'altra copia")
    assert (first.infohash, True) in ctx.engine.removed
    await ctx.tick()
    assert ctx.engine.only() == second.infohash


async def test_last_copy_failing_fails_the_request(ctx):
    headers, rid = await start(ctx)
    ctx.engine.bad_links.add(ctx.torznab.copies[0].link)
    await ctx.tick(2)
    req = await ctx.get(rid, headers)
    assert req["state"] == "failed"
    assert req["message"] == "Il file della copia non è valido. Non restano altre copie"
    retried = await ctx.client.post(f"/api/v1/requests/{rid}/retry", headers=headers)
    assert retried.json()["state"] == "queued"


async def test_stalled_download_tries_another_copy(ctx):
    a, b = copy("Matrix.1999.ITA.1080p.BluRay-A", seeders=90), copy("Matrix.1999.ITA.1080p.BluRay-B", seeders=10)
    headers, rid = await start(ctx, a, b)
    await ctx.tick(2)
    ctx.engine.metadata(a.infohash, FILM, peers=0)
    ctx.clock.advance(hours=7)
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["message"] == "Ferma da 6 ore: provo un'altra copia"


async def test_download_slots(ctx):
    headers = await ctx.login()
    await ctx.setup(headers, maxActiveDownloads=1)
    ctx.torznab.copies = [copy("Matrix.1999.ITA.1080p.BluRay-A")]
    first = (await ctx.client.post("/api/v1/requests", json={"tmdbId": 603}, headers=headers)).json()["request"]["id"]
    await ctx.tick(2)
    # A second film: same fake catalog, so make the first look finished to free the tmdb id.
    from sqlalchemy import update

    from sala_server.models import Request

    async with ctx.app.state.services.sessions() as session:
        await session.execute(update(Request).where(Request.id == first).values(tmdb_id=1))
        await session.commit()
    second = (await ctx.client.post("/api/v1/requests", json={"tmdbId": 603}, headers=headers)).json()["request"]["id"]
    ctx.torznab.copies = [copy("Matrix.1999.ITA.1080p.WEB-DL-B")]
    await ctx.tick(2)
    assert (await ctx.get(second, headers))["message"] == "In coda: altri film stanno arrivando"
    assert len(ctx.engine.torrents) == 1


async def test_cancel(ctx):
    headers, rid = await start(ctx)
    await ctx.tick(2)
    infohash = ctx.engine.only()
    r = await ctx.client.post(f"/api/v1/requests/{rid}/cancel", headers=headers)
    assert r.json()["state"] == "cancelled"
    assert ctx.engine.removed == [(infohash, True)]
    assert (await ctx.client.post(f"/api/v1/requests/{rid}/cancel", headers=headers)).status_code == 409


async def test_already_in_library_and_better_copy(ctx, tmp_path: Path):
    headers = await ctx.login()
    await ctx.setup(headers)
    old = ctx.settings.movies_dir / "Matrix (1999)" / "Matrix.avi"
    old.parent.mkdir(parents=True)
    old.write_bytes(b"old")
    ctx.settings.jellyfin_movies_path = "/media/film"
    ctx.jellyfin.library.append(
        LibraryMovie("jf-1", "Matrix", 1999, "603", None, "/media/film/Matrix (1999)/Matrix.avi")
    )
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": 603}, headers=headers)
    assert r.status_code == 409
    assert r.json()["error"]["code"] == "already_in_library"

    ctx.torznab.copies = [copy("Matrix.1999.ITA.2160p.WEB-DL.HDR.x265-A", gb=18)]
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": 603, "replace": True}, headers=headers)
    rid = r.json()["request"]["id"]
    assert r.json()["request"]["replaces"] is True
    await ctx.tick(2)
    infohash = ctx.engine.only()
    ctx.engine.metadata(infohash, [("Matrix.2160p.mkv", 18 * GB)])
    ctx.engine.finish(infohash)
    await ctx.tick(3)
    assert (await ctx.get(rid, headers))["state"] == "ready"
    assert not old.exists()
    assert not old.parent.exists()
    trashed = list((ctx.settings.trash_dir).glob("*/Matrix.avi"))
    assert len(trashed) == 1
    assert (ctx.settings.movies_dir / FOLDER / f"{FOLDER}.mkv").exists()

    # After 30 days the trash is emptied.
    ctx.clock.advance(days=31)
    ctx.worker._last_trash_sweep = None
    await ctx.tick()
    assert not list(ctx.settings.trash_dir.glob("*/Matrix.avi"))


async def test_jellyfin_down_still_ready(ctx):
    headers, rid = await start(ctx)
    ctx.jellyfin.refresh_fails = True
    await ctx.tick(2)
    infohash = ctx.engine.only()
    ctx.engine.metadata(infohash, FILM)
    ctx.engine.finish(infohash)
    await ctx.tick(3)
    req = await ctx.get(rid, headers)
    assert req["state"] == "ready"
    assert req["message"] == "Jellyfin non ha risposto: il film comparirà alla prossima scansione"


async def test_restart_adds_the_download_again(ctx):
    headers, rid = await start(ctx)
    await ctx.tick(2)
    infohash = ctx.engine.only()
    ctx.engine.torrents.clear()  # the engine forgot it, like after a restart
    await ctx.tick()
    assert ctx.engine.added.count(f"magnet:?xt=urn:btih:{infohash}") == 2
    assert (await ctx.get(rid, headers))["state"] == "downloading"


async def test_events_reach_owner_and_admins(ctx):
    headers, rid = await start(ctx)
    me = ctx.worker.events.subscribe("u-mattia", True)
    other = ctx.worker.events.subscribe("u-anna", False)
    await ctx.tick()
    event, data = me.queue.get_nowait()
    assert event == "request" and data["id"] == rid
    assert other.queue.empty()


async def test_limits_go_to_the_engine(ctx):
    headers = await ctx.login()
    await ctx.setup(headers, downloadKbps=5000, uploadKbps=800)
    await ctx.tick()
    assert ctx.engine.limits == (5000, 800)


async def finish_film(ctx):
    infohash = ctx.engine.only()
    ctx.engine.metadata(infohash, FILM)
    ctx.engine.finish(infohash)
    await ctx.tick(3)


async def test_no_copy_with_both_languages_asks(ctx):
    only_english, only_italian = copy("Matrix.1999.1080p.BluRay.x264-A"), copy("Matrix.1999.ITA.1080p.WEB-DL-B")
    headers, rid = await start(ctx, only_english, only_italian, askWithoutBoth=True)
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["state"] == "needs_pick"
    assert req["message"] == "Ti serve una scelta: nessuna copia dice di avere italiano e inglese insieme"
    assert ctx.torznab.queries[-1]["local_title"] == "Matrix"
    page = (await ctx.client.get("/api/v1/movies/603/copies", headers=headers)).json()
    assert page["chosenId"] is None and page["needsChoice"] is True
    picked = await ctx.client.post(
        f"/api/v1/requests/{rid}/pick", json={"copyId": req["copies"][0]["id"]}, headers=headers
    )
    assert picked.json()["state"] == "downloading"


async def test_failed_copy_with_both_does_not_fall_back_to_one_language(ctx):
    both, english = copy("Matrix.1999.ITA.ENG.1080p.WEB-DL-A"), copy("Matrix.1999.1080p.BluRay.x264-B")
    headers, rid = await start(ctx, both, english, askWithoutBoth=True)
    await ctx.tick()
    assert (await ctx.get(rid, headers))["state"] == "downloading"
    ctx.engine.bad_links.add(both.link)
    await ctx.tick()
    req = await ctx.get(rid, headers)
    assert req["state"] == "needs_pick"
    assert req["message"].endswith("Scegli un'altra copia")


async def test_says_when_the_file_misses_a_language(ctx, monkeypatch):
    monkeypatch.setattr("sala_server.worker.file_audio_languages", lambda path: ["en"])
    headers, rid = await start(ctx, copy("Matrix.1999.ITA.ENG.1080p.WEB-DL-A"), askWithoutBoth=True)
    await ctx.tick(2)
    await finish_film(ctx)
    req = await ctx.get(rid, headers)
    assert req["state"] == "ready"
    assert req["message"] == "In Jellyfin, ma nel file manca l'audio in italiano"
    assert req["copies"][0]["fileAudio"] == ["en"]


async def test_a_track_without_language_is_not_called_missing(ctx, monkeypatch):
    monkeypatch.setattr("sala_server.worker.file_audio_languages", lambda path: ["en", None])
    headers, rid = await start(ctx, copy("Matrix.1999.ITA.ENG.1080p.WEB-DL-A"))
    await ctx.tick(2)
    await finish_film(ctx)
    assert (await ctx.get(rid, headers))["message"] is None


async def add_language(ctx, monkeypatch, *copies, outcome=("en", "it"), owned=("en",)):
    """Italian asked for a film that Jellyfin has only in English. `outcome` is what adding the track gives."""
    old = ctx.settings.movies_dir / "Vecchi" / "Matrix.mkv"
    old.parent.mkdir(parents=True)
    old.write_bytes(b"old")
    (old.parent / "Matrix.en.srt").write_text("hi")
    ctx.jellyfin.library = [LibraryMovie("m1", "Matrix", 1999, "603", None, str(old))]
    ctx.added = []

    async def add_track(film, other, language, title, output):
        ctx.added.append((film, other.name, language))
        await asyncio.sleep(0)
        if isinstance(outcome, Exception):
            raise outcome
        output.write_bytes(b"both")
        return list(outcome)

    monkeypatch.setattr("sala_server.worker.add_track", add_track)
    monkeypatch.setattr("sala_server.worker.file_audio_languages", lambda path: list(owned))
    headers = await ctx.login()
    # Italian is not even among the preferences: the request says it.
    await ctx.setup(headers, audioLanguages=["en"], askWithoutBoth=True)
    ctx.torznab.copies = list(copies)
    assert (await ctx.client.post("/api/v1/requests", json={"tmdbId": 603}, headers=headers)).status_code == 409
    r = await ctx.client.post("/api/v1/requests", json={"tmdbId": 603, "language": "it"}, headers=headers)
    assert r.status_code == 200, r.text
    assert r.json()["request"]["language"] == "it"
    return headers, r.json()["request"]["id"], old


async def receive(ctx):
    infohash = ctx.engine.only()
    ctx.engine.metadata(infohash, FILM)
    ctx.engine.finish(infohash)
    for _ in range(5):
        await ctx.tick()
        await asyncio.sleep(0.01)


async def test_language_added_to_the_film_that_is_there(ctx, monkeypatch):
    english = copy("Matrix.1999.2160p.WEB-DL", gb=18, seeders=900)
    heavy, light = copy("Matrix.1999.ITA.2160p.WEB-DL-A", gb=20), copy("Matrix.1999.ITA.1080p.WEB-DL-B", gb=3)
    headers, rid, old = await add_language(ctx, monkeypatch, english, heavy, light)
    await ctx.tick(2)
    req = await ctx.get(rid, headers)
    # Only its audio is used, so the lighter one; it does not ask about the missing English, the film has it.
    assert [c["title"] for c in req["copies"]] == [light.title, heavy.title]
    assert req["state"] == "downloading"
    await receive(ctx)
    req = await ctx.get(rid, headers)
    assert (req["state"], req["message"]) == ("ready", None)
    assert ctx.added == [(old, "Matrix.1999.ITA.1080p.mkv", "it")]
    assert sorted(p.name for p in old.parent.iterdir()) == [
        "Matrix - italiano.en.srt",
        "Matrix - italiano.mkv",
        "Matrix.en.srt",
    ]
    assert (old.parent / "Matrix - italiano.mkv").read_bytes() == b"both"
    assert [p.read_bytes() for p in ctx.settings.trash_dir.rglob("Matrix.mkv")] == [b"old"]


async def test_language_with_another_cut_leaves_the_film_alone(ctx, monkeypatch):
    copies = [copy(f"Matrix.1999.ITA.1080p.WEB-DL-{n}", gb=3 + n) for n in range(5)]
    headers, rid, old = await add_language(
        ctx, monkeypatch, *copies, outcome=DifferentCut("Il montaggio è diverso da quello del tuo film")
    )
    await ctx.tick(2)
    for _ in range(3):
        await receive(ctx)
    req = await ctx.get(rid, headers)
    assert len(ctx.added) == 3  # then it stops receiving whole films by itself
    assert req["state"] == "needs_pick"
    assert req["message"] == "Il montaggio è diverso da quello del tuo film. Scegli un'altra copia"
    assert old.read_bytes() == b"old"
    assert not ctx.settings.trash_dir.exists()


async def test_language_that_cannot_be_written(ctx, monkeypatch):
    headers, rid, old = await add_language(
        ctx, monkeypatch, copy("Matrix.1999.ITA.1080p.WEB-DL"), outcome=DubError("Non riesco ad aggiungere la traccia")
    )
    await ctx.tick(2)
    await receive(ctx)
    req = await ctx.get(rid, headers)
    assert (req["state"], req["message"]) == ("failed", "Non riesco ad aggiungere la traccia")
    assert old.read_bytes() == b"old"


async def test_language_not_shared_or_already_there(ctx, monkeypatch):
    headers, rid, _ = await add_language(ctx, monkeypatch, copy("Matrix.1999.1080p.WEB-DL-A"))
    await ctx.tick()
    assert (await ctx.get(rid, headers))["message"] == "Nessuno lo condivide in italiano adesso"
    monkeypatch.setattr("sala_server.worker.file_audio_languages", lambda path: ["en", "it"])
    await ctx.client.post(f"/api/v1/requests/{rid}/retry", headers=headers)
    await ctx.tick()
    assert (await ctx.get(rid, headers))["message"] == "Il tuo film ha già l'audio in italiano"


async def test_cancel_while_the_language_is_added(ctx, monkeypatch):
    headers, rid, old = await add_language(ctx, monkeypatch, copy("Matrix.1999.ITA.1080p.WEB-DL"))
    stopped = asyncio.Event()

    async def forever(*_):
        try:
            await asyncio.Event().wait()
        finally:
            stopped.set()

    monkeypatch.setattr("sala_server.worker.add_track", forever)
    await ctx.tick(2)
    await receive(ctx)
    assert (await ctx.get(rid, headers))["message"] == "Aggiungo l'audio in italiano al tuo film"
    r = await ctx.client.post(f"/api/v1/requests/{rid}/cancel", headers=headers)
    assert r.json()["state"] == "cancelled", r.text
    assert stopped.is_set() and old.exists()
