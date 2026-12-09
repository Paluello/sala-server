import pytest

from sala_server.release import parse_release


@pytest.mark.parametrize(
    ("name", "resolution", "source", "audio", "subs"),
    [
        ("The.Matrix.1999.2160p.UHD.BluRay.REMUX.HDR.HEVC.Atmos-GRP", 2160, "remux", [], []),
        ("Matrix.1999.iTALiAN.ENGLiSH.1080p.BluRay.x264-GRP", 1080, "bluray", ["it", "en"], []),
        ("Matrix (1999) 1080p H265 WEB-DL ITA ENG AC3 Sub Ita Eng", 1080, "web", ["it", "en"], ["it", "en"]),
        ("Matrix.1999.720p.WEBRip.x264.SubITA-GRP", 720, "webrip", [], ["it"]),
        ("Matrix.1999.HDCAM.x264-GRP", None, "cam", [], []),
        ("Matrix 1999 DVDRip XviD ITA", 480, "dvd", ["it"], []),
        ("The French Connection 1971 1080p BluRay x264", 1080, "bluray", [], []),
    ],
)
def test_parse(name, resolution, source, audio, subs):
    info = parse_release(name)
    assert info.resolution == resolution
    assert info.source == source
    assert info.audio_languages == audio
    assert info.subtitle_languages == subs


def test_year_hdr_and_dolby_vision():
    info = parse_release("Dune.Part.Two.2024.2160p.WEB-DL.DV.HDR10.MULTi.x265-GRP")
    assert info.year == 2024
    assert info.hdr and info.dolby_vision
    assert info.multi_audio
    assert info.codec == "hevc"


def test_title_with_number_is_not_the_year():
    info = parse_release("2001.A.Space.Odyssey.1968.1080p.BluRay")
    assert info.year == 1968
    assert info.resolution == 1080
