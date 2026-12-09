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

    @property
    def trash_dir(self) -> Path:
        return self.data_dir / "trash"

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
