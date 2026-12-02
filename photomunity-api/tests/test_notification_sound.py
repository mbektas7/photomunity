"""Bildirim sesi tercihi: ayarlarda saklanır ve FCM isteğine iOS sesi + Android kanalı olarak yansır."""
import pytest

from app.services import push
from tests.test_api import register

pytestmark = pytest.mark.asyncio


async def test_sound_setting_roundtrip(client):
    h, _ = await register(client, "sesci")
    assert (await client.get("/me/notification-settings", headers=h)).json()["sound"] == "default"
    r = await client.patch("/me/notification-settings", headers=h, json={"sound": "shutter"})
    assert r.status_code == 200 and r.json()["sound"] == "shutter"
    # Ses gönderilmeyen PATCH tercihi korur; diğer ayarlar değişebilir
    r = await client.patch("/me/notification-settings", headers=h, json={"push": {"new_follower": False}})
    assert r.json()["sound"] == "shutter" and r.json()["push"]["new_follower"] is False
    assert (await client.patch("/me/notification-settings", headers=h, json={"sound": "bogus"})).status_code == 422


async def test_fcm_payload_uses_sound(monkeypatch):
    sent = []

    class Resp:
        status_code = 200
        text = ""

    async def fake_post(self, url, json=None, headers=None, **kw):
        sent.append(json)
        return Resp()

    async def fake_token(self, client):
        return "t"

    monkeypatch.setattr(push.httpx.AsyncClient, "post", fake_post)
    monkeypatch.setattr(push.FcmClient, "_access_token", fake_token)
    fcm = push.FcmClient({"project_id": "p", "client_email": "x", "private_key": "", "token_uri": "u"})
    await fcm.send("tok", "T", "B", {}, "film")
    await fcm.send("tok", "T", "B", {})
    assert sent[0]["message"]["apns"]["payload"]["aps"]["sound"] == "pm_film.caf"
    assert sent[0]["message"]["android"]["notification"]["channel_id"] == "pm_film"
    assert sent[1]["message"]["apns"]["payload"]["aps"]["sound"] == "default"
    assert push.user_sound({"sound": "shutter"}) == "shutter" and push.user_sound({"sound": "x"}) == "default"
