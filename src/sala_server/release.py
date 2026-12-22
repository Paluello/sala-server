"""Reads what a copy is from its name: resolution, source, codec, HDR, audio and subtitle languages.

Release names look like "Title.Year.Lang.Resolution.Source.Codec-GROUP". Only the part after the
title is read for tags, so a film called "The French Connection" is not taken for French audio.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field

TOKEN = re.compile(r"[A-Za-z0-9]+")
YEAR = re.compile(r"^(19|20)\d{2}$")
# Where a series release name stops being the title: "S02E05", "S02", "2x05", "Stagione".
SERIES_TAG = re.compile(r"^(s\d{1,2}(e\d{1,3})*|\d{1,2}x\d{2,3}|stagion[ei]|seasons?|complete|completa)$")

RESOLUTION_TOKENS = {
    "2160p": 2160,
    "4k": 2160,
    "uhd": 2160,
    "1080p": 1080,
    "1080i": 1080,
    "720p": 720,
    "576p": 480,
    "480p": 480,
}

# Recordings made in a cinema or from screeners: never chosen.
BAD_SOURCES = {
    "cam",
    "hdcam",
    "camrip",
    "ts",
    "hdts",
    "telesync",
    "tc",
    "hdtc",
    "telecine",
    "scr",
    "screener",
    "dvdscr",
}
SOURCE_TOKENS = {
    "remux": "remux",
    "bluray": "bluray",
    "blu": "bluray",
    "bdrip": "bluray",
    "brrip": "bluray",
    "bd": "bluray",
    "web": "web",
    "webdl": "web",
    "webrip": "webrip",
    "amzn": "web",
    "nf": "web",
    "dsnp": "web",
    "atvp": "web",
    "hmax": "web",
    "hdtv": "hdtv",
    "dvdrip": "dvd",
    "dvd": "dvd",
    **{token: "cam" for token in BAD_SOURCES},
}
# When a name has several source words, the more specific one wins ("BluRay REMUX" is a remux).
SOURCE_RANK = {"cam": 3, "remux": 2, "webrip": 1}
CODEC_TOKENS = {
    "x265": "hevc",
    "h265": "hevc",
    "hevc": "hevc",
    "x264": "avc",
    "h264": "avc",
    "avc": "avc",
    "av1": "av1",
}
HDR_TOKENS = {"hdr", "hdr10", "hdr10plus", "dv", "dovi", "dolbyvision"}

LANGUAGE_TOKENS = {
    "ita": "it",
    "italian": "it",
    "italiano": "it",
    "eng": "en",
    "english": "en",
    "fre": "fr",
    "fra": "fr",
    "french": "fr",
    "truefrench": "fr",
    "vff": "fr",
    "ger": "de",
    "german": "de",
    "deu": "de",
    "deutsch": "de",
    "spa": "es",
    "spanish": "es",
    "esp": "es",
    "castellano": "es",
    "latino": "es",
    "por": "pt",
    "portuguese": "pt",
    "jpn": "ja",
    "japanese": "ja",
    "kor": "ko",
    "korean": "ko",
    "rus": "ru",
    "russian": "ru",
    "chi": "zh",
    "chinese": "zh",
    "mandarin": "zh",
    "dut": "nl",
    "dutch": "nl",
    "pol": "pl",
    "polish": "pl",
    "swe": "sv",
    "swedish": "sv",
}
SUB_TOKENS = {"sub", "subs", "subbed", "subtitle", "subtitles", "subtitled", "vost", "vostfr"}
# "SubIta", "SubsEng" written as one word.
SUB_JOINED = re.compile(r"^subs?([a-z]{3,})$")
MULTI_TOKENS = {"multi", "dual", "multisub"}


@dataclass
class ReleaseInfo:
    name: str
    year: int | None = None
    resolution: int | None = None
    source: str | None = None
    codec: str | None = None
    hdr: bool = False
    dolby_vision: bool = False
    audio_languages: list[str] = field(default_factory=list)
    subtitle_languages: list[str] = field(default_factory=list)
    multi_audio: bool = False

    @property
    def is_cam(self) -> bool:
        return self.source == "cam"

    @property
    def tagged_language(self) -> bool:
        """True when the name says which audio it has; untagged copies usually carry the original audio."""
        return bool(self.audio_languages)


def _tags_start(tokens: list[str]) -> int:
    """Index where the tags begin: after the last year that is not the first word, else at the first known tag."""
    for i in range(len(tokens) - 1, 0, -1):
        if YEAR.match(tokens[i]):
            return i + 1
    for i, token in enumerate(tokens):
        if i and (
            token in RESOLUTION_TOKENS or token in SOURCE_TOKENS or token in CODEC_TOKENS or SERIES_TAG.match(token)
        ):
            return i
    return len(tokens)


def parse_release(name: str) -> ReleaseInfo:
    raw = TOKEN.findall(name)
    tokens = [t.lower() for t in raw]
    info = ReleaseInfo(name=name)
    start = _tags_start(tokens)
    if start and start <= len(tokens) and YEAR.match(tokens[start - 1]):
        info.year = int(tokens[start - 1])

    tags = tokens[start:]
    after_sub = False
    for i, token in enumerate(tags):
        nxt = tags[i + 1] if i + 1 < len(tags) else ""
        if token in RESOLUTION_TOKENS:
            info.resolution = max(info.resolution or 0, RESOLUTION_TOKENS[token])
        if token == "web" and nxt == "dl":
            token = "webdl"
        if token in SOURCE_TOKENS:
            found = SOURCE_TOKENS[token]
            # A remux or a cinema recording says more than "bluray" or "web" seen elsewhere in the name.
            if SOURCE_RANK.get(found, 0) > SOURCE_RANK.get(info.source, -1) or info.source is None:
                info.source = found
        if token in CODEC_TOKENS:
            info.codec = CODEC_TOKENS[token]
        if token in HDR_TOKENS:
            if token in ("dv", "dovi", "dolbyvision"):
                info.dolby_vision = True
            else:
                info.hdr = True
        if token in MULTI_TOKENS:
            info.multi_audio = True

        joined = SUB_JOINED.match(token)
        if joined and joined.group(1) in LANGUAGE_TOKENS:
            _add(info.subtitle_languages, LANGUAGE_TOKENS[joined.group(1)])
            after_sub = False
            continue
        if token in SUB_TOKENS:
            after_sub = True
            continue
        if token in LANGUAGE_TOKENS:
            target = info.subtitle_languages if after_sub else info.audio_languages
            _add(target, LANGUAGE_TOKENS[token])
            continue
        after_sub = False
    if info.resolution is None and info.source == "dvd":
        info.resolution = 480
    return info


def _add(items: list[str], code: str) -> None:
    if code not in items:
        items.append(code)
