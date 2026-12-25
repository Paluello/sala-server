import shutil
import subprocess

import pytest

from sala_server.audio import file_audio_languages, language_code


def test_language_code():
    assert [language_code(t) for t in ("it", "it-IT", "ita", "eng", "und", "", None)] == [
        "it",
        "it",
        "it",
        "en",
        None,
        None,
        None,
    ]


def test_unreadable_file(tmp_path):
    assert file_audio_languages(tmp_path / "missing.mkv") == []
    (tmp_path / "film.mkv").write_bytes(b"x" * 16)
    assert file_audio_languages(tmp_path / "film.mkv") == []


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="ffmpeg makes the sample")
def test_reads_every_track(tmp_path):
    film = tmp_path / "film.mkv"
    silence = ["-f", "lavfi", "-t", "1", "-i", "anullsrc"]
    subprocess.run(
        ["ffmpeg", "-v", "error", *silence * 3, "-map", "0", "-map", "1", "-map", "2", "-c:a", "ac3"]
        + ["-metadata:s:a:0", "language=ita", "-metadata:s:a:1", "language=eng", str(film)],
        check=True,
    )
    assert file_audio_languages(film) == ["it", "en", None]
