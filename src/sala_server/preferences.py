"""What the person chose at first start: languages, quality, limits. Stored in the settings table."""

from __future__ import annotations

import re

from pydantic import BaseModel, ConfigDict, Field, field_validator
from pydantic.alias_generators import to_camel
from sqlalchemy.ext.asyncio import AsyncSession

from sala_server.models import Setting

LANGUAGE_CODE = re.compile(r"^[a-z]{2}$")
RESOLUTIONS = (2160, 1080, 720, 480)


class Preferences(BaseModel):
    model_config = ConfigDict(alias_generator=to_camel, populate_by_name=True)

    # False until someone saves the first-start screen; until then the server asks for it.
    configured: bool = False

    # Audio languages in order of preference, as ISO 639-1 codes ("it", "en").
    audio_languages: list[str] = Field(default_factory=list, max_length=10)
    # "The film's own language is fine too": a copy in the original language counts as a match,
    # after the languages above. Only for these original languages (empty = any original language).
    accept_original_language: bool = True
    original_languages: list[str] = Field(default_factory=list, max_length=20)
    # Films with two audio tracks: copies with a preferred language and the original one come first (see
    # `language_pair`). When no copy has both, ask which one to take instead of settling for one language.
    prefer_both_languages: bool = True
    ask_without_both: bool = True
    subtitle_languages: list[str] = Field(default_factory=list, max_length=10)

    # Catalog language for titles and plots from TMDB.
    catalog_language: str = "it-IT"

    max_resolution: int = 2160
    # Limits in GB, so a 4K copy stays watchable over the network and the NAS does not fill up.
    max_gb_2160: float = 25.0
    max_gb_1080: float = 12.0
    max_gb_720: float = 6.0
    # The same limits for one episode of a series (a season pack is divided by its episodes).
    episode_max_gb_2160: float = 10.0
    episode_max_gb_1080: float = 4.0
    episode_max_gb_720: float = 2.0
    min_seeders: int = 2
    avoid_words: list[str] = Field(default_factory=list, max_length=50)

    # Downloads.
    max_active_downloads: int = Field(default=2, ge=1, le=10)
    download_kbps: int = Field(default=0, ge=0)  # 0 = no limit
    upload_kbps: int = Field(default=0, ge=0)
    # After the download the copy keeps being shared until one of these is reached.
    seed_ratio: float = Field(default=1.0, ge=0)
    seed_hours: float = Field(default=72, ge=0)
    # A download that does not move for this long is dropped for the next copy.
    stall_hours: float = Field(default=6, gt=0)

    @field_validator("audio_languages", "original_languages", "subtitle_languages")
    @classmethod
    def _codes(cls, value: list[str]) -> list[str]:
        out: list[str] = []
        for code in value:
            code = code.strip().lower()
            if not LANGUAGE_CODE.match(code):
                raise ValueError(f"'{code}' is not a two-letter language code")
            if code not in out:
                out.append(code)
        return out

    @field_validator("max_resolution")
    @classmethod
    def _resolution(cls, value: int) -> int:
        if value not in RESOLUTIONS:
            raise ValueError(f"max resolution must be one of {RESOLUTIONS}")
        return value

    def language_pair(self, original_language: str | None) -> tuple[str, str] | None:
        """The two languages a copy should have: the first preferred one that is not the original, and the
        original. None when one language is enough: the original is not wanted, or it is the only one chosen."""
        if not self.prefer_both_languages or not original_language:
            return None
        accepted = self.accept_original_language and (
            not self.original_languages or original_language in self.original_languages
        )
        if not accepted and original_language not in self.audio_languages:
            return None
        other = next((code for code in self.audio_languages if code != original_language), None)
        return (other, original_language) if other else None

    def for_language(self, code: str | None) -> Preferences:
        """The preferences for a film asked for in one language: that one, with the original if it can be had."""
        if not code:
            return self
        return self.model_copy(
            update={"audio_languages": [code], "accept_original_language": True, "original_languages": []}
        )

    def max_gb(self, resolution: int | None) -> float:
        if resolution is None or resolution >= 2160:
            return self.max_gb_2160
        if resolution >= 1080:
            return self.max_gb_1080
        return self.max_gb_720

    def episode_max_gb(self, resolution: int | None) -> float:
        if resolution is None or resolution >= 2160:
            return self.episode_max_gb_2160
        if resolution >= 1080:
            return self.episode_max_gb_1080
        return self.episode_max_gb_720


KEY = "preferences"


async def load_preferences(session: AsyncSession) -> Preferences:
    row = await session.get(Setting, KEY)
    return Preferences.model_validate(row.value) if row else Preferences()


async def save_preferences(session: AsyncSession, preferences: Preferences) -> None:
    row = await session.get(Setting, KEY)
    value = preferences.model_dump(mode="json")
    if row is None:
        session.add(Setting(key=KEY, value=value))
    else:
        row.value = value
    await session.commit()
