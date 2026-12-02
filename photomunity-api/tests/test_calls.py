"""Görüntülü/sesli aramalar: yapılandırma, LiveKit token'ı, izinler, meşgul, durum geçişleri, zaman aşımı, push yönlendirme."""
import uuid
from datetime import timedelta

import jwt
import pytest

import app.services.calls as calls_svc
from app.core.config import get_settings
from app.core.security import utcnow
from app.services import apns, notifications as notif_svc, push
from app.services.realtime import hub
from tests.test_api import register
from tests.test_phase1_complete import notifications

pytestmark = pytest.mark.asyncio
SECRET = "test-livekit-secret-0123456789abcdef"


class FakeFcm:
    def __init__(self):
        self.sent, self.data = [], []

    async def send(self, token, title, body, data, sound="default"):
        self.sent.append((token, body, data))
        return True

    async def send_data(self, token, data, ttl_seconds=30):
        self.data.append((token, data))
        return token != "android-dead-token-xyz"


class FakeApns:
    def __init__(self):
        self.sent = []

    async def send_voip(self, token, payload, expires_in=30):
        self.sent.append((token, payload))
        return True


@pytest.fixture
def env(monkeypatch):
    s = get_settings()
    monkeypatch.setattr(s, "livekit_url", "wss://rtc.example.com")
    monkeypatch.setattr(s, "livekit_api_key", "APIkey123")
    monkeypatch.setattr(s, "livekit_api_secret", SECRET)
    events, rooms = [], []

    async def publish(users, event):
        events.append(({str(u) for u in users}, event))

    async def delete_room(room):
        rooms.append(room)

    fcm, voip = FakeFcm(), FakeApns()
    monkeypatch.setattr(hub, "publish", publish)
    monkeypatch.setattr(calls_svc, "delete_room", delete_room)
    monkeypatch.setattr(push, "get_fcm", lambda: fcm)
    monkeypatch.setattr(notif_svc, "get_fcm", lambda: fcm)
    monkeypatch.setattr(apns, "get_apns", lambda: voip)
    return {"events": events, "rooms": rooms, "fcm": fcm, "apns": voip}


async def pair(client, a_name="arayan", b_name="aranan", accept=True):
    a, ab = await register(client, a_name)
    b, bb = await register(client, b_name)
    conv = (await client.post("/conversations", headers=a, json={"username": b_name, "body": "selam"})).json()
    if accept:
        await client.post(f"/conversations/{conv['id']}/accept", headers=b)
    return a, b, conv["id"], ab["user"], bb["user"]


def call_events(env):
    return [(users, e["call"]) for users, e in env["events"] if e["type"] == "call"]


def message_events(env):
    return [(users, e["message"]) for users, e in env["events"] if e["type"] == "message" and e["message"]["kind"] == "system"]


async def test_config_disabled_and_enabled(client, monkeypatch):
    a, b, cid, _, _ = await pair(client)
    s = get_settings()
    monkeypatch.setattr(s, "livekit_url", "")
    assert (await client.get("/calls/config", headers=a)).json() == {"enabled": False, "url": None}
    r = await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})
    assert r.status_code == 503 and r.json()["error"]["code"] == "calls_unavailable"
    en = await client.post("/calls", headers={**a, "Accept-Language": "en"}, json={"conversation_id": cid, "kind": "video"})
    assert en.json()["error"]["message"] == "Video and voice calls are currently unavailable."

    monkeypatch.setattr(s, "livekit_url", "wss://rtc.example.com")
    monkeypatch.setattr(s, "livekit_api_key", "k")
    monkeypatch.setattr(s, "livekit_api_secret", "s")
    assert (await client.get("/calls/config", headers=a)).json() == {"enabled": True, "url": "wss://rtc.example.com"}
    assert (await client.get("/calls/config")).status_code == 401


async def test_start_accept_end_flow(client, env, monkeypatch):
    a, b, cid, ua, ub = await pair(client)
    r = await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})
    assert r.status_code == 201, r.text
    call = r.json()
    assert call["status"] == "ringing" and call["kind"] == "video" and call["conversation_id"] == cid
    assert call["caller"]["username"] == "arayan" and call["callee"]["username"] == "aranan"
    assert call["url"] == "wss://rtc.example.com" and call["answered_at"] is None and call["duration_sec"] is None
    claims = jwt.decode(call["token"], SECRET, algorithms=["HS256"])
    assert claims["iss"] == "APIkey123" and claims["sub"] == ua["id"] and claims["name"] == "Arayan"
    assert claims["video"] == {"room": call["id"], "roomJoin": True, "canPublish": True, "canSubscribe": True}
    assert claims["exp"] - claims["nbf"] == 7200

    # Realtime: iki tarafa da "ringing", token'sız
    [(users, ev)] = call_events(env)
    assert users == {ua["id"], ub["id"]} and ev["status"] == "ringing" and ev["token"] is None

    # Aranan GET: çalarken token yok; arayan GET: token var; başkası 404
    assert (await client.get(f"/calls/{call['id']}", headers=b)).json()["token"] is None
    assert (await client.get(f"/calls/{call['id']}", headers=a)).json()["token"]
    c, _ = await register(client, "yabanci")
    assert (await client.get(f"/calls/{call['id']}", headers=c)).status_code == 404
    assert (await client.post(f"/calls/{call['id']}/accept", headers=c)).status_code == 404

    active = (await client.get("/calls/active", headers=b)).json()
    assert active["id"] == call["id"] and active["status"] == "ringing"
    assert (await client.get("/calls/active", headers=c)).json() is None

    # Yalnız aranan kabul eder
    assert (await client.post(f"/calls/{call['id']}/accept", headers=a)).status_code == 403
    acc = (await client.post(f"/calls/{call['id']}/accept", headers=b)).json()
    assert acc["status"] == "ongoing" and acc["answered_at"]
    assert jwt.decode(acc["token"], SECRET, algorithms=["HS256"])["sub"] == ub["id"]
    again = await client.post(f"/calls/{call['id']}/accept", headers=b)
    assert again.status_code == 409 and again.json()["error"]["code"] == "call_not_ringing"
    assert (await client.post(f"/calls/{call['id']}/decline", headers=b)).json()["error"]["code"] == "call_not_ringing"
    assert call_events(env)[-1][1]["status"] == "ongoing"
    # Kabul: aranan kişinin diğer Android cihazlarına call_ended (bu testte Android token'ı yok → gönderim yok)
    assert env["rooms"] == []

    # 75 sn sonra kapatılır → ended, süre
    real = utcnow()
    monkeypatch.setattr(calls_svc, "utcnow", lambda: real + timedelta(seconds=75))
    end = (await client.post(f"/calls/{call['id']}/end", headers=a)).json()
    assert end["status"] == "ended" and end["token"] is None and 74 <= end["duration_sec"] <= 76
    assert env["rooms"] == [call["id"]]
    assert (await client.post(f"/calls/{call['id']}/end", headers=b)).json()["status"] == "ended"  # etkisiz
    assert env["rooms"] == [call["id"]]
    assert (await client.get("/calls/active", headers=a)).json() is None

    # Sohbette arama geçmişi
    [(users, msg)] = message_events(env)
    assert users == {ua["id"], ub["id"]}
    assert msg["kind"] == "system" and msg["sender_id"] == ua["id"]
    assert msg["system"]["code"] == "call" and msg["system"]["actor"]["username"] == "arayan"
    assert msg["system"]["call"]["kind"] == "video" and msg["system"]["call"]["status"] == "completed"
    assert 74 <= msg["system"]["call"]["duration_sec"] <= 76
    convs = (await client.get("/conversations", headers=b)).json()
    assert convs[0]["last_message"]["system"]["call"]["status"] == "completed"
    assert convs[0]["unread"] == 0
    assert (await client.get("/conversations", headers=a)).json()[0]["unread"] == 0
    items = (await client.get(f"/conversations/{cid}/messages", headers=a)).json()["items"]
    assert [m["kind"] for m in items] == ["text", "system"]
    # Sistem mesajı silinemez
    assert (await client.post(f"/conversations/{cid}/messages/delete", headers=a, json={"ids": [msg["id"]]})).status_code == 403


async def test_decline_and_cancel(client, env):
    a, b, cid, ua, ub = await pair(client)
    call = (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "audio"})).json()
    assert (await client.post(f"/calls/{call['id']}/decline", headers=a)).status_code == 403
    dec = (await client.post(f"/calls/{call['id']}/decline", headers=b)).json()
    assert dec["status"] == "declined" and dec["ended_at"] and dec["duration_sec"] is None and dec["token"] is None
    assert message_events(env)[-1][1]["system"]["call"] == {"kind": "audio", "status": "declined", "duration_sec": None}
    assert env["rooms"] == [call["id"]]

    call2 = (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})).json()
    can = (await client.post(f"/calls/{call2['id']}/end", headers=a)).json()
    assert can["status"] == "cancelled" and can["duration_sec"] is None
    assert message_events(env)[-1][1]["system"]["call"]["status"] == "cancelled"
    assert (await client.get("/conversations", headers=b)).json()[0]["unread"] == 1  # iptal edilen arama aranana görünür
    assert (await client.post(f"/calls/{call2['id']}/accept", headers=b)).json()["error"]["code"] == "call_not_ringing"

    # Aranan çalarken "end" derse reddetmiş olur
    call3 = (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})).json()
    assert (await client.post(f"/calls/{call3['id']}/end", headers=b)).json()["status"] == "declined"
    assert [e[1]["status"] for e in call_events(env)] == ["ringing", "declined", "ringing", "cancelled", "ringing", "declined"]


async def test_permissions(client, env):
    a, b, cid, ua, ub = await pair(client)
    # İstek kabul edilmemiş sohbet
    c, _ = await register(client, "yeni.kisi")
    req = (await client.post("/conversations", headers=c, json={"username": "aranan", "body": "merhaba"})).json()
    r = await client.post("/calls", headers=c, json={"conversation_id": req["id"], "kind": "video"})
    assert r.status_code == 403 and r.json()["error"]["code"] == "cannot_message"
    # Katılımcı olmadığı sohbet / olmayan sohbet
    assert (await client.post("/calls", headers=c, json={"conversation_id": cid, "kind": "video"})).status_code == 404
    assert (await client.post("/calls", headers=a, json={"conversation_id": str(uuid.uuid4()), "kind": "video"})).status_code == 404
    assert (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "fax"})).status_code == 422

    # call_permission
    me = (await client.get("/me", headers=b)).json()
    assert me["call_permission"] == "everyone"
    assert (await client.patch("/me", headers=b, json={"call_permission": "nobody"})).json()["call_permission"] == "nobody"
    assert (await client.patch("/me", headers=b, json={"call_permission": "bogus"})).status_code == 422
    r = await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})
    assert r.status_code == 403 and r.json()["error"]["code"] == "calls_not_allowed"
    await client.patch("/me", headers=b, json={"call_permission": "following"})
    assert (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})).json()["error"]["code"] == "calls_not_allowed"
    await client.post("/users/aranan/follow", headers=a)  # ters yön yetmez
    assert (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})).status_code == 403
    await client.post("/users/arayan/follow", headers=b)
    call = (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"}))
    assert call.status_code == 201
    await client.post(f"/calls/{call.json()['id']}/end", headers=a)

    # Engel (iki yönde de)
    await client.post("/users/arayan/block", headers=b)
    r = await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})
    assert r.status_code == 403 and r.json()["error"]["code"] == "cannot_message"


async def test_busy(client, env):
    a, b, cid, ua, ub = await pair(client)
    c, _ = await register(client, "ucuncu")
    conv_ca = (await client.post("/conversations", headers=c, json={"username": "arayan", "body": "selam"})).json()["id"]
    await client.post(f"/conversations/{conv_ca}/accept", headers=a)
    conv_cb = (await client.post("/conversations", headers=c, json={"username": "aranan", "body": "selam"})).json()["id"]
    await client.post(f"/conversations/{conv_cb}/accept", headers=b)

    call = (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})).json()
    r = await client.post("/calls", headers=c, json={"conversation_id": conv_cb, "kind": "audio"})
    assert r.status_code == 409 and r.json()["error"]["code"] == "callee_busy"
    r = await client.post("/calls", headers=a, json={"conversation_id": conv_ca, "kind": "audio"})
    assert r.status_code == 409 and r.json()["error"]["code"] == "caller_busy"
    r = await client.post("/calls", headers=b, json={"conversation_id": cid, "kind": "audio"})
    assert r.json()["error"]["code"] == "caller_busy"  # aranan da (çalan arama yüzünden) meşgul
    await client.post(f"/calls/{call['id']}/accept", headers=b)
    assert (await client.post("/calls", headers=c, json={"conversation_id": conv_ca, "kind": "audio"})).json()["error"]["code"] == "callee_busy"
    await client.post(f"/calls/{call['id']}/end", headers=b)
    assert (await client.post("/calls", headers=c, json={"conversation_id": conv_ca, "kind": "audio"})).status_code == 201


async def test_ring_timeout_missed(client, env, monkeypatch):
    a, b, cid, ua, ub = await pair(client)
    await client.post("/devices", headers=b, json={"token": "android-token-123456", "platform": "android"})
    call = (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "audio"})).json()
    real = utcnow()
    monkeypatch.setattr(calls_svc, "utcnow", lambda: real + timedelta(seconds=30))
    assert (await client.get(f"/calls/{call['id']}", headers=b)).json()["status"] == "ringing"

    monkeypatch.setattr(calls_svc, "utcnow", lambda: real + timedelta(seconds=41))
    got = (await client.get(f"/calls/{call['id']}", headers=a)).json()
    assert got["status"] == "missed" and got["token"] is None and got["ended_at"]
    assert (await client.get(f"/calls/{call['id']}", headers=b)).json()["status"] == "missed"
    assert (await client.post(f"/calls/{call['id']}/accept", headers=b)).json()["error"]["code"] == "call_not_ringing"
    # Yan etkiler yalnız bir kez
    assert [e[1]["status"] for e in call_events(env)] == ["ringing", "missed"]
    assert env["rooms"] == [call["id"]]
    [(_, msg)] = message_events(env)
    assert msg["system"]["call"] == {"kind": "audio", "status": "missed", "duration_sec": None}
    assert (await client.get("/conversations", headers=b)).json()[0]["unread"] == 2  # "selam" + cevapsız arama

    n = [i for i in (await notifications(client, b))["items"] if i["type"] == "call_missed"]
    assert len(n) == 1 and n[0]["text"] == "Arayan seni sesli aradı (cevapsız arama)."
    assert n[0]["data"] == {"conversation_id": cid, "call_id": call["id"], "kind": "audio"}
    en = (await client.get("/notifications", headers={**b, "Accept-Language": "en"})).json()["items"]
    assert en[0]["text"] == "Missed voice call from Arayan."
    # Normal push (FCM bildirimi) + Android'e call_ended (veri)
    assert [d for _, _, d in env["fcm"].sent if d["type"] == "call_missed"][0]["call_id"] == call["id"]
    assert ("android-token-123456", {"type": "call_ended", "call_id": call["id"]}) in env["fcm"].data
    assert "call_missed" in (await client.get("/me/notification-settings", headers=b)).json()["push"]


async def test_worker_tick_expires(client, env, monkeypatch):
    a, b, cid, ua, ub = await pair(client)
    call = (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})).json()
    assert await calls_svc.expire_tick() == 0
    real = utcnow()
    monkeypatch.setattr(calls_svc, "utcnow", lambda: real + timedelta(seconds=45))
    assert await calls_svc.expire_tick() == 1
    assert await calls_svc.expire_tick() == 0
    assert (await client.get(f"/calls/{call['id']}", headers=a)).json()["status"] == "missed"
    assert [e[1]["status"] for e in call_events(env)] == ["ringing", "missed"]
    n = [i for i in (await notifications(client, b))["items"] if i["type"] == "call_missed"]
    assert len(n) == 1 and n[0]["text"] == "Arayan seni görüntülü aradı (cevapsız arama)."


async def test_push_routing(client, env):
    a, b, cid, ua, ub = await pair(client)
    await client.patch("/me", headers=a, json={"display_name": "Ayşe Yılmaz"})
    for token, platform in (("ios-fcm-token-123", "ios"), ("voip-token-123456", "ios_voip"),
                            ("android-token-123456", "android"), ("android-dead-token-xyz", "android")):
        assert (await client.post("/devices", headers=b, json={"token": token, "platform": platform})).status_code == 204

    call = (await client.post("/calls", headers=a, json={"conversation_id": cid, "kind": "video"})).json()
    [(tok, payload)] = env["apns"].sent
    assert tok == "voip-token-123456"
    assert payload == {"aps": {}, "call_id": call["id"], "caller_name": "Ayşe Yılmaz", "caller_username": "arayan",
                       "caller_avatar": None, "kind": "video", "conversation_id": cid, "id": call["id"],
                       "nameCaller": "Ayşe Yılmaz", "handle": "arayan", "isVideo": True}
    assert {t for t, _ in env["fcm"].data} == {"android-token-123456", "android-dead-token-xyz"}
    data = env["fcm"].data[0][1]
    assert data == {"type": "call_incoming", "call_id": call["id"], "caller_name": "Ayşe Yılmaz", "caller_username": "arayan",
                    "caller_avatar": "", "kind": "video", "conversation_id": cid}
    assert env["fcm"].sent == []  # gelen arama için normal bildirim yok

    # Kabul: Android'e call_ended; geçersiz Android token'ı silinmişti
    await client.post(f"/calls/{call['id']}/accept", headers=b)
    assert env["fcm"].data[-1] == ("android-token-123456", {"type": "call_ended", "call_id": call["id"]})
    assert len(env["apns"].sent) == 1  # bitişte VoIP kullanılmaz
    await client.post(f"/calls/{call['id']}/end", headers=b)

    # Normal push'lar (mesaj) VoIP token'ına gitmez
    await client.post(f"/conversations/{cid}/messages", headers=a, json={"body": "naber"})
    tokens = {t for t, _, d in env["fcm"].sent if d["type"] == "new_message"}
    assert tokens == {"ios-fcm-token-123", "android-token-123456"}


async def test_apns_client_and_delete_room(monkeypatch):
    import httpx
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric import ec

    key = ec.generate_private_key(ec.SECP256R1())
    pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    seen = []

    def handler(request: httpx.Request):
        seen.append(request)
        if request.url.path.endswith("/dead"):
            return httpx.Response(410, json={"reason": "Unregistered"})
        if "DeleteRoom" in request.url.path:
            return httpx.Response(200, json={})
        return httpx.Response(200)

    real_client = httpx.AsyncClient
    monkeypatch.setattr(httpx, "AsyncClient", lambda **kw: real_client(transport=httpx.MockTransport(handler),
                                                                      **{k: v for k, v in kw.items() if k != "http2"}))
    client = apns.ApnsClient("KEYID12345", "TEAM123456", "com.example.app", pem.replace("\n", "\\n"), sandbox=True)
    assert await client.send_voip("good", {"aps": {}}) is True
    assert await client.send_voip("dead", {"aps": {}}) is False
    r = seen[0]
    assert str(r.url) == "https://api.sandbox.push.apple.com/3/device/good"
    assert r.headers["apns-topic"] == "com.example.app.voip" and r.headers["apns-push-type"] == "voip"
    assert r.headers["apns-priority"] == "10" and int(r.headers["apns-expiration"]) > 0
    tok = r.headers["authorization"].split(" ", 1)[1]
    assert jwt.get_unverified_header(tok)["kid"] == "KEYID12345"
    assert jwt.decode(tok, key.public_key(), algorithms=["ES256"])["iss"] == "TEAM123456"
    assert client.provider_token() == tok  # önbellekte

    s = get_settings()
    await calls_svc.delete_room("room-1")  # kapalıyken istek yok
    assert len(seen) == 2
    monkeypatch.setattr(s, "livekit_url", "wss://rtc.example.com")
    monkeypatch.setattr(s, "livekit_api_key", "APIkey123")
    monkeypatch.setattr(s, "livekit_api_secret", SECRET)
    await calls_svc.delete_room("room-1")
    req = seen[-1]
    assert str(req.url) == "http://livekit:7880/twirp/livekit.RoomService/DeleteRoom"
    claims = jwt.decode(req.headers["authorization"].split(" ", 1)[1], SECRET, algorithms=["HS256"])
    assert claims["video"]["roomAdmin"] is True and claims["video"]["room"] == "room-1"
