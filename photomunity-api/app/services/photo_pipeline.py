"""Yüklenen fotoğrafı işler: kalite kontrol -> EXIF -> türevler -> yayın."""
import logging
import uuid
from datetime import timedelta

from sqlalchemy import func, select
from starlette.concurrency import run_in_threadpool

from app.core import database
from app.core.config import get_settings
from app.core.security import utcnow
from app.models import Photo, PhotoExif, PhotoStatus, User
from app.services import storage
from app.services.exif import extract_exif
from app.services.imaging import build_variants
from app.services.moderation import moderate
from app.services.notifications import deliver, notify
from app.services.quality import analyze_image
from app.services.search import set_search_text

log = logging.getLogger("photomunity.pipeline")


STUCK_AFTER = timedelta(minutes=15)  # bu süreden uzun "processing"te kalan kare başarısız sayılır
FAILED_CODE = "processing_failed"


async def _fail(db, photo_id: uuid.UUID) -> PhotoStatus | None:
    """Beklenmeyen hata: kare "işlenemedi" koduyla reddedilir ve sahibine bildirilir (sonsuza dek "processing"te kalmaz).
    Yalnız hâlâ processing durumundaysa değişir; tekrar çağrı bir şey yapmaz."""
    await db.rollback()
    photo = await db.get(Photo, photo_id, populate_existing=True)
    if not photo or photo.status != PhotoStatus.processing:
        return None
    photo.status, photo.rejection_codes = PhotoStatus.rejected, [FAILED_CODE]
    n = await notify(db, user_id=photo.user_id, type="photo_rejected", photo_id=photo.id)
    await db.commit()
    if n:
        await deliver([n.id])
    return photo.status


async def process_photo(photo_id: uuid.UUID) -> PhotoStatus | None:
    async with database.SessionLocal() as db:
        try:
            return await _process(db, photo_id)
        except Exception:
            log.exception("Fotoğraf işlenemedi: %s", photo_id)
            try:
                return await _fail(db, photo_id)
            except Exception:
                log.exception("Başarısız kare işaretlenemedi: %s", photo_id)
                return None


async def fail_stuck_photos(now=None) -> int:
    """Worker cron'u (10 dakikada bir): 15 dakikadan uzun süredir işlenen kareleri başarısız sayar, sahibine bildirir."""
    cutoff = (now or utcnow()) - STUCK_AFTER
    async with database.SessionLocal() as db:
        ids = list(await db.scalars(select(Photo.id).where(
            Photo.status == PhotoStatus.processing, func.coalesce(Photo.processing_at, Photo.created_at) < cutoff).limit(500)))
        n = 0
        for pid in ids:
            if await _fail(db, pid):
                n += 1
        return n


async def _process(db, photo_id: uuid.UUID) -> PhotoStatus | None:
    s = get_settings()
    photo = await db.get(Photo, photo_id)
    if not photo or photo.status != PhotoStatus.processing:
        return None

    try:
        data = await run_in_threadpool(storage.get_object, photo.original_key)
    except Exception:
        log.exception("Orijinal okunamadı: %s", photo.original_key)
        photo.status, photo.rejection_codes = PhotoStatus.rejected, ["storage_missing"]
        await db.commit()
        return photo.status

    report, image = await run_in_threadpool(analyze_image, data, s)
    photo.size_bytes, photo.width, photo.height = report.size_bytes, report.width, report.height
    photo.quality = report.as_dict()

    async def reject(codes: list[str]) -> PhotoStatus:
        photo.status, photo.rejection_codes = PhotoStatus.rejected, codes
        n = await notify(db, user_id=photo.user_id, type="photo_rejected", photo_id=photo.id)
        await db.commit()
        # Reddedilen orijinali tutmanın anlamı yok
        await run_in_threadpool(storage.delete_objects, [photo.original_key])
        if n:
            await deliver([n.id])
        return photo.status

    if not report.passed or image is None:
        return await reject(report.codes)

    exif = await run_in_threadpool(extract_exif, image)
    variants = await run_in_threadpool(build_variants, image)
    verdict = await run_in_threadpool(moderate, variants["feed"].data)
    if not verdict.safe:
        photo.quality = {**photo.quality, "moderation_labels": verdict.labels}
        return await reject(["inappropriate_content"])
    stored = {}
    for name, v in variants.items():
        key = f"photos/{photo.user_id}/{photo.id}/{name}.webp"
        await run_in_threadpool(storage.put_object, key, v.data, "image/webp")
        stored[name] = {"key": key, "width": v.width, "height": v.height}

    exif_row = PhotoExif(photo_id=photo.id, **exif)
    db.add(exif_row)
    photo.variants = stored
    photo.rejection_codes = []
    photo.status = PhotoStatus.published
    photo.published_at = utcnow()
    set_search_text(photo, await db.get(User, photo.user_id), exif_row)
    n = await notify(db, user_id=photo.user_id, type="photo_published", photo_id=photo.id)
    await db.commit()
    if n:
        await deliver([n.id])
    return photo.status
