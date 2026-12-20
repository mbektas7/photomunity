"""Sign in with Apple yenileme belirteci (hesap silinince iptal için, App Store 5.1.1(v))

auth_identities.provider_token: app_settings.encrypt ile şifreli; yalnız Apple kimliklerinde dolu.

Revision ID: d7a3e1f9c2b6
Revises: c4f8a2e6d1b9
"""
import sqlalchemy as sa
from alembic import op

revision = "d7a3e1f9c2b6"
down_revision = "c4f8a2e6d1b9"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("auth_identities", sa.Column("provider_token", sa.Text(), nullable=True))


def downgrade() -> None:
    op.drop_column("auth_identities", "provider_token")
