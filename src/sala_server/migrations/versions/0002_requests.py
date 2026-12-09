"""Requests and the copies found for them.

Revision ID: 0002
Revises: 0001
Create Date: 2026-12-09
"""

import sqlalchemy as sa
from alembic import op

revision = "0002"
down_revision = "0001"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "requests",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.String(64), sa.ForeignKey("users.id"), nullable=False),
        sa.Column("tmdb_id", sa.Integer(), nullable=False, index=True),
        sa.Column("imdb_id", sa.String(20)),
        sa.Column("title", sa.String(500), nullable=False),
        sa.Column("original_title", sa.String(500), nullable=False),
        sa.Column("year", sa.Integer()),
        sa.Column("original_language", sa.String(10)),
        sa.Column("poster_url", sa.Text()),
        sa.Column("replaces_path", sa.Text()),
        sa.Column("state", sa.String(20), nullable=False, index=True),
        sa.Column("message", sa.Text()),
        sa.Column("copy_id", sa.Integer()),
        sa.Column("infohash", sa.String(64)),
        sa.Column("progress", sa.Float(), nullable=False),
        sa.Column("download_rate", sa.BigInteger(), nullable=False),
        sa.Column("peers", sa.Integer(), nullable=False),
        sa.Column("size_bytes", sa.BigInteger(), nullable=False),
        sa.Column("library_path", sa.Text()),
        sa.Column("seeding", sa.Boolean(), nullable=False),
        sa.Column("seeding_since", sa.DateTime()),
        sa.Column("last_progress_at", sa.DateTime()),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("updated_at", sa.DateTime(), nullable=False),
        sa.Column("finished_at", sa.DateTime()),
    )
    op.create_table(
        "copies",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column(
            "request_id", sa.Integer(), sa.ForeignKey("requests.id", ondelete="CASCADE"), nullable=False, index=True
        ),
        sa.Column("rank", sa.Integer(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False),
        sa.Column("size_bytes", sa.BigInteger(), nullable=False),
        sa.Column("seeders", sa.Integer(), nullable=False),
        sa.Column("link", sa.Text(), nullable=False),
        sa.Column("infohash", sa.String(64)),
        sa.Column("source_name", sa.String(200), nullable=False),
        sa.Column("score", sa.Float(), nullable=False),
        sa.Column("auto_ok", sa.Boolean(), nullable=False),
        sa.Column("detail", sa.JSON(), nullable=False),
        sa.Column("status", sa.String(20), nullable=False),
        sa.Column("failure", sa.Text()),
    )


def downgrade() -> None:
    op.drop_table("copies")
    op.drop_table("requests")
