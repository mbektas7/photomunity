"""Sabitlenmiş mesaj: conversations / chat_groups.pinned_message_id, pinned_by_id, pinned_at

Revision ID: a7c3e9f1b5d2
Revises: f4b8d2a6c1e9
"""
import sqlalchemy as sa
from alembic import op

revision = "a7c3e9f1b5d2"
down_revision = "f4b8d2a6c1e9"
branch_labels = None
depends_on = None

TABLES = ("conversations", "chat_groups")


def upgrade() -> None:
    for table in TABLES:
        op.add_column(table, sa.Column("pinned_message_id", sa.Uuid(), nullable=True))
        op.add_column(table, sa.Column("pinned_by_id", sa.Uuid(), nullable=True))
        op.add_column(table, sa.Column("pinned_at", sa.DateTime(timezone=True), nullable=True))
        op.create_foreign_key(f"fk_{table}_pinned_message", table, "messages", ["pinned_message_id"], ["id"], ondelete="SET NULL")
        op.create_foreign_key(f"fk_{table}_pinned_by", table, "users", ["pinned_by_id"], ["id"], ondelete="SET NULL")


def downgrade() -> None:
    for table in TABLES:
        op.drop_constraint(f"fk_{table}_pinned_by", table, type_="foreignkey")
        op.drop_constraint(f"fk_{table}_pinned_message", table, type_="foreignkey")
        op.drop_column(table, "pinned_at")
        op.drop_column(table, "pinned_by_id")
        op.drop_column(table, "pinned_message_id")
