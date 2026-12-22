"""Where a finished film goes in the library, and which file of a download is the film.

Jellyfin wants `Films/Title (Year) [tmdbid-123]/Title (Year) [tmdbid-123].mkv`. The file is
hardlinked from the downloads folder, so it takes no extra space and sharing can go on.
"""

from __future__ import annotations

import errno
import os
import re
import shutil
import unicodedata
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

VIDEO_EXTENSIONS = {"mkv", "mp4", "m4v", "avi", "mov", "ts", "m2ts", "webm", "wmv", "mpg", "mpeg"}
SUBTITLE_EXTENSIONS = {"srt", "ass", "ssa", "sub", "idx", "sup", "vtt"}
# A torrent made only of these is a bad copy: skip it and try the next one.
DANGEROUS_EXTENSIONS = {"exe", "msi", "bat", "cmd", "scr", "com", "vbs", "js", "jar", "lnk", "ps1", "apk", "dmg"}
ARCHIVE_EXTENSIONS = {"zip", "rar", "7z", "tar", "gz", "iso"}
SAMPLE = re.compile(r"(^|[\W_])(sample|trailer|extras?|featurettes?)([\W_]|$)", re.IGNORECASE)
FORBIDDEN = re.compile(r'[<>:"/\\|?*\x00-\x1f]')
MIN_FILM_BYTES = 200 * 1024**2


class BadCopy(Exception):
    """The download has no usable film in it."""


@dataclass(frozen=True)
class TorrentFile:
    path: str  # relative, with "/" separators
    size: int


def extension(path: str) -> str:
    name = PurePosixPath(path).name
    return name.rsplit(".", 1)[-1].lower() if "." in name else ""


def clean(text: str) -> str:
    """A title safe as a folder name on every system Jellyfin runs on."""
    text = unicodedata.normalize("NFC", text)
    text = FORBIDDEN.sub(" ", text).replace("  ", " ")
    return re.sub(r"\s+", " ", text).strip().rstrip(".").strip() or "Film"


def movie_folder_name(title: str, year: int | None, tmdb_id: int | None) -> str:
    name = clean(title)
    if year:
        name += f" ({year})"
    if tmdb_id:
        name += f" [tmdbid-{tmdb_id}]"
    return name


def series_folder_name(title: str, year: int | None, tmdb_id: int | None) -> str:
    """Jellyfin wants `Series/Title (Year) [tmdbid-123]/Season 02/Title S02E05.mkv`."""
    return movie_folder_name(title, year, tmdb_id)


def season_folder_name(season: int) -> str:
    return "Specials" if season == 0 else f"Season {season:02d}"


def episode_file_stem(title: str, season: int, episodes: list[int] | tuple[int, ...]) -> str:
    """ "Title S02E05", or "Title S02E05-E06" for a file holding two episodes."""
    episodes = sorted(episodes)
    label = f"S{season:02d}E{episodes[0]:02d}"
    if len(episodes) > 1:
        label += f"-E{episodes[-1]:02d}"
    return f"{clean(title)} {label}"


def pick_film_file(files: list[TorrentFile]) -> TorrentFile:
    """The film: the biggest video that is not a sample or an extra. Raises BadCopy otherwise."""
    videos = [
        f for f in files if extension(f.path) in VIDEO_EXTENSIONS and not SAMPLE.search(PurePosixPath(f.path).stem)
    ]
    videos = [f for f in videos if not any(SAMPLE.search(part) for part in PurePosixPath(f.path).parts[:-1])]
    if not videos:
        kinds = {extension(f.path) for f in files}
        if kinds & DANGEROUS_EXTENSIONS:
            raise BadCopy("Contiene programmi invece di un film")
        if kinds & ARCHIVE_EXTENSIONS:
            raise BadCopy("Contiene archivi compressi invece di un film")
        raise BadCopy("Non contiene nessun video")
    best = max(videos, key=lambda f: f.size)
    if best.size < MIN_FILM_BYTES:
        raise BadCopy("Il video è troppo piccolo per essere il film")
    return best


def suspicious(files: list[TorrentFile]) -> bool:
    """Programs next to the film are a warning sign, even when a video is there."""
    return any(extension(f.path) in DANGEROUS_EXTENSIONS for f in files)


def subtitle_files(files: list[TorrentFile], film: TorrentFile) -> list[TorrentFile]:
    """Text subtitles that sit next to the film (same folder or a Subs folder)."""
    base = PurePosixPath(film.path).parent
    out = []
    for f in files:
        p = PurePosixPath(f.path)
        if extension(f.path) in SUBTITLE_EXTENSIONS and (p.parent == base or p.parent.parent == base):
            out.append(f)
    return out


def library_target(movies_dir: Path, title: str, year: int | None, tmdb_id: int | None, film: TorrentFile) -> Path:
    folder = movie_folder_name(title, year, tmdb_id)
    return movies_dir / folder / f"{folder}.{extension(film.path)}"


def link_or_copy(source: Path, target: Path) -> str:
    """Hardlinks source to target; copies only when they sit on different volumes. Returns "link" or "copy"."""
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        if target.samefile(source):
            return "link"
        raise FileExistsError(target)
    try:
        os.link(source, target)
        return "link"
    except OSError as error:
        if error.errno not in (errno.EXDEV, errno.EPERM, errno.ENOTSUP):
            raise
    tmp = target.with_name(f".{target.name}.part")
    shutil.copyfile(source, tmp)
    tmp.replace(target)
    return "copy"
