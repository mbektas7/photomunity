"""Canlı öncesi sağlamlaştırma: refresh_sessions.rotated_at, contests.update_emailed_at, photos.processing_at

rotated_at: refresh token rotasyon anı. Eski token bu andan sonraki 60 sn içinde tekrar gelirse (eşzamanlı
yenileme) tüm oturumlar kapatılmaz.
photos.processing_at: işlemeye alındığı an; 15 dakikadan uzun "processing"te kalan kareler worker'da başarısız sayılır.
update_emailed_at: yarışma güncelleme e-postalarının en fazla saatte bir gitmesi için son gönderim anı.

Revision ID: f7d3b9a2c5e1
Revises: e6c2a8f4d1b7
"""
import sqlalchemy as sa
from alembic import op

revision = "f7d3b9a2c5e1"
down_revision = "e6c2a8f4d1b7"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("refresh_sessions", sa.Column("rotated_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("contests", sa.Column("update_emailed_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("photos", sa.Column("processing_at", sa.DateTime(timezone=True), nullable=True))


def downgrade() -> None:
    op.drop_column("photos", "processing_at")
    op.drop_column("contests", "update_emailed_at")
    op.drop_column("refresh_sessions", "rotated_at")
