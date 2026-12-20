"""Reading seasons and episodes out of release and file names, for TV series.

A copy of a series is either one or more episodes ("Show.S02E05", "Show 2x05", "S01E01E02"), a whole
season ("Show.S02", "Show - Stagione 2", "Season 2"), several seasons ("S01-S03", "Stagioni 1-3") or
the whole series ("Complete Series", "Serie completa"). Inside a season pack each file is read the
same way, with the pack's season as a fallback for files named only "E05" or "Episodio 5".
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import PurePosixPath

from sala_server.naming import SAMPLE, VIDEO_EXTENSIONS, TorrentFile, extension

_SEP = r"[ ._\-\[\]()]"
# S02E05, S02E05E06, S02E05-E07, S02E05-07, S2 E5
_SXE = re.compile(
    rf"(?:^|{_SEP})s(\d{{1,2}})[ ._]?e(\d{{1,3}})((?:[ ._]?-?[ ._]?e?\d{{1,3}}(?!\d|p))*)(?={_SEP}|$)", re.IGNORECASE
)
# 2x05, 02x05 (not 1920x1080: at most two digits before the x, at most three after)
_NXM = re.compile(rf"(?:^|{_SEP})(\d{{1,2}})x(\d{{2,3}})(?={_SEP}|$)", re.IGNORECASE)
# S02, S01-S03, S01-03
_SEASON = re.compile(rf"(?:^|{_SEP})s(\d{{1,2}})(?:[ ._]?-[ ._]?s?(\d{{1,2}}))?(?={_SEP}|$)", re.IGNORECASE)
# Stagione 2, Stagioni 1-3, Season 2, Seasons 1 - 3, Saison 2, Temporada 2, Staffel 2
_SEASON_WORD = re.compile(
    rf"(?:^|{_SEP})(?:stagion[ei]|seasons?|saison|temporada|staffel)[ ._]*(\d{{1,2}})"
    rf"(?:[ ._]*(?:-|a|to|e|&)[ ._]*(\d{{1,2}}))?(?={_SEP}|$)",
    re.IGNORECASE,
)
_COMPLETE = re.compile(
    rf"(?:^|{_SEP})(?:complete[ ._]series|serie[ ._]complet[ae]|integrale|the[ ._]complete[ ._]series)(?={_SEP}|$)",
    re.IGNORECASE,
)
# Inside a season pack: E05, Ep05, Ep. 5, Episodio 5, Episode 5, Puntata 5
_EPISODE_ONLY = re.compile(
    rf"(?:^|{_SEP})(?:e|ep|episodio|episode|puntata)[ ._]*(\d{{1,3}})(?={_SEP}|$)", re.IGNORECASE
)
# "05 - Title.mkv" or "05.mkv" inside a season folder
_LEADING_NUMBER = re.compile(r"^(\d{1,3})(?:[ ._\-]|$)")


@dataclass(frozen=True)
class EpisodeRef:
    """What a name says it contains. `episodes` empty means whole seasons."""

    seasons: tuple[int, ...] = ()
    episodes: tuple[int, ...] = ()
    complete_series: bool = False

    @property
    def is_episode(self) -> bool:
        return bool(self.episodes)

    @property
    def is_pack(self) -> bool:
        return not self.episodes and (bool(self.seasons) or self.complete_series)

    def has_season(self, season: int) -> bool:
        return self.complete_series or season in self.seasons


def _episode_list(first: int, rest: str) -> tuple[int, ...]:
    numbers = [int(n) for n in re.findall(r"\d{1,3}", rest)]
    if not numbers:
        return (first,)
    if "-" in rest and len(numbers) == 1 and numbers[0] > first:
        return tuple(range(first, numbers[0] + 1))
    return tuple(dict.fromkeys([first, *numbers]))


def _season_range(a: str, b: str | None) -> tuple[int, ...]:
    start, end = int(a), int(b) if b else int(a)
    if end < start or end - start > 40:
        return (start,)
    return tuple(range(start, end + 1))


def parse_episode_ref(name: str) -> EpisodeRef:
    """Seasons and episodes in a release or file name; empty EpisodeRef when the name says nothing."""
    match = _SXE.search(name)
    if match:
        return EpisodeRef(seasons=(int(match.group(1)),), episodes=_episode_list(int(match.group(2)), match.group(3)))
    match = _NXM.search(name)
    if match:
        return EpisodeRef(seasons=(int(match.group(1)),), episodes=(int(match.group(2)),))
    seasons: list[int] = []
    for pattern in (_SEASON, _SEASON_WORD):
        for found in pattern.finditer(name):
            seasons.extend(_season_range(found.group(1), found.group(2)))
    complete = bool(_COMPLETE.search(name))
    return EpisodeRef(seasons=tuple(sorted(set(seasons))), complete_series=complete and not seasons)


def episode_in_file(path: str, pack: EpisodeRef | None = None) -> tuple[int, tuple[int, ...]] | None:
    """(season, episodes) of a video file inside a download, or None when it cannot be told."""
    p = PurePosixPath(path)
    ref = parse_episode_ref(p.stem)
    if ref.is_episode:
        return ref.seasons[0], ref.episodes
    # The season from the folders ("Season 2/05 - Title.mkv"), else from the pack itself.
    season = None
    for part in reversed(p.parts[:-1]):
        folder = parse_episode_ref(part)
        if folder.is_episode:
            return folder.seasons[0], folder.episodes
        if len(folder.seasons) == 1:
            season = folder.seasons[0]
            break
    if season is None and ref.seasons and len(ref.seasons) == 1:
        season = ref.seasons[0]
    if season is None and pack is not None and len(pack.seasons) == 1:
        season = pack.seasons[0]
    if season is None:
        return None
    only = _EPISODE_ONLY.search(p.stem)
    if only:
        return season, (int(only.group(1)),)
    leading = _LEADING_NUMBER.match(p.stem)
    if leading:
        return season, (int(leading.group(1)),)
    return None


def episode_files(files: list[TorrentFile], pack: EpisodeRef | None = None) -> dict[tuple[int, int], int]:
    """(season, episode) -> index of the file in the torrent. Samples and extras are left out;
    when two files claim the same episode the bigger one wins."""
    found: dict[tuple[int, int], int] = {}
    for index, f in enumerate(files):
        p = PurePosixPath(f.path)
        if extension(f.path) not in VIDEO_EXTENSIONS:
            continue
        if SAMPLE.search(p.stem) or any(SAMPLE.search(part) for part in p.parts[:-1]):
            continue
        where = episode_in_file(f.path, pack)
        if where is None:
            continue
        season, episodes = where
        for episode in episodes:
            key = (season, episode)
            if key not in found or files[found[key]].size < f.size:
                found[key] = index
    return found


def covers(ref: EpisodeRef, season: int, wanted: set[int]) -> set[int]:
    """Which of the wanted episodes of a season a copy can bring."""
    if not ref.has_season(season):
        return set()
    if ref.is_pack:
        return set(wanted)
    return wanted & set(ref.episodes)


def episode_label(season: int, episodes: list[int] | tuple[int, ...]) -> str:
    """S02E05, or S02E05-E07 for several in a row."""
    if not episodes:
        return f"S{season:02d}"
    episodes = sorted(episodes)
    if len(episodes) == 1:
        return f"S{season:02d}E{episodes[0]:02d}"
    return f"S{season:02d}E{episodes[0]:02d}-E{episodes[-1]:02d}"


def missing_text(season: int, episodes: list[int]) -> str:
    """ "E08, E09 e E10" for a message."""
    labels = [f"E{e:02d}" for e in sorted(episodes)]
    if len(labels) > 6:
        return f"{len(labels)} episodi"
    if len(labels) == 1:
        return labels[0]
    return ", ".join(labels[:-1]) + " e " + labels[-1]
