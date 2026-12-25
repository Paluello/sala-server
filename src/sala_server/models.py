"""Database tables."""

from __future__ import annotations

from datetime import UTC, datetime
from typing import Any

from sqlalchemy import JSON, BigInteger, Boolean, DateTime, Float, ForeignKey, Integer, String, Text
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship


def utcnow() -> datetime:
    """Naive UTC: SQLite does not keep time zones, so everything is stored and compared as UTC."""
    return datetime.now(UTC).replace(tzinfo=None)


class Base(DeclarativeBase):
    type_annotation_map = {dict[str, Any]: JSON, list[Any]: JSON, datetime: DateTime()}


class User(Base):
    """A Jellyfin account that signed in once. Jellyfin admins are Sala-server admins."""

    __tablename__ = "users"

    id: Mapped[str] = mapped_column(String(64), primary_key=True)
    name: Mapped[str] = mapped_column(String(200))
    is_admin: Mapped[bool] = mapped_column(Boolean, default=False)
    created_at: Mapped[datetime] = mapped_column(default=utcnow)
    last_seen: Mapped[datetime] = mapped_column(default=utcnow)


class Setting(Base):
    """One row per group of settings chosen from the settings page (for now: "preferences", "tmdb")."""

    __tablename__ = "settings"

    key: Mapped[str] = mapped_column(String(64), primary_key=True)
    value: Mapped[dict[str, Any]] = mapped_column(default=dict)
    updated_at: Mapped[datetime] = mapped_column(default=utcnow, onupdate=utcnow)


class Source(Base):
    """A Torznab or RSS address added by whoever installs Sala-server. Nothing is preset."""

    __tablename__ = "sources"

    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    name: Mapped[str] = mapped_column(String(200))
    kind: Mapped[str] = mapped_column(String(20), default="torznab")
    url: Mapped[str] = mapped_column(Text)
    api_key: Mapped[str] = mapped_column(Text, default="")
    enabled: Mapped[bool] = mapped_column(Boolean, default=True)
    created_at: Mapped[datetime] = mapped_column(default=utcnow)


class RequestState:
    QUEUED = "queued"
    SEARCHING = "searching"
    NEEDS_PICK = "needs_pick"
    DOWNLOADING = "downloading"
    IMPORTING = "importing"
    REFRESHING = "refreshing"
    READY = "ready"
    FAILED = "failed"
    CANCELLED = "cancelled"

    # States the worker moves forward on its own.
    WORKING = (QUEUED, SEARCHING, DOWNLOADING, IMPORTING, REFRESHING)
    # A new request for the same film is not needed while one of these exists.
    ALIVE = (*WORKING, NEEDS_PICK)
    DONE = (READY, FAILED, CANCELLED)

    # What the apps show ("I miei film": da scegliere, in arrivo, pronti).
    GROUPS = {NEEDS_PICK: "choose", READY: "ready", FAILED: "failed", CANCELLED: "cancelled"}


class CopyStatus:
    NEW = "new"
    TRIED = "tried"
    FAILED = "failed"


class RequestKind:
    MOVIE = "movie"
    SEASON = "season"


class EpisodeState:
    WANTED = "wanted"
    READY = "ready"
    # Nobody shares it now: the request finished without it.
    MISSING = "missing"


class Request(Base):
    """A film, or one season of a series (all of it or some of its episodes)."""

    __tablename__ = "requests"

    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    user_id: Mapped[str] = mapped_column(ForeignKey("users.id"))
    kind: Mapped[str] = mapped_column(String(10), default=RequestKind.MOVIE, server_default=RequestKind.MOVIE)
    tmdb_id: Mapped[int] = mapped_column(Integer, index=True)
    # Series only: the season asked for, and the series' ids and folder in the library if it is already there.
    season: Mapped[int | None] = mapped_column(Integer)
    tvdb_id: Mapped[int | None] = mapped_column(Integer)
    series_path: Mapped[str | None] = mapped_column(Text)
    # How many episodes the season has and how many seasons the series has, to judge the size of packs.
    episode_total: Mapped[int | None] = mapped_column(Integer)
    show_seasons: Mapped[int | None] = mapped_column(Integer)
    imdb_id: Mapped[str | None] = mapped_column(String(20))
    title: Mapped[str] = mapped_column(String(500))
    original_title: Mapped[str] = mapped_column(String(500), default="")
    year: Mapped[int | None] = mapped_column(Integer)
    original_language: Mapped[str | None] = mapped_column(String(10))
    poster_url: Mapped[str | None] = mapped_column(Text)
    backdrop_url: Mapped[str | None] = mapped_column(Text)
    # A better copy of a film already in Jellyfin: the old file goes to the trash when the new one is in.
    replaces_path: Mapped[str | None] = mapped_column(Text)
    # A film asked for in this audio language ("it"): only copies that have it will do. For a film already in
    # Jellyfin (`replaces_path`) the copy only gives its audio track, added to the file that is there.
    language: Mapped[str | None] = mapped_column(String(2))

    state: Mapped[str] = mapped_column(String(20), default=RequestState.QUEUED, index=True)
    message: Mapped[str | None] = mapped_column(Text)
    copy_id: Mapped[int | None] = mapped_column(Integer)
    infohash: Mapped[str | None] = mapped_column(String(64))
    progress: Mapped[float] = mapped_column(Float, default=0.0)
    download_rate: Mapped[int] = mapped_column(BigInteger, default=0)
    peers: Mapped[int] = mapped_column(Integer, default=0)
    size_bytes: Mapped[int] = mapped_column(BigInteger, default=0)
    library_path: Mapped[str | None] = mapped_column(Text)
    # Sharing after the download, until the ratio or the hours chosen in the preferences.
    seeding: Mapped[bool] = mapped_column(Boolean, default=False)
    seeding_since: Mapped[datetime | None] = mapped_column(DateTime)
    last_progress_at: Mapped[datetime | None] = mapped_column(DateTime)

    created_at: Mapped[datetime] = mapped_column(default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(default=utcnow, onupdate=utcnow)
    finished_at: Mapped[datetime | None] = mapped_column(DateTime)

    copies: Mapped[list[Copy]] = relationship(
        back_populates="request", cascade="all, delete-orphan", order_by="Copy.rank", lazy="selectin"
    )
    episodes: Mapped[list[Episode]] = relationship(
        back_populates="request", cascade="all, delete-orphan", order_by="Episode.episode", lazy="selectin"
    )

    @property
    def is_season(self) -> bool:
        return self.kind == RequestKind.SEASON

    @property
    def adds_language(self) -> bool:
        """The film is there already: only the audio in `language` is wanted."""
        return bool(self.language and self.replaces_path)


class Episode(Base):
    """One episode a season request wants."""

    __tablename__ = "episodes"

    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    request_id: Mapped[int] = mapped_column(ForeignKey("requests.id", ondelete="CASCADE"), index=True)
    episode: Mapped[int] = mapped_column(Integer)
    title: Mapped[str] = mapped_column(Text, default="")
    air_date: Mapped[str | None] = mapped_column(String(10))
    state: Mapped[str] = mapped_column(String(20), default=EpisodeState.WANTED)
    library_path: Mapped[str | None] = mapped_column(Text)

    request: Mapped[Request] = relationship(back_populates="episodes")


class Copy(Base):
    """A copy found for a request, scored. Kept so the person can pick another one."""

    __tablename__ = "copies"

    id: Mapped[int] = mapped_column(Integer, primary_key=True)
    request_id: Mapped[int] = mapped_column(ForeignKey("requests.id", ondelete="CASCADE"), index=True)
    rank: Mapped[int] = mapped_column(Integer, default=0)
    title: Mapped[str] = mapped_column(Text)
    size_bytes: Mapped[int] = mapped_column(BigInteger, default=0)
    seeders: Mapped[int] = mapped_column(Integer, default=0)
    link: Mapped[str] = mapped_column(Text)
    infohash: Mapped[str | None] = mapped_column(String(64))
    source_name: Mapped[str] = mapped_column(String(200), default="")
    score: Mapped[float] = mapped_column(Float, default=0.0)
    auto_ok: Mapped[bool] = mapped_column(Boolean, default=False)
    detail: Mapped[dict[str, Any]] = mapped_column(default=dict)
    status: Mapped[str] = mapped_column(String(20), default=CopyStatus.NEW)
    failure: Mapped[str | None] = mapped_column(Text)

    request: Mapped[Request] = relationship(back_populates="copies")
