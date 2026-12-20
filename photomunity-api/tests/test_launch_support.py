"""App Store hazırlığı: panelden yasal/iletişim bilgisi + /site-info, yeni şikâyet uyarıları (bildirim, push, e-posta özeti),
topluluk/grup/eleştiri/etkinlik şikâyetleri ve yönetim panelinde karar."""
import uuid
from datetime import timedelta

import pytest
from sqlalchemy import select, update

import app.services.report_alerts as report_alerts
from app.core.config import get_settings
from app.core.database import SessionLocal
from app.core.security import utcnow
from app.models import Community, CommunityEvent, Critique, Report, User
from app.services import app_settings as registry
from app.services import email as email_service
from tests.test_admin import make_admin
from tests.test_api import register
from tests.test_phase1_complete import notifications, upload_photo
from tests.test_phase2 import make_community

pytestmark = pytest.mark.asyncio
CRIT = {"composition": 3, "light": 4, "focus": 4, "editing": 2, "good": "Güzel ışık.", "improve": "Ufku düzelt."}


@pytest.fixture(autouse=True)
def _clean_state(monkeypatch):
    monkeypatch.setattr(get_settings(), "admin_owner_username", "patron")
    monkeypatch.setattr("app.api.v1.admin.get_settings", lambda: type("S", (), {"admin_owner_username": "patron"})())
    registry.reset_local_state()
    yield
    registry.reset_local_state()


@pytest.fixture
def outbox(monkeypatch):
    sent = []

    async def capture(to, template, locale, link=None, code=None, params=None, headers=None):
        sent.append({"to": to, "template": template, "locale": locale, "link": link, "params": params})

    monkeypatch.setattr(report_alerts, "send_template", capture)
    return sent


async def _owner(client):
    boss, _ = await register(client, "patron")
    await make_admin("patron")
    return boss


# ------------------------------------------------------------------ 1. yasal ve iletişim
async def test_site_info_from_admin_panel(client):
    r = await client.get("/site-info")
    assert r.status_code == 200 and "max-age=300" in r.headers["cache-control"]
    assert r.json() == {"legal_entity": None, "legal_address": None, "contact_email": None, "support_email": None}

    boss = await _owner(client)
    ayse, _ = await register(client, "ayse")
    assert (await client.put("/admin/settings/contact_email", headers=ayse, json={"value": "a@b.com"})).status_code == 403
    groups = (await client.get("/admin/settings", headers=boss)).json()["groups"]
    legal = next(g for g in groups if g["key"] == "legal")
    assert [i["key"] for i in legal["items"]] == ["legal_entity_name", "legal_address", "contact_email", "support_email"]
    assert not any(i["secret"] for i in legal["items"])

    for bad in ("not-an-email", "a@b", "a b@c.com", "<x@y.com>", "x@y.com, z@w.com"):
        r = await client.put("/admin/settings/contact_email", headers=boss, json={"value": bad})
        assert r.status_code == 422 and r.json()["error"]["code"] == "setting_invalid_format", bad
    assert (await client.put("/admin/settings/support_email", headers=boss, json={"value": "nope"})).status_code == 422

    assert (await client.put("/admin/settings/legal_entity_name", headers=boss, json={"value": "Örnek Yazılım Ltd. Şti."})).status_code == 200
    r = await client.put("/admin/settings/legal_address", headers=boss, json={"value": " Cumhuriyet Cad. 1 \r\n\r\n 61000 Trabzon "})
    assert r.status_code == 200 and r.json()["masked"] == "Cumhuriyet Cad. 1\n61000 Trabzon"
    assert (await client.put("/admin/settings/contact_email", headers=boss, json={"value": "hello@example.com"})).status_code == 200

    # Destek adresi boşsa iletişim adresi kullanılır; yalnız bu dört alan döner (anahtarlar asla)
    info = (await client.get("/site-info")).json()
    assert info == {"legal_entity": "Örnek Yazılım Ltd. Şti.", "legal_address": "Cumhuriyet Cad. 1\n61000 Trabzon",
                    "contact_email": "hello@example.com", "support_email": "hello@example.com"}
    assert (await client.put("/admin/settings/support_email", headers=boss, json={"value": "help@example.com"})).status_code == 200
    assert (await client.get("/site-info")).json()["support_email"] == "help@example.com"

    # E-postaların altında destek adresi
    _, page = email_service.render("password_changed", "tr")
    assert "mailto:help@example.com" in page and "Yardım mı lazım?" in page
    _, page = email_service.render("weekly_digest", "en", "https://x/unsub", params={"stats": {}})
    assert "mailto:help@example.com" in page

    assert (await client.delete("/admin/settings/support_email", headers=boss)).status_code == 200
    assert (await client.get("/site-info")).json()["support_email"] == "hello@example.com"


async def test_email_footer_absent_without_address(client):
    _, page = email_service.render("password_changed", "en")
    assert "mailto:" not in page


# ------------------------------------------------------------------ 3. yeni şikâyet uyarıları
async def test_report_alerts_notify_admins_and_throttled_email(client, fake_storage, outbox, monkeypatch):
    boss = await _owner(client)
    mod, _ = await register(client, "moderator")
    await make_admin("moderator")
    ayse, _ = await register(client, "ayse")
    burak, _ = await register(client, "burak")
    cem, _ = await register(client, "cem")
    photo = await upload_photo(client, ayse, fake_storage, title="Yayla")

    # Push ayarı yalnız yöneticilerde görünür, varsayılan açık
    assert (await client.get("/me/notification-settings", headers=boss)).json()["push"]["report_new"] is True
    assert "report_new" not in (await client.get("/me/notification-settings", headers=burak)).json()["push"]

    assert (await client.post("/reports", headers=burak, json={"target_type": "photo", "target_id": photo, "reason": "spam"})).status_code == 201
    for h in (boss, mod):
        items = [n for n in (await notifications(client, h))["items"] if n["type"] == "report_new"]
        assert len(items) == 1 and items[0]["data"]["target_type"] == "photo" and items[0]["data"]["report_id"]
        assert items[0]["text"] == "Yeni şikâyet: fotoğraf. İncelemek için dokun."
    for h in (ayse, burak):
        assert not [n for n in (await notifications(client, h))["items"] if n["type"] == "report_new"]
    # Yönetici şikâyet ederse kendine bildirim gitmez
    assert (await client.post("/reports", headers=mod, json={"target_type": "photo", "target_id": photo, "reason": "nudity"})).status_code == 201
    assert len([n for n in (await notifications(client, mod))["items"] if n["type"] == "report_new"]) == 1
    assert len([n for n in (await notifications(client, boss))["items"] if n["type"] == "report_new"]) == 2

    # Adres yoksa e-posta yok ve şikâyetler bekler
    now = utcnow()
    assert await report_alerts.send_report_alerts(now) == 0 and outbox == []

    monkeypatch.setattr(get_settings(), "contact_email", "hello@example.com")
    assert await report_alerts.send_report_alerts(now) == 2
    assert len(outbox) == 1 and outbox[0]["to"] == "hello@example.com" and outbox[0]["template"] == "report_alert"
    assert outbox[0]["link"].endswith("/tr/admin/reports")
    subject, page = email_service.render("report_alert", "tr", outbox[0]["link"], params=outbox[0]["params"])
    assert subject == "2 yeni şikâyet incelenmeyi bekliyor" and "2 fotoğraf" in page and "Şikâyetleri incele" in page

    # 10 dakika içinde ikinci e-posta yok; yeni şikâyet bekler ve sonraki özete girer
    assert (await client.post("/reports", headers=cem, json={"target_type": "user", "target_id": (await _uid("ayse")).hex,
                                                             "reason": "harassment"})).status_code == 201
    assert await report_alerts.send_report_alerts(now + timedelta(minutes=9)) == 0 and len(outbox) == 1
    monkeypatch.setattr(get_settings(), "support_email", "help@example.com")
    assert await report_alerts.send_report_alerts(now + timedelta(minutes=10, seconds=1)) == 1
    assert len(outbox) == 2 and outbox[1]["to"] == "help@example.com"
    # Bekleyen kalmadı
    assert await report_alerts.send_report_alerts(now + timedelta(hours=1)) == 0 and len(outbox) == 2


async def _uid(username) -> uuid.UUID:
    async with SessionLocal() as db:
        return await db.scalar(select(User.id).where(User.username == username))


# ------------------------------------------------------------------ 4. yeni şikâyet hedefleri
async def test_report_community_group_critique_event(client, fake_storage, outbox):
    boss = await _owner(client)
    owner, _ = await register(client, "kurucu")
    ali, _ = await register(client, "ali")
    veli, _ = await register(client, "veli")
    slug = await make_community(client, owner)
    async with SessionLocal() as db:
        cid = await db.scalar(select(Community.id).where(Community.slug == slug))

    def rep(h, tt, tid, reason="spam"):
        return client.post("/reports", headers=h, json={"target_type": tt, "target_id": str(tid), "reason": reason})

    # Topluluk: herkes şikâyet edebilir; gizlenmiş topluluk 404; aynı kişi ikinci kez 409
    assert (await rep(ali, "community", cid)).status_code == 201
    assert (await rep(ali, "community", cid)).json()["error"]["code"] == "already_reported"
    assert (await rep(ali, "community", uuid.uuid4())).status_code == 404

    # Etkinlik
    starts = utcnow() + timedelta(days=3)
    r = await client.post(f"/communities/{slug}/events", headers=owner, json={
        "title": "Gece yürüyüşü", "description": "Kötü içerik", "starts_at": starts.isoformat(), "location_name": "Zigana"})
    eid = r.json()["id"]
    assert (await rep(veli, "event", eid, "harassment")).status_code == 201

    # Grup: yalnız üyeler (ve davetliler)
    gid = (await client.post("/groups", headers=owner, json={"name": "Astro", "member_usernames": ["ali"]})).json()["id"]
    assert (await rep(veli, "group", gid)).status_code == 404
    assert (await rep(ali, "group", gid)).status_code == 201

    # Eleştiri: fotoğrafı görebilen başkası; kendi eleştirisi 404
    photo = await upload_photo(client, owner, fake_storage, title="Sis")
    await client.patch(f"/photos/{photo}", headers=owner, json={"critique_requested": True})
    crit = (await client.put(f"/photos/{photo}/critiques", headers=ali, json=CRIT)).json()["id"]
    assert (await rep(ali, "critique", crit)).status_code == 404
    assert (await rep(owner, "critique", crit, "harassment")).status_code == 201

    # Bilinmeyen tür 422
    assert (await rep(ali, "contest", cid)).status_code == 422

    # Yöneticiler her biri için bildirim aldı
    types_ = [n["data"]["target_type"] for n in (await notifications(client, boss))["items"] if n["type"] == "report_new"]
    assert sorted(types_) == ["community", "critique", "event", "group"]

    # Yönetim paneli: içerik, bağlantı ve sorumlu kişi
    groups = {g["target_type"]: g for g in (await client.get("/admin/report-groups", headers=boss)).json()}
    assert groups["community"]["content"]["title"] == "Trabzon Fotoğraf Evi Derneği"
    assert groups["community"]["content"]["link"] == f"/c/{slug}" and groups["community"]["owner"]["username"] == "kurucu"
    assert groups["event"]["content"]["link"] == f"/events/{eid}" and groups["event"]["content"]["body"] == "Kötü içerik"
    assert groups["group"]["content"]["title"] == "Astro" and groups["group"]["content"]["link"] is None
    assert groups["critique"]["content"]["body"] == "Güzel ışık.\n\nUfku düzelt."
    assert groups["critique"]["content"]["link"] == f"/p/{photo}" and groups["critique"]["owner"]["username"] == "ali"
    only = (await client.get("/admin/report-groups?target_type=event", headers=boss)).json()
    assert [g["target_type"] for g in only] == ["event"]

    def resolve(tt, tid, action):
        return client.post("/admin/report-groups/resolve", headers=boss, json={"target_type": tt, "target_id": str(tid), "action": action})

    # Kararlar: eleştiri ve etkinlik silinir, topluluk gizlenir, grup kaldırılamaz (kuran devre dışı bırakılabilir)
    assert (await resolve("critique", crit, "remove_content")).status_code == 204
    assert (await resolve("event", eid, "remove_content")).status_code == 204
    assert (await resolve("group", gid, "remove_content")).json()["error"]["code"] == "cannot_remove"
    assert (await resolve("community", cid, "remove_content")).status_code == 204
    async with SessionLocal() as db:
        assert await db.get(Critique, uuid.UUID(crit)) is None
        assert await db.get(CommunityEvent, uuid.UUID(eid)) is None
        assert (await db.get(Community, cid)).hidden is True
        assert (await db.scalars(select(Report.status).where(Report.target_type.in_(("critique", "event", "community"))))).all() == ["resolved"] * 3
    assert (await client.get(f"/communities/{slug}")).status_code == 404
    assert (await resolve("group", gid, "disable_user")).status_code == 204
    async with SessionLocal() as db:
        assert (await db.scalar(select(User).where(User.username == "kurucu"))).is_active is False
