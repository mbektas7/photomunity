"""Akıllı fotoğraf araması: başlık, açıklama, etiketler, YZ etiketleri (TR+EN), yer, ekipman ve fotoğrafçı.

Her kelime normalleştirilmiş search_text içinde geçmelidir (VE). Postgres'te pg_trgm GIN indeksi ILIKE '%w%'
aramalarını hızlandırır. Sıralama sınırlı bir aday kümesi (en yeni CANDIDATES eşleşme) üzerinde Python'da yapılır:
önce alaka puanı, sonra beğeni, sonra yenilik.
"""
from fastapi import APIRouter, Depends, Query
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.api.deps import get_optional_user, owner_visible
from app.api.v1.photos import _cards
from app.core.database import get_db
from app.core.errors import AppError
from app.models import Like, Photo, PhotoStatus, User
from app.schemas import PhotoPage
from app.services.search import escape_like, normalize, score, visible_ai_tags

router = APIRouter(tags=["search"])

CANDIDATES = 1000
MAX_WORDS = 8


@router.get("/search/photos", response_model=PhotoPage)
async def search_photos(q: str = Query("", max_length=200), cursor: str | None = None,
                        limit: int = Query(24, ge=1, le=60), viewer: User | None = Depends(get_optional_user),
                        db: AsyncSession = Depends(get_db)):
    norm = normalize(q)
    if len(q.strip()) < 2 or len(norm.replace(" ", "")) < 2:
        raise AppError(422, "query_too_short")
    words = list(dict.fromkeys(norm.split()))[:MAX_WORDS]

    conds = [Photo.status == PhotoStatus.published, Photo.hidden.is_(False), *owner_visible(viewer)]
    conds += [Photo.search_text.ilike(f"%{escape_like(w)}%", escape="\\") for w in words]
    rows = (await db.execute(
        select(Photo.id, Photo.title, Photo.tags, Photo.ai_tags, Photo.ai_tags_hidden, Photo.location_name,
               Photo.published_at, User.username, User.display_name)
        .join(User, User.id == Photo.user_id).where(*conds)
        .order_by(Photo.published_at.desc(), Photo.id.desc()).limit(CANDIDATES))).all()
    if not rows:
        return PhotoPage(items=[], next_cursor=None)

    ids = [r.id for r in rows]
    likes = dict((await db.execute(select(Like.photo_id, func.count()).where(Like.photo_id.in_(ids))
                                   .group_by(Like.photo_id))).all())

    def key(r):
        s = score(words, title=r.title, tags=r.tags or [], place=r.location_name,
                  ai_tags=visible_ai_tags(tags=r.ai_tags, hidden=r.ai_tags_hidden),
                  owner=(r.username or "", r.display_name or ""))
        ts = r.published_at.timestamp() if r.published_at else 0
        return (-s, -likes.get(r.id, 0), -ts)

    ranked = [r.id for r in sorted(rows, key=key)]
    offset = int(cursor) if cursor and cursor.isdigit() else 0
    page_ids = ranked[offset:offset + limit]
    photos = {p.id: p for p in await db.scalars(
        select(Photo).where(Photo.id.in_(page_ids)).options(selectinload(Photo.user)))} if page_ids else {}
    cards = await _cards(db, [photos[i] for i in page_ids if i in photos], viewer)
    nxt = str(offset + limit) if len(ranked) > offset + limit else None
    return PhotoPage(items=cards, next_cursor=nxt)
