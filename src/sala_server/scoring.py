"""Scoring copies of a film against what the person chose at first start.

Every copy gets a score and its reasons in plain words, so the apps can say why one was chosen
("Audio in italiano", "Condivisa da 412 persone"). All weights live here to be tuned on real requests.
"""

from __future__ import annotations

import math
from dataclasses import dataclass, field

from sala_server.preferences import Preferences
from sala_server.release import ReleaseInfo, parse_release

GB = 1024**3

WEIGHT_LANGUAGE = (40, 32, 26, 22, 20)  # first, second, third... preferred audio language
WEIGHT_ORIGINAL = 24  # the film's own language, when accepted
# A preferred language and the original in one file: worth more than the step from 1080p to 4K, not so much
# that a DVD copy beats a good one.
WEIGHT_BOTH = 20
WEIGHT_RESOLUTION = {2160: 20, 1080: 16, 720: 8, 480: 2}
WEIGHT_SOURCE = {"web": 10, "webrip": 8, "bluray": 10, "remux": 4, "hdtv": 3, "dvd": 2}
WEIGHT_SUBTITLES = 5
WEIGHT_SEEDERS_MAX = 10
PENALTY_SMALL = 6
AUTO_THRESHOLD = 50

# Below these sizes a copy is squeezed so much that it looks bad on a big screen.
SMALL_GB = {2160: 6.0, 1080: 1.5, 720: 0.7}
# The same for one episode of a series (about 45 minutes).
SMALL_GB_EPISODE = {2160: 1.5, 1080: 0.4, 720: 0.2}

LANGUAGE_NAMES = {
    "it": "italiano",
    "en": "inglese",
    "fr": "francese",
    "de": "tedesco",
    "es": "spagnolo",
    "pt": "portoghese",
    "ja": "giapponese",
    "ko": "coreano",
    "ru": "russo",
    "zh": "cinese",
    "nl": "olandese",
    "pl": "polacco",
    "sv": "svedese",
}


def language_name(code: str) -> str:
    return LANGUAGE_NAMES.get(code, code)


@dataclass
class Copy:
    """A copy found on a source, before scoring."""

    title: str
    size_bytes: int
    seeders: int
    peers: int = 0
    link: str = ""
    infohash: str | None = None
    source_id: int | None = None
    source_name: str = ""


@dataclass
class ScoredCopy:
    copy: Copy
    info: ReleaseInfo
    score: float
    auto_ok: bool
    reasons: list[str] = field(default_factory=list)
    problems: list[str] = field(default_factory=list)
    audio_guess: str | None = None
    both_languages: bool = False  # the name promises a preferred language and the original one


def score_copy(
    copy: Copy,
    prefs: Preferences,
    original_language: str | None,
    year: int | None = None,
    episodes: int | None = None,
) -> ScoredCopy:
    """`episodes` is set for series: how many episodes the copy holds, so its size is judged per episode."""
    info = parse_release(copy.title)
    score = 0.0
    reasons: list[str] = []
    problems: list[str] = []
    blocked = False

    # Audio: what the name says, or the film's own language when the name says nothing.
    audio = list(info.audio_languages)
    guessed = False
    if not audio and original_language:
        audio, guessed = [original_language], True
    audio_guess = audio[0] if audio else None
    matched = False
    for rank, code in enumerate(prefs.audio_languages):
        if code in audio:
            score += WEIGHT_LANGUAGE[min(rank, len(WEIGHT_LANGUAGE) - 1)]
            reasons.append(f"Audio in {language_name(code)}" + (" (lingua originale)" if guessed else ""))
            audio_guess, matched = code, True
            break
    if not matched and prefs.accept_original_language and original_language and original_language in audio:
        allowed = not prefs.original_languages or original_language in prefs.original_languages
        if allowed:
            score += WEIGHT_ORIGINAL
            reasons.append(f"Audio nella lingua originale ({language_name(original_language)})")
            audio_guess, matched = original_language, True
    if not matched:
        blocked = True
        if audio:
            problems.append("Audio solo in " + ", ".join(language_name(c) for c in audio))
        else:
            problems.append("Non si sa in che lingua è l'audio")

    pair = prefs.language_pair(original_language)
    both = matched and pair is not None and set(pair) <= set(audio)
    if both:
        score += WEIGHT_BOTH
        reasons[-1] = f"Audio in {language_name(pair[0])} e {language_name(pair[1])}"

    # Resolution and source.
    if info.is_cam:
        blocked = True
        score -= 100
        problems.append("Registrata al cinema o da una copia promozionale")
    resolution = info.resolution
    if resolution and resolution > prefs.max_resolution:
        blocked = True
        problems.append(f"Risoluzione {resolution}p, oltre quella che hai scelto")
    elif resolution:
        score += WEIGHT_RESOLUTION.get(resolution, 0)
        reasons.append("4K" if resolution == 2160 else f"{resolution}p")
    if info.source in WEIGHT_SOURCE:
        score += WEIGHT_SOURCE[info.source]
    if info.hdr or info.dolby_vision:
        reasons.append("Dolby Vision" if info.dolby_vision and not info.hdr else "HDR")

    # Size: a limit so 4K stays watchable over the network, and a floor for squeezed copies.
    gb = copy.size_bytes / GB if copy.size_bytes else 0.0
    if episodes:
        gb /= max(episodes, 1)
        limit, small, unit = prefs.episode_max_gb(resolution), SMALL_GB_EPISODE, " a episodio"
    else:
        limit, small, unit = prefs.max_gb(resolution), SMALL_GB, ""
    if gb > limit:
        blocked = True
        shown = f"{gb:.1f}" if episodes else f"{gb:.0f}"
        problems.append(f"Pesa {shown} GB{unit}, oltre il limite di {limit:.0f} GB")
    elif gb and resolution in small and gb < small[resolution]:
        score -= PENALTY_SMALL
        problems.append(f"Molto compressa ({gb:.1f} GB{unit})")

    # People sharing it.
    if copy.seeders < max(prefs.min_seeders, 1):
        blocked = True
        problems.append("Quasi nessuno la condivide" if copy.seeders else "Nessuno la condivide adesso")
    else:
        score += min(WEIGHT_SEEDERS_MAX, 2.5 * math.log10(copy.seeders + 1) * 2)
        people = "persona" if copy.seeders == 1 else "persone"
        reasons.append(f"Condivisa da {copy.seeders} {people}")

    # Subtitles.
    for code in prefs.subtitle_languages:
        if code in info.subtitle_languages:
            score += WEIGHT_SUBTITLES
            reasons.append(f"Sottotitoli in {language_name(code)}")
            break

    # Words to avoid and a different film with the same title.
    lowered = copy.title.lower()
    for word in prefs.avoid_words:
        if word and word.lower() in lowered:
            blocked = True
            problems.append(f"Contiene «{word}», che hai chiesto di evitare")
    if year and info.year and abs(info.year - year) > 1:
        blocked = True
        problems.append(f"Sembra un altro film (anno {info.year})")

    auto_ok = not blocked and score >= AUTO_THRESHOLD
    return ScoredCopy(copy, info, round(score, 1), auto_ok, reasons, problems, audio_guess, both)


def rank_copies(
    copies: list[Copy],
    prefs: Preferences,
    original_language: str | None,
    year: int | None = None,
    language: str | None = None,
    for_audio: bool = False,
) -> list[ScoredCopy]:
    """Best first; copies that can be chosen automatically before the others. Doubles (same infohash) once.
    With `language`, only the copies that have that audio; `for_audio` when nothing else of them is needed."""
    prefs = prefs.for_language(language)
    seen: set[str] = set()
    scored: list[ScoredCopy] = []
    for copy in sorted(copies, key=lambda c: c.seeders, reverse=True):
        key = (copy.infohash or "").lower() or copy.link or copy.title
        if key in seen:
            continue
        seen.add(key)
        result = score_copy(copy, prefs, original_language, year)
        if language and language not in (result.info.audio_languages or [original_language]):
            continue
        scored.append(result)

    def order(s: ScoredCopy) -> tuple:
        score = s.score
        if for_audio:  # its picture is thrown away: the lighter, the better
            score -= WEIGHT_RESOLUTION.get(s.info.resolution, 0) + 2 * s.copy.size_bytes / GB
        return s.auto_ok, score, s.copy.seeders

    scored.sort(key=order, reverse=True)
    return scored
