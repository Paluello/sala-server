from sala_server.preferences import Preferences
from sala_server.scoring import GB, Copy, rank_copies, score_copy

PREFS = Preferences(configured=True, audio_languages=["it"], original_languages=["en"], subtitle_languages=["it"])


def make(title: str, gb: float = 10, seeders: int = 50, infohash: str | None = None) -> Copy:
    return Copy(title=title, size_bytes=int(gb * GB), seeders=seeders, infohash=infohash)


def test_italian_audio_wins_over_original():
    ranked = rank_copies(
        [
            make("Matrix.1999.1080p.BluRay.x264-A", infohash="a"),
            make("Matrix.1999.ITA.1080p.BluRay.x264-B", infohash="b"),
        ],
        PREFS,
        "en",
        1999,
    )
    assert ranked[0].copy.infohash == "b"
    assert "Audio in italiano" in ranked[0].reasons
    assert ranked[1].auto_ok  # English original is accepted too
    assert "Audio nella lingua originale (inglese)" in ranked[1].reasons


def test_original_language_only_when_allowed():
    scored = score_copy(make("Amelie.2001.1080p.BluRay.x264"), PREFS, "fr", 2001)
    assert not scored.auto_ok
    assert scored.problems[0] == "Audio solo in francese"


def test_untagged_italian_film_counts_as_italian():
    scored = score_copy(make("La.Grande.Bellezza.2013.1080p.BluRay.x264"), PREFS, "it", 2013)
    assert scored.auto_ok
    assert "Audio in italiano (lingua originale)" in scored.reasons


def test_4k_over_the_limit_needs_a_choice():
    scored = score_copy(make("Matrix.1999.ITA.2160p.BluRay.REMUX.HEVC", gb=64), PREFS, "en", 1999)
    assert not scored.auto_ok
    assert "Pesa 64 GB, oltre il limite di 25 GB" in scored.problems


def test_cam_and_nobody_sharing_are_never_chosen():
    assert not score_copy(make("Matrix.1999.ITA.HDCAM"), PREFS, "en").auto_ok
    lonely = score_copy(make("Matrix.1999.ITA.1080p.WEB-DL", seeders=0), PREFS, "en")
    assert not lonely.auto_ok
    assert "Nessuno la condivide adesso" in lonely.problems


def test_wrong_year_is_another_film():
    scored = score_copy(make("Matrix.2021.ITA.1080p.WEB-DL"), PREFS, "en", 1999)
    assert not scored.auto_ok
    assert "Sembra un altro film (anno 2021)" in scored.problems


def test_resolution_cap_and_avoid_words():
    prefs = PREFS.model_copy(update={"max_resolution": 1080, "avoid_words": ["3D"]})
    assert not score_copy(make("Matrix.1999.ITA.2160p.WEB-DL", gb=15), prefs, "en").auto_ok
    assert not score_copy(make("Matrix.1999.ITA.1080p.3D.BluRay"), prefs, "en").auto_ok


def test_doubles_keep_the_most_shared():
    ranked = rank_copies(
        [
            make("Matrix.1999.ITA.1080p.WEB-DL", seeders=5, infohash="X"),
            make("Matrix.1999.ITA.1080p.WEB-DL", seeders=90, infohash="x"),
        ],
        PREFS,
        "en",
    )
    assert len(ranked) == 1
    assert ranked[0].copy.seeders == 90


def test_subtitles_add_a_reason():
    scored = score_copy(make("Matrix.1999.1080p.WEB-DL.SubITA"), PREFS, "en")
    assert "Sottotitoli in italiano" in scored.reasons
