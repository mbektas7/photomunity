"""Canlı öncesi sağlamlaştırma: hesap ele geçirme, engeller, yarış durumları, refresh token tekrar kullanımı,
fotoğraf işleme hataları, decompression bomb, şikâyet/oy kuralları, hesap silmede sohbet görselleri, FCM token silme."""
import uuid
from datetime import timedelta

import pytest
from httpx import ASGITransport, AsyncClient
from sqlalchemy import select, update
from sqlalchemy.exc import IntegrityError

from app.api.v1 import auth as auth_api
from app.core.config import get_settings
from app.core.database import SessionLocal, insert_ignore
from app.core.security import utcnow
from app.main import app
from app.models import Like, Notification, Photo, PhotoStatus, RefreshSession, User
from app.services import photo_pipeline, quality
from app.services.oauth import OAuthProfile
from app.services.push import token_rejected
from tests.conftest import make_jpeg
from tests.test_api import register, verify_emails
from tests.test_phase1_complete import notifications, upload_photo

pytestmark = pytest.mark.asyncio


def _google(monkeypatch, email="kurban@example.com", verified=True, sub="google-sub-1"):
    monkeypatch.setattr(auth_api, "verify_id_token", lambda provider, token: OAuthProfile(
        sub=sub, email=email, email_verified=verified, name="Kurban", audience=None))


async def _uid(username: str) -> uuid.UUID:
    async with SessionLocal() as db:
        return await db.scalar(select(User.id).where(User.username == username))


# ---------------------------------------------------------------- 1. OAuth ön-ele geçirme
async def test_oauth_link_to_unverified_account_drops_password_and_sessions(client, monkeypatch):
    # Saldırgan kurbanın e-postasıyla şifreli hesap açar (doğrulamaz)
    _, body = await register(client, "saldirgan", email="kurban@example.com")
    attacker_refresh = body["tokens"]["refresh_token"]
    _google(monkeypatch)
    r = await client.post("/auth/oauth/google", json={"id_token": "x"})
    assert r.status_code == 200 and r.json()["user"]["email_verified"] is True
    # Saldırganın şifresi ve oturumu artık işe yaramaz
    login = await client.post("/auth/login", json={"email": "kurban@example.com", "password": "Sifre1234!"})
    assert login.status_code == 401
    assert (await client.post("/auth/refresh", json={"refresh_token": attacker_refresh})).status_code == 401
    # Gerçek sahibin Google oturumu açık
    assert (await client.post("/auth/refresh", json={"refresh_token": r.json()["tokens"]["refresh_token"]})).status_code == 200


async def test_oauth_link_keeps_password_of_verified_account(client, monkeypatch):
    await register(client, "dogru", email="kurban@example.com")
    await verify_emails("dogru")
    _google(monkeypatch)
    assert (await client.post("/auth/oauth/google", json={"id_token": "x"})).status_code == 200
    login = await client.post("/auth/login", json={"email": "kurban@example.com", "password": "Sifre1234!"})
    assert login.status_code == 200


async def test_oauth_double_submit_logs_in(client, monkeypatch):
    """Eşzamanlı ikinci istek benzersizlik hatasına düşerse geri alınıp normal girişle sonuçlanır (500 değil)."""
    _google(monkeypatch, email="yeni@example.com")
    real = auth_api._oauth_sign_in
    calls = []

    async def racy(db, provider, body, profile):
        calls.append(1)
        if len(calls) == 1:
            await real(db, provider, body, profile)  # "diğer istek" kimliği oluşturdu
            raise IntegrityError("INSERT", {}, Exception("duplicate key"))
        return await real(db, provider, body, profile)

    monkeypatch.setattr(auth_api, "_oauth_sign_in", racy)
    r = await client.post("/auth/oauth/google", json={"id_token": "x"})
    assert r.status_code == 200 and r.json()["is_new_user"] is False and len(calls) == 2


# ---------------------------------------------------------------- 2. Engeller
async def test_block_hides_photo_and_prevents_follow_and_like(client, fake_storage):
    a, _ = await register(client, "engelleyen")
    b, _ = await register(client, "engellenen")
    await client.post("/users/engelleyen/follow", headers=b)
    photo = await upload_photo(client, a, fake_storage)
    assert len((await client.get("/feed", headers=b)).json()["items"]) == 1

    assert (await client.post("/users/engellenen/block", headers=a)).status_code == 204
    # Çift engelleme idempotent
    assert (await client.post("/users/engellenen/block", headers=a)).status_code == 204
    for h, target in ((b, "engelleyen"), (a, "engellenen")):
        r = await client.post(f"/users/{target}/follow", headers=h)
        assert r.status_code == 403 and r.json()["error"]["code"] == "blocked"
    assert (await client.get(f"/photos/{photo}", headers=b)).status_code == 404
    assert (await client.post(f"/photos/{photo}/like", headers=b)).status_code == 404
    assert [n["type"] for n in (await notifications(client, a))["items"]].count("photo_liked") == 0

    # Takip engelden önce kurulmuş olsa da akışa girmez
    async with SessionLocal() as db:
        from app.models import Follow

        db.add(Follow(follower_id=await _uid("engellenen"), followee_id=await _uid("engelleyen")))
        await db.commit()
    assert (await client.get("/feed", headers=b)).json()["items"] == []


# ---------------------------------------------------------------- 3. Yarış durumları ve hata yanıtları
async def test_like_twice_is_idempotent(client, fake_storage):
    a, _ = await register(client, "sahip")
    b, _ = await register(client, "begenen")
    photo = await upload_photo(client, a, fake_storage)
    # Diğer istek beğeniyi az önce eklemiş olsun
    async with SessionLocal() as db:
        assert await insert_ignore(db, Like, user_id=await _uid("begenen"), photo_id=uuid.UUID(photo)) is True
        assert await insert_ignore(db, Like, user_id=await _uid("begenen"), photo_id=uuid.UUID(photo)) is False
        await db.commit()
    assert (await client.post(f"/photos/{photo}/like", headers=b)).status_code == 204
    assert (await client.get(f"/photos/{photo}", headers=b)).json()["like_count"] == 1


async def test_integrity_and_unexpected_errors_return_json():
    async def conflict():
        raise IntegrityError("INSERT", {}, Exception("duplicate key"))

    async def boom():
        raise RuntimeError("beklenmeyen")

    app.add_api_route("/__test/conflict", conflict)
    app.add_api_route("/__test/boom", boom)
    try:
        async with AsyncClient(transport=ASGITransport(app=app, raise_app_exceptions=False), base_url="http://test") as c:
            r = await c.get("/__test/conflict", headers={"Accept-Language": "en"})
            assert r.status_code == 409 and r.json()["error"]["code"] == "conflict"
            r = await c.get("/__test/boom")
            assert r.status_code == 500 and r.json()["error"]["code"] == "internal"
            assert r.json()["error"]["message"].startswith("Beklenmeyen")
    finally:
        app.router.routes[:] = [rt for rt in app.router.routes if not getattr(rt, "path", "").startswith("/__test/")]


# ---------------------------------------------------------------- 4. Refresh token tekrar kullanımı
async def test_refresh_reuse_outside_grace_revokes_all(client):
    _, body = await register(client, "oturum")
    old = body["tokens"]["refresh_token"]
    rotated = (await client.post("/auth/refresh", json={"refresh_token": old})).json()["refresh_token"]
    # Pencere içinde: kullanıcı düşmez, yeni bir çift alır; diğer oturumlar açık kalır
    grace = await client.post("/auth/refresh", json={"refresh_token": old})
    assert grace.status_code == 200
    assert (await client.post("/auth/refresh", json={"refresh_token": grace.json()["refresh_token"]})).status_code == 200
    async with SessionLocal() as db:
        await db.execute(update(RefreshSession).where(RefreshSession.rotated_at.is_not(None))
                         .values(rotated_at=utcnow() - timedelta(minutes=2)))
        await db.commit()
    # Pencere dışında: çalınmış sayılır, tüm oturumlar kapanır
    assert (await client.post("/auth/refresh", json={"refresh_token": old})).status_code == 401
    assert (await client.post("/auth/refresh", json={"refresh_token": rotated})).status_code == 401


# ---------------------------------------------------------------- 5. Fotoğraf işleme hataları
async def test_pipeline_exception_marks_photo_failed(client, fake_storage, monkeypatch):
    a, _ = await register(client, "sansiz")

    def explode(image):
        raise RuntimeError("libvips çöktü")

    monkeypatch.setattr(photo_pipeline, "build_variants", explode)
    photo = await upload_photo(client, a, fake_storage)
    r = (await client.get(f"/photos/{photo}", headers=a)).json()
    assert r["status"] == "rejected"
    async with SessionLocal() as db:
        assert (await db.get(Photo, uuid.UUID(photo))).rejection_codes == ["processing_failed"]
    assert [n["type"] for n in (await notifications(client, a))["items"]] == ["photo_rejected"]


async def test_stuck_processing_photos_failed_by_cron(client):
    _, body = await register(client, "bekleyen")
    uid = uuid.UUID(body["user"]["id"])
    async with SessionLocal() as db:
        old, fresh = uuid.uuid4(), uuid.uuid4()
        for pid, at in ((old, utcnow() - timedelta(minutes=20)), (fresh, utcnow() - timedelta(minutes=2))):
            db.add(Photo(id=pid, user_id=uid, original_key=f"originals/{pid}", content_type="image/jpeg",
                         status=PhotoStatus.processing, processing_at=at, tags=[], variants={}, rejection_codes=[], quality={}))
        await db.commit()
    assert await photo_pipeline.fail_stuck_photos() == 1
    assert await photo_pipeline.fail_stuck_photos() == 0  # idempotent
    async with SessionLocal() as db:
        assert (await db.get(Photo, old)).status == PhotoStatus.rejected
        assert (await db.get(Photo, old)).rejection_codes == ["processing_failed"]
        assert (await db.get(Photo, fresh)).status == PhotoStatus.processing
        assert await db.scalar(select(Notification.type).where(Notification.photo_id == old)) == "photo_rejected"


# ---------------------------------------------------------------- 6. Decompression bomb
def test_too_many_pixels_rejected_before_decoding(monkeypatch):
    data = make_jpeg(3000, 2000)
    monkeypatch.setattr(quality, "MAX_PIXELS", 5_000_000)
    report, image = quality.analyze_image(data, get_settings())
    assert image is None and report.codes == ["image_too_large_pixels"]
    # Pillow'un kendi sınırının iki katı aşılırsa açarken hata verir; o da aynı kodla reddedilir
    from PIL import Image

    monkeypatch.setattr(Image, "MAX_IMAGE_PIXELS", 1_000_000)
    report, image = quality.analyze_image(data, get_settings())
    assert image is None and report.codes == ["image_too_large_pixels"]


# ---------------------------------------------------------------- 7. Şikâyetle otomatik gizleme
async def test_auto_hide_counts_only_verified_reporters(client, fake_storage, monkeypatch):
    monkeypatch.setattr(get_settings(), "report_auto_hide_threshold", 2)
    owner, _ = await register(client, "sahibi")
    photo = await upload_photo(client, owner, fake_storage)
    for name in ("sahte1", "sahte2"):
        h, _ = await register(client, name)
        assert (await client.post("/reports", headers=h, json={"target_type": "photo", "target_id": photo,
                                                               "reason": "spam"})).status_code == 201
    assert len((await client.get("/explore")).json()["items"]) == 1  # doğrulanmamış hesaplar gizletemez
    await verify_emails("sahte1", "sahte2")
    h, _ = await register(client, "gercek")
    await verify_emails("gercek")
    await client.post("/reports", headers=h, json={"target_type": "photo", "target_id": photo, "reason": "spam"})
    assert (await client.get("/explore")).json()["items"] == []


# ---------------------------------------------------------------- 9. Şikâyetten hesap kapatma: sorumlu kişi
async def test_disable_user_resolves_critique_author(client, fake_storage):
    owner, _ = await register(client, "fotografci")
    critic, _ = await register(client, "elestirmen")
    admin, _ = await register(client, "yonetici")
    async with SessionLocal() as db:
        await db.execute(update(User).where(User.username == "yonetici").values(is_admin=True))
        await db.commit()
    photo = await upload_photo(client, owner, fake_storage)
    await client.patch(f"/photos/{photo}", headers=owner, json={"critique_requested": True})
    crit = (await client.put(f"/photos/{photo}/critiques", headers=critic, json={
        "composition": 3, "light": 3, "focus": 3, "editing": 3, "good": "Güzel ışık.", "improve": "Ufku düzelt."})).json()["id"]
    assert (await client.post("/reports", headers=owner, json={"target_type": "critique", "target_id": crit,
                                                               "reason": "harassment"})).status_code == 201
    report = (await client.get("/admin/reports", headers=admin)).json()[0]
    r = await client.post(f"/admin/reports/{report['id']}/resolve", headers=admin, json={"action": "disable_user"})
    assert r.status_code == 204
    async with SessionLocal() as db:
        assert (await db.scalar(select(User).where(User.username == "elestirmen"))).is_active is False
        assert (await db.scalar(select(User).where(User.username == "fotografci"))).is_active is True


# ---------------------------------------------------------------- 11. Hesap silme: sohbet görselleri
async def test_account_delete_removes_chat_images(client, fake_storage):
    a, ra = await register(client, "gonderen")
    b, _ = await register(client, "alan")
    cid = (await client.post("/conversations", headers=a, json={"username": "alan", "body": "selam"})).json()["id"]
    await client.post(f"/conversations/{cid}/accept", headers=b)
    gid = (await client.post("/groups", headers=a, json={"name": "Foto", "member_usernames": ["alan"]})).json()["id"]
    await client.post(f"/groups/{gid}/accept", headers=b)
    uid = ra["user"]["id"]
    for url in (f"/conversations/{cid}/messages", f"/groups/{gid}/messages"):
        key = f"uploads/{uid}/{uuid.uuid4()}.jpg"
        fake_storage[key] = make_jpeg(1200, 800)
        assert (await client.post(url, headers=a, json={"image_key": key})).status_code == 201
    chat_keys = [k for k in fake_storage if k.startswith(("photos/messages/", "photos/groups/"))]
    assert len(chat_keys) == 2
    assert (await client.delete("/auth/account", headers=a)).status_code == 204
    assert not [k for k in fake_storage if k in chat_keys]


# ---------------------------------------------------------------- 12. FCM token silme
def test_fcm_token_deleted_only_when_token_invalid():
    assert token_rejected(404, '{"error":{"status":"NOT_FOUND"}}')
    assert token_rejected(400, '{"error":{"details":[{"errorCode":"UNREGISTERED"}]}}')
    assert token_rejected(400, '{"error":{"status":"INVALID_ARGUMENT","message":"The registration token is not a valid FCM registration token"}}')
    assert not token_rejected(400, '{"error":{"status":"INVALID_ARGUMENT","message":"Invalid value at \'message.data[0].value\'"}}')
    assert not token_rejected(500, "internal")
