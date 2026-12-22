"""Settings that must be known before the server starts, read from SALA_* environment variables.

Everything a person chooses (languages, sources, the TMDB key, limits) lives in the database
and is changed from the settings page or the API, not here.
"""

from __future__ import annotations

import secrets
from functools import cached_property
from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_prefix="SALA_", env_file=".env", extra="ignore")

    jellyfin_url: str = "http://jellyfin:8096"
    jellyfin_api_key: str = ""

    # The films library Jellyfin reads, and the folder where downloads land. A finished film is
    # hardlinked from one to the other (no double space, sharing goes on), and Linux refuses
    # hardlinks between two different mounts even on the same disk: so by default the downloads
    # live in a hidden folder inside the one mounted films folder, which Jellyfin skips.
    movies_dir: Path = Path("/films")
    downloads_dir: Path = Path("/films/.sala-download")
    data_dir: Path = Path("/data")
    # The series library, with its own hidden downloads folder for the same reason. Series are
    # offered only when this folder is mounted.
    series_dir: Path = Path("/series")

    # Can also be set from the settings page; the page wins when both are set.
    tmdb_api_key: str = ""
    tmdb_url: str = "https://api.themoviedb.org/3"
    tmdb_image_url: str = "https://image.tmdb.org/t/p"

    secret_key: str = ""
    token_days: int = 90
    source_timeout_seconds: float = 25.0
    port: int = 8585

    @property
    def database_path(self) -> Path:
        return self.data_dir / "sala.db"

    # Where Jellyfin sees the films folder inside its own container (for example /media/film), so a
    # path Jellyfin gives back can be found here. Empty = the same path as SALA_MOVIES_DIR.
    jellyfin_movies_path: str = ""
    # The same for the series folder (for example /media/serie).
    jellyfin_series_path: str = ""

    # The settings page (plain files). In the image it sits at /app/web; from a checkout, next to src/.
    web_dir: Path = Path(__file__).resolve().parents[2] / "web"

    # Optional VPN: run Sala-server inside a VPN container's network (see docker-compose.vpn.yml). When
    # required, downloads pause whenever the VPN's status address does not say it is running.
    vpn_required: bool = False
    vpn_status_url: str = "http://127.0.0.1:8000/v1/vpn/status"
    vpn_api_key: str = ""

    # Bridge: the app reaches this server and Jellyfin from outside the house through iroh. The UDP port is
    # fixed so it can be published by Docker (and opened on the router, optional) for direct connections.
    # The relay is used only when no direct path exists; empty = iroh's free public ones.
    bridge_enabled: bool = True
    bridge_port: int = 8586
    bridge_relay: str = ""

    torrent_port: int = 6881
    trash_days: int = 30
    worker_interval_seconds: float = 3.0

    @property
    def trash_dir(self) -> Path:
        """Inside the films folder (same volume), so moving a 20 GB film to the trash is instant."""
        return self.movies_dir / ".sala-cestino"

    @property
    def series_downloads_dir(self) -> Path:
        return self.series_dir / ".sala-download"

    @property
    def series_enabled(self) -> bool:
        return self.series_dir.is_dir()

    @property
    def torrent_state_dir(self) -> Path:
        return self.data_dir / "torrents"

    def local_movie_path(self, jellyfin_path: str | None) -> Path | None:
        """A file path as Jellyfin reports it, translated to this container's films folder."""
        return _translate(jellyfin_path, self.jellyfin_movies_path, self.movies_dir)

    def local_series_path(self, jellyfin_path: str | None) -> Path | None:
        """A series folder or episode path as Jellyfin reports it, translated to this container's series folder."""
        return _translate(jellyfin_path, self.jellyfin_series_path, self.series_dir)

    @cached_property
    def signing_key(self) -> str:
        """SALA_SECRET_KEY, or a random key generated once and kept in the data folder."""
        if self.secret_key:
            return self.secret_key
        path = self.data_dir / "secret.key"
        if path.exists():
            return path.read_text().strip()
        self.data_dir.mkdir(parents=True, exist_ok=True)
        key = secrets.token_urlsafe(48)
        path.write_text(key)
        path.chmod(0o600)
        return key


def _translate(jellyfin_path: str | None, jellyfin_prefix: str, local_dir: Path) -> Path | None:
    if not jellyfin_path:
        return None
    prefix = jellyfin_prefix.rstrip("/")
    if prefix and (jellyfin_path == prefix or jellyfin_path.startswith(prefix + "/")):
        return local_dir / jellyfin_path[len(prefix) :].lstrip("/")
    path = Path(jellyfin_path)
    return path if path.is_relative_to(local_dir) else None
