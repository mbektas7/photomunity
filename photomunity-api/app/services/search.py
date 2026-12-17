"""Fotoğraf araması: Türkçe duyarlı normalleştirme ve photos.search_text alanının bakımı.

search_text; başlık, açıklama, kullanıcı etiketleri, YZ etiketleri (TR+EN, gizlenenler hariç), yer adı,
kamera/lens ve fotoğrafçının kullanıcı adı / görünen adından oluşur. Bunlardan biri değiştiğinde
refresh_search_text çağrılır.
"""
import re
import unicodedata
import uuid

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.models import Photo, PhotoExif, User

_NON_WORD = re.compile(r"[^\w]+", re.UNICODE)


def normalize(text: str | None) -> str:
    """Küçük harf, Türkçe katlama (ı→i, ş→s, ç→c, ğ→g, ö→o, ü→u), aksan temizliği, noktalama → boşluk."""
    if not text:
        return ""
    s = text.replace("İ", "i").replace("I", "i").lower().replace("ı", "i")
    s = "".join(ch for ch in unicodedata.normalize("NFKD", s) if not unicodedata.combining(ch))
    s = _NON_WORD.sub(" ", s).replace("_", " ")
    return " ".join(s.split())


def visible_ai_tags(photo: Photo | None = None, *, tags: list | None = None, hidden: list | None = None) -> list[dict]:
    if photo is not None:
        tags, hidden = photo.ai_tags, photo.ai_tags_hidden
    hidden_n = {normalize(h) for h in (hidden or [])}
    return [t for t in (tags or [])
            if isinstance(t, dict) and normalize(t.get("tr")) not in hidden_n and normalize(t.get("en")) not in hidden_n]


def localized_ai_tags(photo: Photo, locale: str) -> list[str]:
    lang = "en" if locale == "en" else "tr"
    out: list[str] = []
    for t in visible_ai_tags(photo):
        value = (t.get(lang) or t.get("en") or t.get("tr") or "").strip().lower()
        if value and value not in out:
            out.append(value)
    return out[:12]


def build_search_text(photo: Photo, user: User | None, exif: PhotoExif | None) -> str:
    parts: list[str | None] = [photo.title, photo.description, *(photo.tags or []), photo.location_name]
    for t in visible_ai_tags(photo):
        parts += [t.get("tr"), t.get("en")]
    if exif is not None:
        parts += [exif.camera_make, exif.camera_model, exif.lens]
    if user is not None:
        parts += [user.username, user.display_name]
    words: list[str] = []
    for p in parts:
        n = normalize(p)
        if n:
            words.append(n)
    return " ".join(words)


def set_search_text(photo: Photo, user: User | None, exif: PhotoExif | None) -> None:
    photo.search_text = build_search_text(photo, user, exif)


async def refresh_search_text(db: AsyncSession, photo: Photo) -> None:
    """İlişkileri yüklemeden (lazy="raise") gerekenleri ayrıca okuyup search_text'i yeniler. Commit çağırana aittir."""
    user = await db.get(User, photo.user_id)
    exif = await db.scalar(select(PhotoExif).where(PhotoExif.photo_id == photo.id))
    set_search_text(photo, user, exif)


async def refresh_user_photos(db: AsyncSession, user: User) -> None:
    """Kullanıcı adı / görünen ad değişince o kişinin tüm karelerinin search_text'i yenilenir."""
    photos = list(await db.scalars(select(Photo).where(Photo.user_id == user.id)))
    if not photos:
        return
    ids = [p.id for p in photos]
    exifs: dict[uuid.UUID, PhotoExif] = {e.photo_id: e for e in await db.scalars(
        select(PhotoExif).where(PhotoExif.photo_id.in_(ids)))}
    for p in photos:
        set_search_text(p, user, exifs.get(p.id))


def escape_like(term: str) -> str:
    return term.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")


def score(words: list[str], *, title: str | None, tags: list, ai_tags: list[dict], owner: tuple[str, str],
          place: str | None) -> int:
    """Kelime başına puan: başlık/etiket 3, YZ etiketi, fotoğrafçı ya da yer 2, diğer alanlar (açıklama, ekipman) 1."""
    title_n = normalize(title)
    tags_n = " ".join(normalize(t) for t in tags or [])
    ai_n = " ".join(normalize(f"{t.get('tr', '')} {t.get('en', '')}") for t in ai_tags)
    owner_n = normalize(" ".join(owner))
    place_n = normalize(place)
    total = 0
    for w in words:
        if w in title_n or w in tags_n:
            total += 3
        elif w in ai_n or w in owner_n or w in place_n:
            total += 2
        else:
            total += 1
    return total
