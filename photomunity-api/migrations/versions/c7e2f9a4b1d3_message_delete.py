"""Mesajı herkesten silme: messages.deleted_at

Revision ID: c7e2f9a4b1d3
Revises: b5d1e8f3a7c2
"""
import sqlalchemy as sa
from alembic import op

revision = "c7e2f9a4b1d3"
down_revision = "b5d1e8f3a7c2"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("messages", sa.Column("deleted_at", sa.DateTime(timezone=True), nullable=True))


def downgrade() -> None:
    op.drop_column("messages", "deleted_at")
