"""A request can ask for a film in a given audio language.

Revision ID: 0005
Revises: 0004
Create Date: 2026-12-25
"""

import sqlalchemy as sa
from alembic import op

revision = "0005"
down_revision = "0004"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("requests") as batch:
        batch.add_column(sa.Column("language", sa.String(2)))


def downgrade() -> None:
    with op.batch_alter_table("requests") as batch:
        batch.drop_column("language")
