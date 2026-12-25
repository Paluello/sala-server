"""Which audio languages a video file really has. A copy's name only promises them."""

from __future__ import annotations

import logging
from pathlib import Path

from pymediainfo import MediaInfo

from sala_server.release import LANGUAGE_TOKENS

log = logging.getLogger(__name__)


def language_code(tag: str | None) -> str | None:
    """ "it", "it-IT" and "ita" are all "it"; None when the track does not say."""
    code = (tag or "").strip().lower().replace("_", "-").split("-")[0]
    if code in ("", "und", "mul", "zxx"):
        return None
    return LANGUAGE_TOKENS.get(code, code)


def file_audio_languages(path: Path) -> list[str | None]:
    """One entry per audio track, None for a track with no language. Empty when the file cannot be read."""
    try:
        tracks = MediaInfo.parse(path).audio_tracks
    except Exception:  # a film that cannot be examined is still filed
        log.warning("Audio tracks of %s not read", path, exc_info=True)
        return []
    return [language_code(track.language) for track in tracks]
