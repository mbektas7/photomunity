"""Mesaj düzenleme: messages.edited_at

Revision ID: f4b8d2a6c1e9
Revises: e3c5a9d1f7b2
"""
import sqlalchemy as sa
from alembic import op

revision = "f4b8d2a6c1e9"
down_revision = "e3c5a9d1f7b2"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("messages", sa.Column("edited_at", sa.DateTime(timezone=True), nullable=True))


def downgrade() -> None:
    op.drop_column("messages", "edited_at")
