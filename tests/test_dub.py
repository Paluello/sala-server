"""Real files, made here: the same music under two different voices."""

import subprocess

import numpy as np
import pytest
from imageio_ffmpeg import get_ffmpeg_exe

from sala_server.dub import DifferentCut, add_track, align

RATE = 16000
SECONDS = 400


def sounds(count: int, seed: int, low: float, high: float, longest: float) -> np.ndarray:
    rng = np.random.default_rng(seed)
    out = np.zeros((SECONDS + 3) * RATE, np.float32)
    for _ in range(count):
        at = rng.integers(0, SECONDS * RATE)
        t = np.arange(int(rng.uniform(0.05, longest) * RATE)) / RATE
        out[at : at + len(t)] += np.sin(2 * np.pi * rng.uniform(low, high) * t) * np.exp(-t * 5) * rng.uniform(0.2, 1)
    return out[: SECONDS * RATE]


def silence(seconds: float) -> np.ndarray:
    return np.zeros(int(seconds * RATE), np.float32)


def write(path, language: str, sound: np.ndarray) -> None:
    raw = path.with_suffix(".raw")
    np.clip(sound * 5000, -32768, 32767).astype("<i2").tofile(raw)
    subprocess.run(
        [get_ffmpeg_exe(), "-y", "-v", "error", "-f", "s16le", "-ar", str(RATE), "-ac", "1", "-i", str(raw)]
        + ["-f", "lavfi", "-i", "color=s=64x36:r=24", "-map", "1:v", "-map", "0:a", "-shortest"]
        + ["-c:v", "mpeg4", "-c:a", "ac3", "-ar", "48000", "-metadata:s:a:0", f"language={language}", str(path)],
        check=True,
    )


@pytest.fixture(scope="module")
def film(tmp_path_factory):
    folder = tmp_path_factory.mktemp("dub")
    music = sounds(1600, 1, 80, 1200, 1.2)
    write(folder / "film.mkv", "eng", music + 2 * sounds(2400, 2, 100, 900, 0.25))
    return folder, music + 2 * sounds(2400, 3, 100, 900, 0.25)


def slower(sound: np.ndarray) -> np.ndarray:
    """24 frames a second played at 25."""
    return np.interp(np.arange(0, len(sound) * 24 / 25) * 25 / 24, np.arange(len(sound)), sound).astype(np.float32)


@pytest.mark.parametrize(
    "change",
    [
        pytest.param(lambda s: np.r_[silence(7.3), s], id="starts later"),
        pytest.param(lambda s: s[int(4.2 * RATE) :], id="starts earlier"),
        pytest.param(lambda s: np.r_[silence(2), slower(s)], id="25 frames"),
    ],
)
async def test_the_track_lines_up(film, tmp_path, change):
    folder, italian = film
    write(tmp_path / "ita.mkv", "ita", change(italian))
    out = tmp_path / "out.mkv"
    assert await add_track(folder / "film.mkv", tmp_path / "ita.mkv", "it", "italiano", out) == ["en", "it"]
    # Against the film as it was, not only against itself.
    found = await align(folder / "film.mkv", 0, out, 1, SECONDS)
    assert found.speed == 1.0 and abs(found.start) < 0.05


async def test_a_different_cut_is_refused(film, tmp_path):
    folder, italian = film
    write(tmp_path / "cut.mkv", "ita", np.r_[italian[: 180 * RATE], italian[195 * RATE :]])
    with pytest.raises(DifferentCut, match="montaggio"):
        await add_track(folder / "film.mkv", tmp_path / "cut.mkv", "it", "italiano", tmp_path / "out.mkv")
    assert not (tmp_path / "out.mkv").exists()


async def test_another_film_is_refused(film, tmp_path):
    folder, _ = film
    write(tmp_path / "other.mkv", "ita", sounds(3000, 9, 80, 1200, 1.0))
    with pytest.raises(DifferentCut):
        await add_track(folder / "film.mkv", tmp_path / "other.mkv", "it", "italiano", tmp_path / "out.mkv")


async def test_a_file_without_the_language(film, tmp_path):
    folder, _ = film
    with pytest.raises(DifferentCut, match="non c'è l'audio in italiano"):
        await add_track(folder / "film.mkv", folder / "film.mkv", "it", "italiano", tmp_path / "out.mkv")
