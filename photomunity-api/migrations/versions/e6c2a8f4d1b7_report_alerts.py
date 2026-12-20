"""Yeni şikâyet uyarıları: reports.alert_emailed_at

Destek adresine giden özet e-postanın (en fazla 10 dakikada bir) hangi şikâyetleri kapsadığını tutar.
Mevcut şikâyetler işaretlenir: göçten sonra eski şikâyetler için toplu e-posta gitmez.
Yeni hedef türleri (community, group, critique, event) mevcut String(10) sütununa sığar.

Revision ID: e6c2a8f4d1b7
Revises: d7a3e1f9c2b6
"""
import sqlalchemy as sa
from alembic import op

revision = "e6c2a8f4d1b7"
down_revision = "d7a3e1f9c2b6"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("reports", sa.Column("alert_emailed_at", sa.DateTime(timezone=True), nullable=True))
    op.create_index("ix_reports_alert_emailed_at", "reports", ["alert_emailed_at"])
    op.execute("UPDATE reports SET alert_emailed_at = created_at")


def downgrade() -> None:
    op.drop_index("ix_reports_alert_emailed_at", table_name="reports")
    op.drop_column("reports", "alert_emailed_at")
