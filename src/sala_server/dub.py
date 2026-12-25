"""Adds the audio track of another copy to a film, without touching its picture.

Two copies of a film rarely start at the same instant, and some run at another speed (25 frames a second instead
of 24). Music and effects are the same in every language, so comparing the sound of the two files at many points
says how to line them up, or that the two were cut differently and cannot be.
"""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from imageio_ffmpeg import get_ffmpeg_exe
from pymediainfo import MediaInfo

from sala_server.audio import language_code

RATE = 8000  # Hz: enough to compare
HOP = 80  # one value every 10 ms
STEP = HOP / RATE
WINDOW = 60.0  # seconds compared at each point
REACH = 90.0  # how far apart the two copies may start
POINTS = np.linspace(0.04, 0.92, 14)  # of the film; the end credits often change with the language
SPEEDS = (1.0, 24 / 25, 25 / 24)
SURE = 9.0  # how much a match must stand out from the rest, in standard deviations
MIN_SURE = 6  # points that must match
TOLERANCE = 0.06  # seconds: nobody sees a voice this late
# How a Matroska file writes a language.
LONG_CODES = {
    **{"it": "ita", "en": "eng", "fr": "fre", "de": "ger", "es": "spa", "pt": "por", "ja": "jpn"},
    **{"ko": "kor", "ru": "rus", "zh": "chi", "nl": "dut", "pl": "pol", "sv": "swe"},
}


class DubError(Exception):
    """The track cannot be added; the text is for the person."""


class DifferentCut(DubError):
    """The two copies do not line up."""


@dataclass(frozen=True)
class Alignment:
    """A moment `t` of the film is at `start + speed * t` in the other copy."""

    start: float
    speed: float


@dataclass(frozen=True)
class FilmAudio:
    duration: float
    languages: list[str | None]


def read_audio(path: Path) -> FilmAudio:
    try:
        info = MediaInfo.parse(path)
        duration = float(info.general_tracks[0].duration) / 1000
    except Exception as error:
        raise DubError(f"Non riesco a leggere {path.name}") from error
    return FilmAudio(duration, [language_code(track.language) for track in info.audio_tracks])


async def _ffmpeg(*args: str) -> bytes:
    process = await asyncio.create_subprocess_exec(
        get_ffmpeg_exe(),
        *("-nostdin", "-v", "error", *args),
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    try:
        out, err = await process.communicate()
    finally:
        if process.returncode is None:  # the request was cancelled
            process.kill()
            await process.wait()
    if process.returncode:
        lines = err.decode(errors="replace").strip().splitlines()
        raise DubError("Non riesco ad aggiungere la traccia" + (f": {lines[-1]}" if lines else ""))
    return out


async def _changes(path: Path, track: int, start: float, seconds: float) -> np.ndarray:
    """How the sound changes over time, band by band: one row every 10 ms."""
    lead = max(-start, 0.0)
    raw = await _ffmpeg(
        *("-ss", f"{max(start, 0):.3f}", "-t", f"{seconds - lead:.3f}", "-i", str(path)),
        *("-map", f"0:a:{track}", "-ac", "1", "-ar", str(RATE)),
        *("-af", "aresample=async=1:first_pts=0", "-f", "s16le", "-"),  # a track that starts late stays late
    )
    sound = np.zeros(int(seconds * RATE) + 256, np.float32)
    heard = np.frombuffer(raw, "<i2")[: len(sound) - int(lead * RATE)]
    sound[int(lead * RATE) : int(lead * RATE) + len(heard)] = heard
    frames = np.lib.stride_tricks.sliding_window_view(sound, 256)[::HOP]
    power = np.abs(np.fft.rfft(frames * np.hanning(256).astype(np.float32), axis=1)) ** 2
    edges = np.unique(np.geomspace(2, 128, 15).astype(int))
    bands = np.log(np.add.reduceat(power, edges[:-1], axis=1) + 1e3)
    return np.maximum(np.diff(bands, axis=0), 0)


def _best_shift(piece: np.ndarray, wide: np.ndarray) -> tuple[int, float]:
    """Where `piece` fits best in `wide`, and how much that place stands out."""
    size = len(wide) + len(piece)
    a = (piece - piece.mean(0)) / (piece.std(0) + 1e-6)
    b = (wide - wide.mean(0)) / (wide.std(0) + 1e-6)
    match = np.fft.irfft(np.fft.rfft(b, size, axis=0) * np.conj(np.fft.rfft(a, size, axis=0)), size, axis=0).sum(1)
    match = match[: len(wide) - len(piece)]
    best = int(match.argmax())
    rest = np.delete(match, slice(max(best - 30, 0), best + 30))
    return best, float((match[best] - rest.mean()) / (rest.std() + 1e-6))


async def align(film: Path, film_track: int, other: Path, other_track: int, duration: float) -> Alignment:
    """How the other copy lines up with the film. Raises DifferentCut when no single shift and speed explain it."""
    window, reach = min(WINDOW, duration / 4), min(REACH, duration / 4)
    times = POINTS * duration
    pieces = [await _changes(film, film_track, t, window) for t in times]
    for speed in SPEEDS:
        sure: list[tuple[float, float]] = []
        for t, piece in zip(times, pieces, strict=True):
            begin = t * speed - reach
            wide = await _changes(other, other_track, begin, window * speed + 2 * reach)
            if speed != 1.0:  # onto the film's clock
                at = np.arange(int(len(wide) / speed)) * speed
                wide = np.stack([np.interp(at, np.arange(len(wide)), band) for band in wide.T], axis=1)
            shift, stands_out = await asyncio.to_thread(_best_shift, piece, wide)
            if stands_out >= SURE:
                # The middle of the window, where a small difference in speed weighs the least.
                sure.append((t + window / 2, begin + (shift * STEP + window / 2) * speed))
        if len(sure) < MIN_SURE:
            continue
        ours, theirs = np.array(sure).T
        slope, start = np.polyfit(ours, theirs, 1)
        spread = ours[0] < duration / 3 and ours[-1] > duration * 2 / 3
        if spread and np.abs(start + slope * ours - theirs).max() <= TOLERANCE:
            if abs(slope - 1) * duration < TOLERANCE:  # the same speed
                return Alignment(float(np.median(theirs - ours)), 1.0)
            return Alignment(float(start), float(slope))
        break  # it is this film at this speed, with something cut or added
    raise DifferentCut("Il montaggio è diverso da quello del tuo film")


async def add_track(film: Path, other: Path, language: str, title: str, output: Path) -> list[str | None]:
    """Writes `output`: the film as it is, plus the other copy's audio in `language`. Returns its audio languages."""
    ours, theirs = await asyncio.to_thread(read_audio, film), await asyncio.to_thread(read_audio, other)
    if not ours.languages:
        raise DubError("Nel film che hai non trovo nessun audio")
    if language in theirs.languages:
        track = theirs.languages.index(language)
    elif theirs.languages == [None]:  # the only track, and the copy's name says the language
        track = 0
    else:
        raise DifferentCut(f"Nel file non c'è l'audio in {title}")
    # The same language in both, when there is one, is the easiest to compare.
    pairs = ((i, theirs.languages.index(code)) for i, code in enumerate(ours.languages) if code in theirs.languages)
    mine, compared = next(((i, j) for i, j in pairs if ours.languages[i]), (0, track))
    found = await align(film, mine, other, compared, ours.duration)

    late = -found.start / found.speed  # when the other copy begins, on the film's clock
    source, sound = ["-i", str(other)], ["-c:a", "copy"]
    new = len(ours.languages)
    if late < 0:
        source = ["-ss", f"{found.start:.3f}", *source]
        # Without this the sound since the last key frame comes along, and the whole film starts later.
        sound += [f"-copypriorss:a:{new}", "0"]
    elif found.speed == 1.0:
        source = ["-itsoffset", f"{late:.3f}", *source]
    if found.speed != 1.0:
        # Played at the film's speed, which also gives the voices back their pitch.
        chain = f"aresample=48000,asetrate={48000 * found.speed:.0f},aresample=48000"
        if late > 0:
            chain += f",adelay={late * 1000:.0f}:all=1"
        sound += [f"-filter:a:{new}", chain, f"-c:a:{new}", "ac3", f"-b:a:{new}", "448k"]
        sound += [f"-ac:a:{new}", "6" if await _channels(other, track) >= 6 else "2"]
    subtitles = "srt" if film.suffix.lower() in (".mp4", ".m4v", ".mov") else "copy"
    await _ffmpeg(
        *("-y", "-fflags", "+genpts", "-i", str(film), *source),
        *("-map", "0:v", "-map", "0:a", "-map", "0:s?", "-map", "0:t?", "-map", f"1:a:{track}"),
        *("-map_metadata", "0", "-map_chapters", "0", "-c", "copy", *sound, "-c:s", subtitles),
        *(
            f"-metadata:s:a:{new}",
            f"language={LONG_CODES.get(language, language)}",
            f"-metadata:s:a:{new}",
            f"title={title.capitalize()}",
        ),
        *(
            f"-disposition:a:{new}",
            "0",
            "-max_interleave_delta",
            "0",
            "-t",
            f"{ours.duration + 1:.3f}",
            "-f",
            "matroska",
            str(output),
        ),
    )

    # The film is about to take the place of the one in the library: look at what was really written.
    written = await asyncio.to_thread(read_audio, output)
    if len(written.languages) != new + 1 or written.duration < ours.duration - 5:
        raise DubError("Il file con la nuova traccia non è venuto bene")
    check = await align(film, mine, output, new, ours.duration)
    if check.speed != 1.0 or abs(check.start) > 2 * TOLERANCE:
        raise DifferentCut("L'audio non resta allineato al tuo film")
    return written.languages


async def _channels(path: Path, track: int) -> int:
    info = await asyncio.to_thread(MediaInfo.parse, path)
    return int(info.audio_tracks[track].channel_s or 2)
