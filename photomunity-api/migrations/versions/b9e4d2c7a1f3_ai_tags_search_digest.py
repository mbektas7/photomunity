"""YZ etiketleri, akıllı arama (search_text + pg_trgm), haftalık özet

photos.ai_tags, ai_tags_hidden, ai_tagged_at, ai_tag_attempted_at, search_text (+ mevcut kareler için doldurma);
users.last_digest_week. Postgres'te pg_trgm eklentisi ve search_text üzerinde GIN trigram indeksi.

Revision ID: b9e4d2c7a1f3
Revises: a7c3e9f1b5d2
"""
import sqlalchemy as sa
from alembic import op

revision = "b9e4d2c7a1f3"
down_revision = "a7c3e9f1b5d2"
branch_labels = None
depends_on = None


def _backfill_search_text(bind) -> None:
    from app.services.search import normalize

    photos = sa.table("photos", sa.column("id", sa.Uuid()), sa.column("user_id", sa.Uuid()),
                      sa.column("title", sa.String()), sa.column("description", sa.Text()), sa.column("tags", sa.JSON()),
                      sa.column("location_name", sa.String()), sa.column("search_text", sa.Text()))
    users = sa.table("users", sa.column("id", sa.Uuid()), sa.column("username", sa.String()),
                     sa.column("display_name", sa.String()))
    exif = sa.table("photo_exif", sa.column("photo_id", sa.Uuid()), sa.column("camera_make", sa.String()),
                    sa.column("camera_model", sa.String()), sa.column("lens", sa.String()))
    rows = bind.execute(
        sa.select(photos.c.id, photos.c.title, photos.c.description, photos.c.tags, photos.c.location_name,
                  users.c.username, users.c.display_name, exif.c.camera_make, exif.c.camera_model, exif.c.lens)
        .select_from(photos.join(users, users.c.id == photos.c.user_id)
                     .outerjoin(exif, exif.c.photo_id == photos.c.id))).all()
    for r in rows:
        parts = [r.title, r.description, *(r.tags or []), r.location_name, r.camera_make, r.camera_model, r.lens,
                 r.username, r.display_name]
        text = " ".join(n for n in (normalize(p) for p in parts) if n)
        bind.execute(photos.update().where(photos.c.id == r.id).values(search_text=text))


def upgrade() -> None:
    op.add_column("photos", sa.Column("ai_tags", sa.JSON(), nullable=False, server_default="[]"))
    op.add_column("photos", sa.Column("ai_tags_hidden", sa.JSON(), nullable=False, server_default="[]"))
    op.add_column("photos", sa.Column("ai_tagged_at", sa.DateTime(timezone=True), nullable=True))
    op.add_column("photos", sa.Column("ai_tag_attempted_at", sa.DateTime(timezone=True), nullable=True))
    op.create_index("ix_photos_ai_tag_attempted_at", "photos", ["ai_tag_attempted_at"])
    op.add_column("photos", sa.Column("search_text", sa.Text(), nullable=False, server_default=""))
    op.add_column("users", sa.Column("last_digest_week", sa.String(8), nullable=True))

    bind = op.get_bind()
    _backfill_search_text(bind)
    if bind.dialect.name == "postgresql":
        op.execute("CREATE EXTENSION IF NOT EXISTS pg_trgm")
        op.execute("CREATE INDEX IF NOT EXISTS ix_photos_search_text_trgm ON photos USING gin (search_text gin_trgm_ops)")


def downgrade() -> None:
    if op.get_bind().dialect.name == "postgresql":
        op.execute("DROP INDEX IF EXISTS ix_photos_search_text_trgm")
    op.drop_column("users", "last_digest_week")
    op.drop_column("photos", "search_text")
    op.drop_index("ix_photos_ai_tag_attempted_at", table_name="photos")
    op.drop_column("photos", "ai_tag_attempted_at")
    op.drop_column("photos", "ai_tagged_at")
    op.drop_column("photos", "ai_tags_hidden")
    op.drop_column("photos", "ai_tags")
