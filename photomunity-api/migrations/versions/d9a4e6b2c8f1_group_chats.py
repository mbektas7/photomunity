"""Grup sohbetleri: chat_groups, chat_group_members; messages.group_id + messages.system, conversation_id boş olabilir

Revision ID: d9a4e6b2c8f1
Revises: c7e2f9a4b1d3
"""
import sqlalchemy as sa
from alembic import op

revision = "d9a4e6b2c8f1"
down_revision = "c7e2f9a4b1d3"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "chat_groups",
        sa.Column("id", sa.Uuid(), primary_key=True),
        sa.Column("name", sa.String(60), nullable=False),
        sa.Column("photo", sa.JSON(), nullable=True),
        sa.Column("created_by", sa.Uuid(), sa.ForeignKey("users.id", ondelete="SET NULL"), nullable=True),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
        sa.Column("last_message_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
    )
    op.create_index("ix_chat_groups_last_message_at", "chat_groups", ["last_message_at"])

    op.create_table(
        "chat_group_members",
        sa.Column("group_id", sa.Uuid(), sa.ForeignKey("chat_groups.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("user_id", sa.Uuid(), sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("role", sa.String(10), nullable=False),
        sa.Column("status", sa.String(10), nullable=False),
        sa.Column("invited_by", sa.Uuid(), sa.ForeignKey("users.id", ondelete="SET NULL"), nullable=True),
        sa.Column("muted", sa.Boolean(), server_default=sa.false(), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
        sa.Column("joined_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("last_read_at", sa.DateTime(timezone=True), nullable=True),
    )
    op.create_index("ix_chat_group_members_user_id", "chat_group_members", ["user_id"])
    op.create_index("ix_chat_group_members_status", "chat_group_members", ["status"])

    op.alter_column("messages", "conversation_id", existing_type=sa.Uuid(), nullable=True)
    op.add_column("messages", sa.Column("group_id", sa.Uuid(), sa.ForeignKey("chat_groups.id", ondelete="CASCADE"), nullable=True))
    op.add_column("messages", sa.Column("system", sa.JSON(), nullable=True))
    op.create_index("ix_messages_group_created", "messages", ["group_id", "created_at"])
    op.create_check_constraint("ck_messages_one_parent", "messages", "(conversation_id IS NULL) <> (group_id IS NULL)")


def downgrade() -> None:
    op.execute("DELETE FROM messages WHERE group_id IS NOT NULL")
    op.drop_constraint("ck_messages_one_parent", "messages", type_="check")
    op.drop_index("ix_messages_group_created", table_name="messages")
    op.drop_column("messages", "system")
    op.drop_column("messages", "group_id")
    op.alter_column("messages", "conversation_id", existing_type=sa.Uuid(), nullable=False)
    op.drop_index("ix_chat_group_members_status", table_name="chat_group_members")
    op.drop_index("ix_chat_group_members_user_id", table_name="chat_group_members")
    op.drop_table("chat_group_members")
    op.drop_index("ix_chat_groups_last_message_at", table_name="chat_groups")
    op.drop_table("chat_groups")
