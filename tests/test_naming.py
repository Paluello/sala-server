from pathlib import Path

import pytest

from sala_server.naming import (
    BadCopy,
    TorrentFile,
    library_target,
    link_or_copy,
    movie_folder_name,
    pick_film_file,
    subtitle_files,
    suspicious,
)

MB = 1024**2


def test_folder_name():
    assert movie_folder_name("Matrix", 1999, 603) == "Matrix (1999) [tmdbid-603]"
    assert movie_folder_name('Mission: Impossible / "Dead"', 2023, 1) == "Mission Impossible Dead (2023) [tmdbid-1]"
    assert movie_folder_name("...", None, None) == "Film"


def test_picks_the_film_not_the_sample():
    files = [
        TorrentFile("Matrix/Sample/matrix-sample.mkv", 50 * MB),
        TorrentFile("Matrix/matrix.sample.mkv", 900 * MB),
        TorrentFile("Matrix/Matrix.1999.1080p.mkv", 8000 * MB),
        TorrentFile("Matrix/Matrix.1999.1080p.it.srt", 1),
        TorrentFile("Matrix/Subs/en.srt", 1),
    ]
    film = pick_film_file(files)
    assert film.path == "Matrix/Matrix.1999.1080p.mkv"
    assert [f.path for f in subtitle_files(files, film)] == ["Matrix/Matrix.1999.1080p.it.srt", "Matrix/Subs/en.srt"]
    assert not suspicious(files)


@pytest.mark.parametrize(
    ("files", "message"),
    [
        ([TorrentFile("Matrix.exe", 900 * MB)], "programmi"),
        ([TorrentFile("Matrix.rar", 900 * MB)], "archivi"),
        ([TorrentFile("Matrix.mkv", 20 * MB)], "troppo piccolo"),
        ([TorrentFile("leggimi.txt", 1)], "nessun video"),
    ],
)
def test_bad_copies(files, message):
    with pytest.raises(BadCopy, match=message):
        pick_film_file(files)


def test_suspicious_programs_next_to_a_film():
    assert suspicious([TorrentFile("Matrix.mkv", 900 * MB), TorrentFile("Codec.exe", 1)])


def test_hardlink_into_the_library(tmp_path: Path):
    source = tmp_path / "downloads" / "Matrix.1999.1080p.mkv"
    source.parent.mkdir()
    source.write_bytes(b"film")
    target = library_target(tmp_path / "movies", "Matrix", 1999, 603, TorrentFile("Matrix.1999.1080p.mkv", 4))
    assert target == tmp_path / "movies" / "Matrix (1999) [tmdbid-603]" / "Matrix (1999) [tmdbid-603].mkv"
    assert link_or_copy(source, target) == "link"
    assert target.samefile(source)
    assert link_or_copy(source, target) == "link"  # second time is a no-op


def test_existing_different_file_is_not_overwritten(tmp_path: Path):
    source, target = tmp_path / "a.mkv", tmp_path / "lib" / "b.mkv"
    source.write_bytes(b"a")
    target.parent.mkdir()
    target.write_bytes(b"b")
    with pytest.raises(FileExistsError):
        link_or_copy(source, target)
