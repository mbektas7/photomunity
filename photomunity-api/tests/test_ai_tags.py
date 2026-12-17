"""YZ etiketleri: Claude çağrısı taklit edilir. Kayıt, yerelleştirme, gizleme, anahtarsız atlama, günlük sınır, ret."""
import json
import uuid
from datetime import timedelta
from types import SimpleNamespace

import pytest
from sqlalchemy import update

import app.services.ai_tags as ai
from app.core.config import get_settings
from app.core.database import SessionLocal
from app.core.security import utcnow
from app.models import Photo
from tests.test_api import register
from tests.test_search import make_photo, search

pytestmark = pytest.mark.asyncio

TAGS = [{"tr": "Sis", "en": "Fog"}, {"tr": "orman", "en": "forest"}, {"tr": "#sabah", "en": "morning"},
        {"tr": "sis", "en": "fog"}]  # tekrar eden çift ve büyük harf/hashtag temizlenir


class FakeClient:
    def __init__(self, stop_reason="end_turn", payload=None, error=None):
        self.calls = []
        self.stop_reason, self.payload, self.error = stop_reason, payload, error
        self.beta = SimpleNamespace(messages=SimpleNamespace(create=self.create))

    async def create(self, **kwargs):
        self.calls.append(kwargs)
        if self.error:
            raise self.error
        content = [] if self.payload is None else [SimpleNamespace(type="text", text=json.dumps(self.payload))]
        return SimpleNamespace(stop_reason=self.stop_reason, content=content,
                               stop_details=SimpleNamespace(category="bio") if self.stop_reason == "refusal" else None)


@pytest.fixture
def claude(monkeypatch):
    def install(client=None, key="test-key", **settings):
        monkeypatch.setattr(get_settings(), "anthropic_api_key", key)
        for k, v in settings.items():
            monkeypatch.setattr(get_settings(), k, v)
        monkeypatch.setattr(ai, "_client", client)
        return client
    return install


async def photo_row(pid) -> Photo:
    async with SessionLocal() as db:
        return await db.get(Photo, uuid.UUID(pid))


async def with_feed(store, username, **kw):
    pid = await make_photo(username, **kw)
    store[f"photos/{pid}/feed.webp"] = b"RIFF-webp-bytes"
    return pid


async def test_tagging_stores_localizes_and_hides(client, fake_storage, claude):
    owner, _ = await register(client, "sahip")
    other, _ = await register(client, "baska")
    fake = claude(FakeClient(payload={"tags": TAGS}))
    pid = await with_feed(fake_storage, "sahip", title="Kare")

    assert await ai.tag_photo(uuid.UUID(pid)) is True
    p = await photo_row(pid)
    assert p.ai_tags == [{"tr": "sis", "en": "fog"}, {"tr": "orman", "en": "forest"}, {"tr": "sabah", "en": "morning"}]
    assert p.ai_tagged_at and p.ai_tag_attempted_at

    # İstek: model, düşük efor, yapılandırılmış çıktı, sunucu tarafı yedek model, base64 webp görsel; thinking yok
    [call] = fake.calls
    assert call["model"] == "claude-opus-5-5"
    assert call["output_config"]["effort"] == "low" and call["output_config"]["format"]["type"] == "json_schema"
    assert call["betas"] == ["server-side-fallback-2026-07-01"] and call["fallbacks"] == "default"
    assert "thinking" not in call and "tool_choice" not in call
    image = call["messages"][0]["content"][0]
    assert image["source"]["media_type"] == "image/webp" and image["source"]["type"] == "base64"

    # Tekrar etiketlenmez
    assert await ai.tag_photo(uuid.UUID(pid)) is False and len(fake.calls) == 1

    tr = (await client.get(f"/photos/{pid}", headers={"Accept-Language": "tr"})).json()
    en = (await client.get(f"/photos/{pid}", headers={"Accept-Language": "en"})).json()
    assert tr["ai_tags"] == ["sis", "orman", "sabah"] and en["ai_tags"] == ["fog", "forest", "morning"]
    assert ids_of(await search(client, "forest")) == [pid] and ids_of(await search(client, "orman")) == [pid]

    # Kaldırma: yalnız sahibi; iki dilde de gizlenir, aramadan çıkar
    r = await client.delete(f"/photos/{pid}/ai-tags", params={"tag": "fog"}, headers=other)
    assert r.status_code == 403 and r.json()["error"]["code"] == "forbidden"
    r = await client.delete(f"/photos/{pid}/ai-tags", params={"tag": "fog"}, headers={**owner, "Accept-Language": "en"})
    assert r.status_code == 200 and r.json()["ai_tags"] == ["forest", "morning"]
    tr = (await client.get(f"/photos/{pid}", headers={"Accept-Language": "tr"})).json()
    assert tr["ai_tags"] == ["orman", "sabah"]
    assert ids_of(await search(client, "sis")) == [] and ids_of(await search(client, "fog")) == []
    # Türkçe adıyla da kaldırılabilir; olmayan etiket sorun çıkarmaz
    r = await client.delete(f"/photos/{pid}/ai-tags", params={"tag": "Orman"}, headers=owner)
    assert r.json()["ai_tags"] == ["sabah"]
    assert (await client.delete(f"/photos/{pid}/ai-tags", params={"tag": "yok"}, headers=owner)).status_code == 200
    # Kartlarda YZ etiketi yok
    card = (await client.get("/users/sahip/photos")).json()["items"][0]
    assert "ai_tags" not in card


def ids_of(r):
    return [p["id"] for p in r.json()["items"]]


async def test_skipped_without_credentials(client, fake_storage, claude):
    await register(client, "anahtarsiz")
    fake = claude(FakeClient(payload={"tags": TAGS}), key="")
    pid = await with_feed(fake_storage, "anahtarsiz")
    assert await ai.tag_photo(uuid.UUID(pid)) is False
    assert fake.calls == []
    p = await photo_row(pid)
    assert p.ai_tags == [] and p.ai_tagged_at is None and p.ai_tag_attempted_at is None
    async with SessionLocal() as db:
        assert await ai.backfill_batch(db, utcnow()) == []
    assert (await client.get(f"/photos/{pid}")).json()["ai_tags"] == []


async def test_refusal_and_failure(client, fake_storage, claude):
    await register(client, "ret")
    claude(FakeClient(stop_reason="refusal"))
    refused = await with_feed(fake_storage, "ret")
    assert await ai.tag_photo(uuid.UUID(refused)) is False
    p = await photo_row(refused)
    assert p.ai_tags == [] and p.ai_tagged_at is not None  # yeniden denenmez

    claude(FakeClient(error=RuntimeError("boom")))
    failed = await with_feed(fake_storage, "ret")
    assert await ai.tag_photo(uuid.UUID(failed)) is False
    p = await photo_row(failed)
    assert p.ai_tagged_at is None and p.ai_tag_attempted_at is not None

    claude(FakeClient(stop_reason="max_tokens", payload={"tags": TAGS}))
    cut = await with_feed(fake_storage, "ret")
    assert await ai.tag_photo(uuid.UUID(cut)) is False and (await photo_row(cut)).ai_tagged_at is None


async def test_backfill_respects_daily_cap_and_retry_window(client, fake_storage, claude):
    await register(client, "eski")
    fake = claude(FakeClient(payload={"tags": TAGS}), ai_tag_daily_limit=4, ai_tag_backfill_batch=20)
    pids = [await with_feed(fake_storage, "eski", age_hours=i + 1) for i in range(6)]
    now = utcnow()
    async with SessionLocal() as db:
        # biri bugün denendi (sınırdan düşer, 24 saat dolmadan tekrar seçilmez), biri 2 gün önce denendi (seçilebilir)
        await db.execute(update(Photo).where(Photo.id == uuid.UUID(pids[0])).values(ai_tag_attempted_at=now))
        await db.execute(update(Photo).where(Photo.id == uuid.UUID(pids[1])).values(ai_tag_attempted_at=now - timedelta(days=2)))
        await db.commit()
        batch = await ai.backfill_batch(db, now)
    assert len(batch) == 3 and uuid.UUID(pids[0]) not in batch and batch[0] == uuid.UUID(pids[1])

    for pid in pids[1:]:
        await ai.tag_photo(uuid.UUID(pid))
    assert len(fake.calls) == 3  # 1 (önceden) + 3 = günlük sınır 4
    async with SessionLocal() as db:
        assert await ai.backfill_batch(db, now) == []


async def test_haiku_model_skips_fallbacks(client, fake_storage, claude):
    await register(client, "hafif")
    fake = claude(FakeClient(payload={"tags": TAGS}), ai_tag_model="claude-haiku-5-5")
    pid = await with_feed(fake_storage, "hafif")
    assert await ai.tag_photo(uuid.UUID(pid)) is True
    assert "fallbacks" not in fake.calls[0] and "betas" not in fake.calls[0]
