"""Panelden girilen entegrasyon ayarları: yalnız sahip, şifreli saklama, maskeleme, .env'e dönüş, süreçler arası yenileme."""
import json

import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec
from sqlalchemy import select

from app.core.config import get_settings
from app.core.database import SessionLocal
from app.models import AdminAction, AppSetting
from app.services import app_settings as registry
from app.services import app_settings_check as checks
from tests.test_admin import make_admin
from tests.test_api import register

pytestmark = pytest.mark.asyncio
SECRET = "sk-ant-api03-SECRETVALUE-0123456789abcdWXYZ"


@pytest.fixture(autouse=True)
def _clean_state(monkeypatch):
    monkeypatch.setattr(get_settings(), "admin_owner_username", "patron")
    registry.reset_local_state()
    yield
    registry.reset_local_state()


async def _owner(client):
    boss, body = await register(client, "patron")
    await make_admin("patron")
    return boss


def _item(groups_body: dict, key: str) -> dict:
    return next(i for g in groups_body["groups"] for i in g["items"] if i["key"] == key)


async def test_owner_only(client):
    boss = await _owner(client)
    ayse, _ = await register(client, "ayse")
    assert (await client.get("/admin/settings", headers=ayse)).status_code == 403
    await make_admin("ayse")  # yönetici ama sahip değil
    assert (await client.get("/admin/settings", headers=ayse)).status_code == 403
    assert (await client.put("/admin/settings/giphy_api_key", headers=ayse, json={"value": "x" * 20})).status_code == 403
    assert (await client.delete("/admin/settings/giphy_api_key", headers=ayse)).status_code == 403
    assert (await client.post("/admin/settings/giphy_api_key/test", headers=ayse)).status_code == 403
    r = await client.get("/admin/settings", headers=boss)
    assert r.status_code == 200
    assert [g["key"] for g in r.json()["groups"]] == list(registry.GROUPS)
    # Yalnız güvenli alanlar yönetilir
    keys = {i["key"] for g in r.json()["groups"] for i in g["items"]}
    assert not keys & {"database_url", "redis_url", "jwt_secret", "s3_secret_key", "settings_encryption_key", "livekit_api_secret"}
    # Arayüz menüsü için: sahip bayrağı
    assert (await client.get("/me", headers=boss)).json()["is_admin_owner"] is True
    assert (await client.get("/me", headers=ayse)).json()["is_admin_owner"] is False


async def test_store_encrypted_masked_and_revert(client, monkeypatch):
    boss = await _owner(client)
    resets = []
    monkeypatch.setattr("app.services.ai_tags.reset_client", lambda: resets.append("ai"))
    s = get_settings()
    assert s.anthropic_api_key == ""

    r = await client.put("/admin/settings/anthropic_api_key", headers=boss, json={"value": f"  {SECRET}  "})
    assert r.status_code == 200, r.text
    item = r.json()
    assert item["source"] == "db" and item["is_set"] and item["masked"] == "••••WXYZ"
    assert item["updated_by"] == "patron" and item["updated_at"]
    assert SECRET not in r.text
    # Hemen uygulandı, istemci önbelleği sıfırlandı
    assert s.anthropic_api_key == SECRET and resets == ["ai"]
    # Şifreli saklanır
    async with SessionLocal() as db:
        row = await db.get(AppSetting, "anthropic_api_key")
    assert SECRET not in row.value_encrypted and registry.decrypt(row.value_encrypted) == SECRET

    listing = await client.get("/admin/settings", headers=boss)
    assert SECRET not in listing.text
    assert _item(listing.json(), "anthropic_api_key")["masked"] == "••••WXYZ"

    # Gizli olmayan alan açık görünür, türüne çevrilir
    r = await client.put("/admin/settings/ai_tag_daily_limit", headers=boss, json={"value": "50"})
    assert r.json()["masked"] == "50" and s.ai_tag_daily_limit == 50
    r = await client.put("/admin/settings/apns_use_sandbox", headers=boss, json={"value": True})
    assert r.json()["masked"] == "true" and s.apns_use_sandbox is True

    # Silince .env değerine döner
    r = await client.delete("/admin/settings/anthropic_api_key", headers=boss)
    assert r.json()["source"] == "none" and r.json()["masked"] is None
    assert s.anthropic_api_key == "" and resets == ["ai", "ai"]
    r = await client.delete("/admin/settings/ai_tag_daily_limit", headers=boss)
    assert r.json()["source"] == "env" and s.ai_tag_daily_limit == registry.env_value("ai_tag_daily_limit")

    # İşlem kaydı: değer yazılmaz
    log = (await client.get("/admin/log?kind=settings", headers=boss)).json()
    actions = [(i["action"], i["target_id"]) for i in log["items"]]
    assert ("setting_update", "anthropic_api_key") in actions and ("setting_revert", "anthropic_api_key") in actions
    async with SessionLocal() as db:
        for a in await db.scalars(select(AdminAction)):
            assert SECRET not in f"{a.target_label} {a.note} {a.target_id}"


async def test_db_value_wins_over_env(client, monkeypatch):
    boss = await _owner(client)
    s = get_settings()
    monkeypatch.setitem(registry._env_snapshot, "giphy_api_key", "env-giphy-key-123456")
    monkeypatch.setattr(s, "giphy_api_key", "env-giphy-key-123456")
    assert _item((await client.get("/admin/settings", headers=boss)).json(), "giphy_api_key")["source"] == "env"
    await client.put("/admin/settings/giphy_api_key", headers=boss, json={"value": "db-giphy-key-abcdefgh"})
    assert s.giphy_api_key == "db-giphy-key-abcdefgh"
    r = await client.delete("/admin/settings/giphy_api_key", headers=boss)
    assert r.json()["source"] == "env" and r.json()["masked"] == "••••3456"
    assert s.giphy_api_key == "env-giphy-key-123456"


async def test_validation(client):
    boss = await _owner(client)

    async def put(key, value):
        return await client.put(f"/admin/settings/{key}", headers=boss, json={"value": value})

    async def code(key, value):
        r = await put(key, value)
        assert r.status_code == 422, (key, r.text)
        return r.json()["error"]["code"]

    assert await code("giphy_api_key", "   ") == "setting_empty"
    assert await code("ai_tag_daily_limit", "abc") == "setting_invalid_type"
    assert await code("ai_tag_daily_limit", -1) == "setting_out_of_range"
    assert await code("ai_tag_daily_limit", True) == "setting_invalid_type"
    assert await code("moderation_min_confidence", "120") == "setting_out_of_range"
    assert await code("moderation_provider", "openai") == "setting_invalid_choice"
    assert await code("apns_use_sandbox", "maybe") == "setting_invalid_type"
    assert await code("stripe_secret_key", "pk_live_123") == "setting_invalid_format"
    assert await code("email_from", "not an address") == "setting_invalid_format"
    assert await code("giphy_api_key", "x" * 501) == "setting_too_long"
    assert await code("fcm_service_account_json", "{not json") == "setting_invalid_json"
    assert await code("fcm_service_account_json", json.dumps({"type": "user"})) == "setting_invalid_service_account"
    assert await code("apns_private_key", "hello") == "setting_invalid_pem"
    assert await code("apns_private_key", "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----") == "setting_invalid_pem"
    assert (await put("database_url", "postgresql://x")).status_code == 404

    # Geçerli çok satırlı değerler
    pem = ec.generate_private_key(ec.SECP256R1()).private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    r = await put("apns_private_key", pem.replace("\n", "\\n"))  # .env tarzı tek satır da kabul
    assert r.status_code == 200 and r.json()["masked"] == "••••••••"
    assert get_settings().apns_private_key.startswith("-----BEGIN PRIVATE KEY-----\n")
    sa = {"type": "service_account", "project_id": "photomunity-test", "client_email": "x@y.iam.gserviceaccount.com",
          "private_key": "-----BEGIN PRIVATE KEY-----\n...", "token_uri": "https://oauth2.googleapis.com/token"}
    r = await put("fcm_service_account_json", json.dumps(sa, indent=2))
    assert r.status_code == 200 and r.json()["masked"] == "photomunity-test ••••"
    assert (await put("email_from", "Photomunity <no-reply@photomunity.com>")).status_code == 200


async def test_refresh_from_another_process(client, monkeypatch):
    """Başka süreçte yapılan değişiklik: satır doğrudan yazılır, bu süreç yoklamada (load) uygular."""
    await _owner(client)
    s = get_settings()
    resets = []
    monkeypatch.setattr("app.services.push.reset", lambda: resets.append("fcm"))
    monkeypatch.setattr("app.services.apns.reset", lambda: resets.append("apns"))
    async with SessionLocal() as db:
        db.add(AppSetting(key="resend_api_key", value_encrypted=registry.encrypt("re_from_other_process_1234")))
        db.add(AppSetting(key="apns_topic", value_encrypted=registry.encrypt("app.photomunity.photomunity")))
        await db.commit()
    assert await registry.load() == {"resend_api_key", "apns_topic"}
    assert s.resend_api_key == "re_from_other_process_1234" and resets == ["apns"]
    assert await registry.load() == set()  # değişiklik yoksa hafif kontrolde kalır

    # Süreç belleği sıfırlanıp yeniden yüklense de aynı sonuç (yeni başlayan worker gibi)
    registry.reset_local_state()
    assert s.resend_api_key == ""
    await registry.load(force=True)
    assert s.resend_api_key == "re_from_other_process_1234"

    # Başka süreç silerse buradaki değer .env'e döner
    async with SessionLocal() as db:
        await db.delete(await db.get(AppSetting, "resend_api_key"))
        await db.commit()
    assert "resend_api_key" in await registry.load()
    assert s.resend_api_key == ""


async def test_unreadable_after_key_change(client, monkeypatch):
    boss = await _owner(client)
    s = get_settings()
    await client.put("/admin/settings/turnstile_secret", headers=boss, json={"value": "0x4AAAAAAA-secret-turnstile"})
    assert s.turnstile_secret == "0x4AAAAAAA-secret-turnstile"
    monkeypatch.setattr(s, "settings_encryption_key", "")
    monkeypatch.setattr(s, "jwt_secret", "a-completely-different-jwt-secret-value-0000")
    await registry.load(force=True)
    assert s.turnstile_secret == ""  # .env değerine döndü
    # JWT_SECRET değişince oturumlar da düşer; yeniden giriş
    r = await client.post("/auth/login", json={"email": "patron@example.com", "password": "Sifre1234!"})
    boss = {"Authorization": f"Bearer {r.json()['tokens']['access_token']}"}
    item = _item((await client.get("/admin/settings", headers=boss)).json(), "turnstile_secret")
    assert item["source"] == "unreadable" and item["masked"] is None
    # Yeniden girince yeni anahtarla saklanır
    await client.put("/admin/settings/turnstile_secret", headers=boss, json={"value": "0x4AAAAAAA-new-secret"})
    item = _item((await client.get("/admin/settings", headers=boss)).json(), "turnstile_secret")
    assert item["source"] == "db" and s.turnstile_secret == "0x4AAAAAAA-new-secret"


async def test_explicit_encryption_key(monkeypatch):
    from cryptography.fernet import Fernet

    s = get_settings()
    monkeypatch.setattr(s, "settings_encryption_key", Fernet.generate_key().decode())
    token = registry.encrypt("value")
    assert registry.decrypt(token) == "value"
    monkeypatch.setattr(s, "jwt_secret", "changed-jwt-secret-does-not-matter-now-000")
    assert registry.decrypt(token) == "value"  # JWT_SECRET değişse de okunur
    monkeypatch.setattr(s, "settings_encryption_key", "any passphrase works too")
    assert registry.decrypt(token) is None


class _FakeModels:
    def __init__(self, outcome):
        self.outcome = outcome
        self.asked = None

    async def retrieve(self, model):
        self.asked = model
        if isinstance(self.outcome, Exception):
            raise self.outcome
        return type("M", (), {"id": model, "display_name": "Claude Test"})()


async def test_test_endpoint(client, monkeypatch):
    import anthropic
    import httpx

    boss = await _owner(client)
    # Ayarlanmamış
    r = await client.post("/admin/settings/anthropic_api_key/test", headers=boss)
    assert r.json() == {"ok": False, "code": "not_configured", "message": ""}
    # Test edilemeyen alan
    assert (await client.post("/admin/settings/ai_tag_model/test", headers=boss)).status_code == 404

    await client.put("/admin/settings/anthropic_api_key", headers=boss, json={"value": SECRET})
    fake = _FakeModels(None)
    created = {}

    class FakeClient:
        def __init__(self, api_key, **kw):
            created["key"] = api_key
            self.models = fake

        async def close(self):
            pass

    monkeypatch.setattr(anthropic, "AsyncAnthropic", FakeClient)
    r = await client.post("/admin/settings/anthropic_api_key/test", headers=boss)
    assert r.json() == {"ok": True, "code": "ok", "message": "Claude Test"}
    assert created["key"] == SECRET and fake.asked == get_settings().ai_tag_model

    req = httpx.Request("GET", "https://api.anthropic.com/v1/models/x")
    fake.outcome = anthropic.AuthenticationError(f"bad key {SECRET}", response=httpx.Response(401, request=req), body=None)
    r = await client.post("/admin/settings/anthropic_api_key/test", headers=boss)
    assert r.json()["code"] == "auth_failed" and SECRET not in r.text
    fake.outcome = anthropic.NotFoundError("nope", response=httpx.Response(404, request=req), body=None)
    assert (await client.post("/admin/settings/anthropic_api_key/test", headers=boss)).json()["code"] == "model_not_found"

    # Beklenmeyen istisna: metni (gizli değer içerebilir) dönmez
    async def boom():
        raise RuntimeError(f"leaked {SECRET}")

    monkeypatch.setitem(checks.CHECKS, "anthropic_api_key", boom)
    r = await client.post("/admin/settings/anthropic_api_key/test", headers=boss)
    assert r.json() == {"ok": False, "code": "failed", "message": "RuntimeError"}

    # Resend testi sahibin e-postasına gider
    sent = {}

    async def fake_resend(to):
        sent["to"] = to
        return {"ok": True, "code": "ok", "message": to}

    monkeypatch.setitem(checks.CHECKS, "resend_api_key", fake_resend)
    await client.post("/admin/settings/resend_api_key/test", headers=boss)
    assert sent["to"] == "patron@example.com"


async def test_turnstile_and_stripe_checks(monkeypatch):
    import httpx

    s = get_settings()
    real = httpx.AsyncClient

    def client_with(handler):
        return lambda **kw: real(transport=httpx.MockTransport(handler), **{k: v for k, v in kw.items() if k != "http2"})

    monkeypatch.setattr(s, "turnstile_secret", "0x-secret")
    monkeypatch.setattr(checks.httpx, "AsyncClient", client_with(
        lambda req: httpx.Response(200, json={"success": False, "error-codes": ["invalid-input-response"]})))
    assert (await checks.run_check("turnstile_secret", "a@b.c"))["ok"] is True
    monkeypatch.setattr(checks.httpx, "AsyncClient", client_with(
        lambda req: httpx.Response(200, json={"success": False, "error-codes": ["invalid-input-secret"]})))
    assert (await checks.run_check("turnstile_secret", "a@b.c"))["code"] == "auth_failed"

    monkeypatch.setattr(s, "stripe_secret_key", "sk_test_123")
    monkeypatch.setattr(checks.httpx, "AsyncClient", client_with(lambda req: httpx.Response(200, json={"livemode": False})))
    assert await checks.run_check("stripe_secret_key", "a@b.c") == {"ok": True, "code": "ok", "message": "test"}
    monkeypatch.setattr(checks.httpx, "AsyncClient", client_with(lambda req: httpx.Response(401, json={})))
    assert (await checks.run_check("stripe_secret_key", "a@b.c"))["code"] == "auth_failed"
