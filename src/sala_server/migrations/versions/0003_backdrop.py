"""The film's wide image on requests, for the cards of the web page and the apps.

Revision ID: 0003
Revises: 0002
Create Date: 2026-12-20
"""

import sqlalchemy as sa
from alembic import op

revision = "0003"
down_revision = "0002"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("requests") as batch:
        batch.add_column(sa.Column("backdrop_url", sa.Text()))


def downgrade() -> None:
    with op.batch_alter_table("requests") as batch:
        batch.drop_column("backdrop_url")
