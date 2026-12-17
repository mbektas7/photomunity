"""Haftalık özet: içerik seçimi, boşsa gönderilmez, haftada bir kez, tercih kapalı, abonelikten çıkma, yönetici önizlemesi."""
import uuid
from datetime import timedelta

import pytest
from sqlalchemy import select, update

import app.services.digest as digest
from app.core.database import SessionLocal
from app.core.security import utcnow
from app.models import (
    Comment, Community, CommunityEvent, CommunityMember, CommunityRole, Contest, User, WeeklyTheme,
)
from tests.test_admin import make_admin
from tests.test_api import register
from tests.test_search import make_photo

pytestmark = pytest.mark.asyncio


@pytest.fixture
def outbox(monkeypatch):
    sent = []

    async def capture(to, template, locale, link=None, code=None, params=None, headers=None):
        sent.append({"to": to, "template": template, "locale": locale, "link": link, "params": params, "headers": headers})

    monkeypatch.setattr(digest, "send_template", capture)
    return sent


async def verify(*usernames):
    async with SessionLocal() as db:
        await db.execute(update(User).where(User.username.in_(usernames)).values(email_verified=True))
        await db.commit()


async def uid(username) -> uuid.UUID:
    async with SessionLocal() as db:
        return await db.scalar(select(User.id).where(User.username == username))


async def setup_world(client):
    """dijest: fotoğrafları beğenilmiş/yorumlanmış, takipçi kazanmış, toplulukta etkinlik ve yarışma var."""
    me, _ = await register(client, "dijest")
    fan, _ = await register(client, "hayran")
    await register(client, "usta")
    await register(client, "bos")
    await verify("dijest", "hayran", "usta", "bos")
    await client.post("/users/dijest/follow", headers=fan)
    await client.post("/users/usta/follow", headers=me)
    top = await make_photo("dijest", title="Yayla sisi", likes_from=("hayran", "usta"))
    await make_photo("dijest", title="Öteki", likes_from=("hayran",))
    popular = await make_photo("usta", title="Usta işi", age_hours=30, likes_from=("hayran",))
    await make_photo("usta", title="Beğenisiz")
    now = utcnow()
    async with SessionLocal() as db:
        me_id, fan_id = await uid("dijest"), await uid("hayran")
        db.add(Comment(photo_id=uuid.UUID(top), user_id=fan_id, body="Harika"))
        com = Community(slug="karadeniz", name="Karadeniz Foto", owner_id=fan_id)
        db.add(com)
        await db.flush()
        db.add(CommunityMember(community_id=com.id, user_id=me_id, role=CommunityRole.member))
        db.add(CommunityEvent(community_id=com.id, title="Foto yürüyüşü", starts_at=now + timedelta(days=3),
                              location_name="Uzungöl"))
        db.add(CommunityEvent(community_id=com.id, title="Uzak etkinlik", starts_at=now + timedelta(days=20),
                              location_name="X"))
        db.add(Contest(community_id=com.id, title="Sonbahar", description="d", judging_mode="public",
                       submission_deadline=now + timedelta(days=2), voting_end=now + timedelta(days=5),
                       results_at=now + timedelta(days=6), published_at=now - timedelta(days=3), results=[]))
        db.add(WeeklyTheme(number=1, title_tr="Uzun pozlama", title_en="Long exposure",
                           starts_at=now - timedelta(days=1), ends_at=now + timedelta(days=6)))
        await db.commit()
    return me, fan, top, popular


async def test_content_selection(client):
    _, _, top, popular = await setup_world(client)
    async with SessionLocal() as db:
        user = await db.scalar(select(User).where(User.username == "dijest"))
        data = await digest.build_digest(db, user)
    assert data["stats"] == {"likes": 3, "comments": 1, "followers": 1}
    assert data["top_photo"]["id"] == top and data["top_photo"]["likes"] == 2
    assert data["top_photo"]["url"].endswith(f"/tr/p/{top}") and data["top_photo"]["thumb"].endswith("thumb.webp")
    assert data["theme"]["title"] == "Uzun pozlama"
    assert [e["title"] for e in data["events"]] == ["Foto yürüyüşü"]
    assert [c["title"] for c in data["contests"]] == ["Sonbahar"]
    assert [p["id"] for p in data["popular"]] == [popular] and data["popular"][0]["username"] == "usta"
    assert data["meaningful"] is True


async def test_send_skip_empty_idempotent_and_preference(client, outbox):
    me, _, _, _ = await setup_world(client)
    await register(client, "dogrulanmamis")  # e-posta doğrulanmamış: gönderilmez
    now = utcnow()
    sent = await digest.run_weekly_digest(now)
    to = sorted(m["to"] for m in outbox)
    # bos: gösterilecek bir şey yok (tema tek başına yetmez); hayran: takip ettiği dijest'in beğenili karesi var
    assert "bos@example.com" not in to and "dogrulanmamis@example.com" not in to
    assert "dijest@example.com" in to and sent == len(outbox)
    mail = next(m for m in outbox if m["to"] == "dijest@example.com")
    assert mail["template"] == "weekly_digest" and mail["locale"] == "tr"
    assert "/tr/unsubscribe?token=" in mail["link"] and mail["headers"]["List-Unsubscribe"] == f"<{mail['link']}>"

    # Aynı hafta yeniden çalışırsa kimseye ikinci kez gitmez
    outbox.clear()
    assert await digest.run_weekly_digest(now + timedelta(hours=1)) == 0 and outbox == []
    async with SessionLocal() as db:
        assert (await db.scalar(select(User).where(User.username == "dijest"))).last_digest_week == digest.iso_week(now)

    # Tercih kapalıysa sonraki hafta da gitmez
    r = await client.patch("/me/notification-settings", headers=me, json={"email": {"weekly_digest": False}})
    assert r.json()["email"]["weekly_digest"] is False
    await digest.run_weekly_digest(now + timedelta(days=7))
    assert "dijest@example.com" not in [m["to"] for m in outbox]


async def test_one_click_header_when_api_url_set(client, outbox, monkeypatch):
    from app.core.config import get_settings

    monkeypatch.setattr(get_settings(), "api_public_url", "https://api.example.com/api/v1")
    await setup_world(client)
    await digest.run_weekly_digest(utcnow())
    h = next(m for m in outbox if m["to"] == "dijest@example.com")["headers"]
    assert h["List-Unsubscribe"].startswith("<https://api.example.com/api/v1/email/unsubscribe/one-click?token=")
    assert h["List-Unsubscribe-Post"] == "List-Unsubscribe=One-Click"


async def test_unsubscribe_token(client):
    me, _ = await register(client, "cikan")
    token = digest.unsubscribe_token(await uid("cikan"))
    assert (await client.get("/me/notification-settings", headers=me)).json()["email"]["weekly_digest"] is True
    assert (await client.post("/email/unsubscribe", json={"token": token})).status_code == 204
    assert (await client.get("/me/notification-settings", headers=me)).json()["email"]["weekly_digest"] is False
    assert (await client.post("/email/unsubscribe", json={"token": token})).status_code == 204  # tekrar sorun değil
    for bad in ("bozuk", token[:-3] + "abc"):
        r = await client.post("/email/unsubscribe", json={"token": bad})
        assert r.status_code == 400 and r.json()["error"]["code"] == "invalid_link"
    # Başka türden belirteç (ör. oturum) kabul edilmez
    from app.core.security import create_access_token

    r = await client.post("/email/unsubscribe", json={"token": create_access_token(await uid("cikan"))})
    assert r.status_code == 400
    # Tek tık (RFC 8058)
    await client.patch("/me/notification-settings", headers=me, json={"email": {"weekly_digest": True}})
    r = await client.post("/email/unsubscribe/one-click", params={"token": token}, content=b"List-Unsubscribe=One-Click")
    assert r.status_code == 204
    assert (await client.get("/me/notification-settings", headers=me)).json()["email"]["weekly_digest"] is False


async def test_admin_preview(client, outbox):
    me, _, top, _ = await setup_world(client)
    boss, _ = await register(client, "patron")
    assert (await client.get("/admin/digest/preview", params={"username": "dijest"}, headers=me)).status_code == 403
    await make_admin("patron")
    r = await client.get("/admin/digest/preview", params={"username": "dijest"}, headers=boss)
    assert r.status_code == 200 and r.headers["content-type"].startswith("text/html")
    assert "Yayla sisi" in r.text and f"photos/{top}/thumb.webp" in r.text and "Uzun pozlama" in r.text
    assert "Foto yürüyüşü" in r.text and "Sonbahar" in r.text and "/tr/unsubscribe?token=" in r.text
    assert outbox == []  # önizleme gönderilmez
    async with SessionLocal() as db:
        assert (await db.scalar(select(User).where(User.username == "dijest"))).last_digest_week is None
    empty = await client.get("/admin/digest/preview", params={"username": "bos"}, headers=boss)
    assert empty.status_code == 200 and "gönderilmez" in empty.text
    assert (await client.get("/admin/digest/preview", params={"username": "yokboyle"}, headers=boss)).status_code == 404
