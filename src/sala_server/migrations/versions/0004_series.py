"""Series: a request can be one season of a series, with the episodes it wants.

Revision ID: 0004
Revises: 0003
Create Date: 2026-12-20
"""

import sqlalchemy as sa
from alembic import op

revision = "0004"
down_revision = "0003"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("requests") as batch:
        batch.add_column(sa.Column("kind", sa.String(10), nullable=False, server_default="movie"))
        batch.add_column(sa.Column("season", sa.Integer()))
        batch.add_column(sa.Column("tvdb_id", sa.Integer()))
        batch.add_column(sa.Column("series_path", sa.Text()))
        batch.add_column(sa.Column("episode_total", sa.Integer()))
        batch.add_column(sa.Column("show_seasons", sa.Integer()))
    op.create_table(
        "episodes",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("request_id", sa.Integer(), sa.ForeignKey("requests.id", ondelete="CASCADE"), nullable=False),
        sa.Column("episode", sa.Integer(), nullable=False),
        sa.Column("title", sa.Text(), nullable=False, server_default=""),
        sa.Column("air_date", sa.String(10)),
        sa.Column("state", sa.String(20), nullable=False, server_default="wanted"),
        sa.Column("library_path", sa.Text()),
    )
    op.create_index("ix_episodes_request_id", "episodes", ["request_id"])


def downgrade() -> None:
    op.drop_index("ix_episodes_request_id", "episodes")
    op.drop_table("episodes")
    with op.batch_alter_table("requests") as batch:
        batch.drop_column("show_seasons")
        batch.drop_column("episode_total")
        batch.drop_column("series_path")
        batch.drop_column("tvdb_id")
        batch.drop_column("season")
        batch.drop_column("kind")
