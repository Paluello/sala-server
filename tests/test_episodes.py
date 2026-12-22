import pytest

from sala_server.episodes import EpisodeRef, covers, episode_files, episode_in_file, missing_text, parse_episode_ref
from sala_server.naming import TorrentFile, episode_file_stem
from sala_server.release import parse_release

GB = 1024**3


@pytest.mark.parametrize(
    ("name", "seasons", "episodes"),
    [
        ("Severance.S02E05.1080p.ATVP.WEB-DL.ITA.ENG.DDP5.1.H.264-G", (2,), (5,)),
        ("Severance S02E05E06 720p", (2,), (5, 6)),
        ("Severance.S02E05-E07.1080p", (2,), (5, 6, 7)),
        ("Severance.S02E05-07.1080p", (2,), (5, 6, 7)),
        ("Scissione 2x05 Titolo ITA", (2,), (5,)),
        ("Severance.S02E05.1080p.10bit", (2,), (5,)),
        ("Severance.S02.1080p.ATVP.WEB-DL.ITA.ENG", (2,), ()),
        ("Severance S01-S02 Complete 1080p", (1, 2), ()),
        ("Severance S01-02 1080p", (1, 2), ()),
        ("Scissione - Stagione 2 (2025) [COMPLETA] 1080p H264 ITA ENG", (2,), ()),
        ("Scissione - Stagioni 1-2 1080p ITA", (1, 2), ()),
        ("Severance Season 2 Complete 720p", (2,), ()),
        ("Severance.2022.1080p.WEB", (), ()),
        ("The.Matrix.1999.1920x1080.ITA", (), ()),
    ],
)
def test_parse_episode_ref(name, seasons, episodes):
    ref = parse_episode_ref(name)
    assert ref.seasons == seasons
    assert ref.episodes == episodes


def test_complete_series():
    ref = parse_episode_ref("Severance The Complete Series 1080p")
    assert ref.complete_series and ref.is_pack and ref.has_season(4)


def test_covers():
    wanted = {3, 4, 5}
    assert covers(parse_episode_ref("Show.S02.1080p"), 2, wanted) == wanted
    assert covers(parse_episode_ref("Show.S01.1080p"), 2, wanted) == set()
    assert covers(parse_episode_ref("Show.S02E04.1080p"), 2, wanted) == {4}
    assert covers(parse_episode_ref("Show.S02E09.1080p"), 2, wanted) == set()
    assert covers(EpisodeRef(), 2, wanted) == set()


def test_files_inside_a_pack():
    files = [
        TorrentFile("Severance.S02.1080p/Severance.S02E01.1080p.mkv", 2 * GB),
        TorrentFile("Severance.S02.1080p/Severance.S02E02.1080p.mkv", 2 * GB),
        TorrentFile("Severance.S02.1080p/Sample/Severance.S02E01.sample.mkv", 50_000),
        TorrentFile("Severance.S02.1080p/Severance.S02E01.ita.srt", 100),
    ]
    found = episode_files(files, parse_episode_ref("Severance.S02.1080p"))
    assert found == {(2, 1): 0, (2, 2): 1}


def test_files_named_only_by_number():
    pack = parse_episode_ref("Scissione - Stagione 2 ITA")
    assert episode_in_file("Scissione Stagione 2/05 - Titolo.mkv", pack) == (2, (5,))
    assert episode_in_file("Scissione/Episodio 7.mkv", pack) == (2, (7,))
    assert episode_in_file("Season 1/Ep03.mkv") == (1, (3,))
    assert episode_in_file("random.mkv") is None


def test_multi_season_pack_files():
    files = [
        TorrentFile("Show/Season 1/Show.S01E01.mkv", GB),
        TorrentFile("Show/Season 2/Show.S02E01.mkv", GB),
    ]
    assert episode_files(files, parse_episode_ref("Show S01-S02")) == {(1, 1): 0, (2, 1): 1}


def test_release_tags_after_episode():
    info = parse_release("Severance.S02E05.ITA.ENG.1080p.WEB-DL")
    assert info.audio_languages == ["it", "en"]
    assert info.resolution == 1080
    info = parse_release("Scissione - Stagione 2 (2025) [COMPLETA] 1080p H264 ITA")
    assert info.audio_languages == ["it"]


def test_names():
    assert episode_file_stem("Scissione", 2, [5]) == "Scissione S02E05"
    assert episode_file_stem("Scissione", 2, [6, 5]) == "Scissione S02E05-E06"
    assert missing_text(2, [9, 8]) == "E08 e E09"
    assert missing_text(2, [3]) == "E03"
