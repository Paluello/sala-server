"""Puts three invented films among the downloads of the simulator, as if they had been downloaded."""

import json
import pathlib
import shutil
import sys

root = pathlib.Path(sys.argv[1]) / "Library/Application Support/Films"
art = pathlib.Path(sys.argv[2])
films = [
    ("f01", "La notte dei fari", "la-notte-dei-fari", 2024, 118, "original", 14_200_000_000, 0.42),
    ("f15", "Cielo a pezzi", "cielo-a-pezzi", 2024, 108, "medium", 6_600_000_000, 0),
    ("f06", "Ultimo treno per Nord", "ultimo-treno-per-nord", 2020, 109, "low", 2_700_000_000, 0),
]
for id, title, slug, year, minutes, quality, size, seen in films:
    folder = root / id
    folder.mkdir(parents=True, exist_ok=True)
    ticks = minutes * 60 * 10_000_000
    film = {
        "movie": {
            "Id": id,
            "Name": title,
            "ProductionYear": year,
            "RunTimeTicks": ticks,
            "ImageTags": {"Primary": "demo"},
            "BackdropImageTags": ["demo"],
            "UserData": {"PlaybackPositionTicks": int(ticks * seen), "Played": False},
        },
        "source": {"Id": id + "-src", "Container": "mkv", "MediaStreams": []},
        "quality": quality,
        "fileName": "film.mkv",
        "bytes": size,
        "finished": True,
        "position": minutes * 60 * seen,
        "needsSync": False,
    }
    (folder / "film.json").write_text(json.dumps(film))
    (folder / "film.mkv").write_bytes(b"")
    shutil.copy(art / f"demo-{slug}-poster.jpg", folder / "poster.jpg")
    shutil.copy(art / f"demo-{slug}-wide.jpg", folder / "wide.jpg")
