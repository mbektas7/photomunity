"""Yapay zekâ etiketleri (Claude, görsel girdi + yapılandırılmış çıktı).

Kare yayınlanınca worker'da `ai_tag_job` ile çalışır; ayrıca 10 dakikada bir etiketsiz eski kareler küçük
gruplar halinde kuyruğa alınır. ANTHROPIC_API_KEY yoksa sessizce atlanır (bir kez log). Günlük deneme sınırı
AI_TAG_DAILY_LIMIT ile maliyeti sınırlar. Geçici hataları SDK kendisi yeniden dener; kalıcı hatada deneme zamanı
işaretlenir ve kare 24 saat sonra yeniden denenebilir. Model reddederse kare boş etiketle "etiketlendi" sayılır.
"""
import base64
import logging
import uuid
from datetime import datetime, timedelta, timezone

import anthropic
from pydantic import BaseModel, ValidationError
from sqlalchemy import func, or_, select
from starlette.concurrency import run_in_threadpool

from app.core import database
from app.core.config import get_settings
from app.core.security import utcnow
from app.models import Photo, PhotoStatus
from app.services import storage
from app.services.search import normalize, refresh_search_text

log = logging.getLogger("photomunity.ai_tags")

MAX_TAGS = 12
RETRY_AFTER = timedelta(hours=24)
FALLBACK_BETA = "server-side-fallback-2026-07-01"

SYSTEM_PROMPT = (
    "You tag photographs for the search index of a photography community. Look at the photo and return 6 to 12 "
    "concise search tags. Cover, where visible: the main subject, the scene and setting, time of day and light, "
    "weather, the style or genre (for example landscape, portrait, astrophotography, street, macro, wildlife, "
    "architecture), dominant colors, and notable objects. Give every tag as a pair: natural Turkish ('tr') and "
    "English ('en'), each lowercase, one to three words, no hashtags, no punctuation. Do not identify people or "
    "guess names, and do not infer sensitive traits such as ethnicity, religion, health, age or sexuality; describe "
    "people only generically (for example 'person', 'silhouette', 'crowd'). Do not repeat near-duplicate tags."
)

# Yapılandırılmış çıktı şeması (output_config.format)
TAG_SCHEMA = {
    "type": "object",
    "properties": {
        "tags": {
            "type": "array",
            "items": {
                "type": "object",
                "properties": {"tr": {"type": "string"}, "en": {"type": "string"}},
                "required": ["tr", "en"],
                "additionalProperties": False,
            },
        }
    },
    "required": ["tags"],
    "additionalProperties": False,
}


class _Tag(BaseModel):
    tr: str
    en: str


class _TagResult(BaseModel):
    tags: list[_Tag]


_client: anthropic.AsyncAnthropic | None = None
_warned = False


def configured() -> bool:
    return bool(get_settings().anthropic_api_key)


def get_client() -> anthropic.AsyncAnthropic | None:
    global _client, _warned
    s = get_settings()
    if not s.anthropic_api_key:
        if not _warned:
            log.info("ANTHROPIC_API_KEY tanımlı değil; yapay zekâ etiketleri kapalı.")
            _warned = True
        return None
    if _client is None:
        _client = anthropic.AsyncAnthropic(api_key=s.anthropic_api_key, timeout=s.ai_tag_timeout_seconds, max_retries=3)
    return _client


def reset_client() -> None:
    """Anahtar panelden değişince: istemci yeni anahtarla yeniden oluşturulur."""
    global _client, _warned
    _client, _warned = None, False


def clean_tags(raw: list[_Tag]) -> list[dict]:
    out: list[dict] = []
    seen: set[str] = set()
    for t in raw:
        tr = " ".join(t.tr.strip().lower().lstrip("#").split())[:40]
        en = " ".join(t.en.strip().lower().lstrip("#").split())[:40]
        if not tr or not en:
            continue
        key = normalize(en)
        if key in seen:
            continue
        seen.add(key)
        out.append({"tr": tr, "en": en})
        if len(out) == MAX_TAGS:
            break
    return out


class Refused(Exception):
    pass


async def request_tags(client: anthropic.AsyncAnthropic, image: bytes, model: str) -> list[dict]:
    """Claude'dan etiket ister. Reddedilirse Refused, başka sorunlarda anthropic/ValueError hataları yükselir."""
    kwargs = {}
    if not model.startswith("claude-haiku"):  # Haiku'da sunucu tarafı yedek model yok
        kwargs = {"betas": [FALLBACK_BETA], "fallbacks": "default"}
    response = await client.beta.messages.create(
        model=model,
        max_tokens=4000,
        system=SYSTEM_PROMPT,
        output_config={"effort": "low", "format": {"type": "json_schema", "schema": TAG_SCHEMA}},
        messages=[{
            "role": "user",
            "content": [
                {"type": "image", "source": {"type": "base64", "media_type": "image/webp",
                                             "data": base64.standard_b64encode(image).decode("ascii")}},
                {"type": "text", "text": "Tag this photo."},
            ],
        }],
        **kwargs,
    )
    if response.stop_reason == "refusal":
        raise Refused(getattr(getattr(response, "stop_details", None), "category", None))
    if response.stop_reason != "end_turn":
        raise ValueError(f"unexpected stop_reason {response.stop_reason}")
    text = next((b.text for b in response.content if b.type == "text"), None)
    if text is None:
        raise ValueError("no text block")
    try:
        return clean_tags(_TagResult.model_validate_json(text).tags)
    except ValidationError as e:
        raise ValueError("invalid tag json") from e


def _day_start(now: datetime) -> datetime:
    return now.astimezone(timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0)


async def attempts_today(db, now: datetime) -> int:
    return await db.scalar(select(func.count()).select_from(Photo).where(Photo.ai_tag_attempted_at >= _day_start(now))) or 0


async def tag_photo(photo_id: uuid.UUID) -> bool:
    """Tek kareyi etiketler. Etiket kaydedildiyse True."""
    s = get_settings()
    client = get_client()
    if client is None:
        return False
    async with database.SessionLocal() as db:
        photo = await db.get(Photo, photo_id)
        if not photo or photo.status != PhotoStatus.published or photo.ai_tagged_at is not None:
            return False
        feed = (photo.variants or {}).get("feed")
        if not feed:
            return False
        now = utcnow()
        if await attempts_today(db, now) >= s.ai_tag_daily_limit:
            log.info("Günlük YZ etiket sınırı doldu (%s); %s atlandı.", s.ai_tag_daily_limit, photo_id)
            return False
        photo.ai_tag_attempted_at = now
        await db.commit()

        try:
            image = await run_in_threadpool(storage.get_object, feed["key"])
            tags = await request_tags(client, image, s.ai_tag_model)
        except Refused as e:
            log.info("YZ etiketleme reddedildi (%s): %s", e, photo_id)
            tags = []
        except (anthropic.APIError, ValueError, KeyError, OSError):
            log.exception("YZ etiketleme başarısız: %s", photo_id)
            return False
        except Exception:  # depolama vb. — yüklemeyi asla bozmaz
            log.exception("YZ etiketleme beklenmeyen hata: %s", photo_id)
            return False

        await db.refresh(photo)
        photo.ai_tags = tags
        photo.ai_tagged_at = utcnow()
        await refresh_search_text(db, photo)
        await db.commit()
        return bool(tags)


async def backfill_batch(db, now: datetime) -> list[uuid.UUID]:
    """Etiketsiz yayındaki karelerden (yeniler önce) kuyruğa alınacakları seçer; günlük sınır gözetilir."""
    s = get_settings()
    if not configured():
        return []
    room = s.ai_tag_daily_limit - await attempts_today(db, now)
    n = min(s.ai_tag_backfill_batch, room)
    if n <= 0:
        return []
    return list(await db.scalars(
        select(Photo.id).where(Photo.status == PhotoStatus.published, Photo.hidden.is_(False),
                               Photo.ai_tagged_at.is_(None),
                               or_(Photo.ai_tag_attempted_at.is_(None), Photo.ai_tag_attempted_at < now - RETRY_AFTER))
        .order_by(Photo.published_at.desc()).limit(n)))
