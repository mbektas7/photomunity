"""Yönetim panelinden girilen entegrasyon ayarları (şifreli)

app_settings(key, value_encrypted, updated_by, updated_at). Değerler Fernet ile şifrelenir; anahtar
SETTINGS_ENCRYPTION_KEY ya da JWT_SECRET'tan türetilir (app.services.app_settings).

Revision ID: c4f8a2e6d1b9
Revises: b9e4d2c7a1f3
"""
import sqlalchemy as sa
from alembic import op

revision = "c4f8a2e6d1b9"
down_revision = "b9e4d2c7a1f3"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "app_settings",
        sa.Column("key", sa.String(64), primary_key=True),
        sa.Column("value_encrypted", sa.Text(), nullable=False),
        sa.Column("updated_by", sa.Uuid(), sa.ForeignKey("users.id", ondelete="SET NULL"), nullable=True),
        sa.Column("updated_at", sa.DateTime(timezone=True), server_default=sa.func.now(), nullable=False),
    )


def downgrade() -> None:
    op.drop_table("app_settings")
