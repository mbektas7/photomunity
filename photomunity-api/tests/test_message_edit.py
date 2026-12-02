"""Mesaj düzenleme: birebir ve grup, yalnız gönderen, 15 dk sınırı, küfür, 'düzenlendi' bilgisi."""
from datetime import timedelta

import pytest

import app.api.v1.messaging as messaging
from tests.test_api import register

pytestmark = pytest.mark.asyncio


async def test_edit_direct_and_group(client, monkeypatch):
    a, _ = await register(client, "duzenleyen")
    b, _ = await register(client, "okuyan2")
    cid = (await client.post("/conversations", headers=a, json={"username": "okuyan2", "body": "merhba"})).json()["id"]
    await client.post(f"/conversations/{cid}/accept", headers=b)
    mid = (await client.get(f"/conversations/{cid}/messages", headers=a)).json()["items"][0]["id"]
    theirs = (await client.post(f"/conversations/{cid}/messages", headers=b, json={"body": "selam"})).json()["id"]

    r = await client.patch(f"/conversations/{cid}/messages/{mid}", headers=a, json={"body": "  merhaba  "})
    assert r.status_code == 200 and r.json()["body"] == "merhaba" and r.json()["edited_at"]
    seen = next(m for m in (await client.get(f"/conversations/{cid}/messages", headers=b)).json()["items"] if m["id"] == mid)
    assert seen["body"] == "merhaba" and seen["edited_at"]
    # Aynı metin: düzenleme sayılmaz (edited_at değişmez)
    first = r.json()["edited_at"]
    assert (await client.patch(f"/conversations/{cid}/messages/{mid}", headers=a, json={"body": "merhaba"})).json()["edited_at"][:26] == first[:26]
    # Başkasının mesajı, boş metin, küfür
    assert (await client.patch(f"/conversations/{cid}/messages/{theirs}", headers=a, json={"body": "x"})).json()["error"]["code"] == "cannot_edit_message"
    assert (await client.patch(f"/conversations/{cid}/messages/{mid}", headers=a, json={"body": "  "})).json()["error"]["code"] == "empty_message"
    assert (await client.patch(f"/conversations/{cid}/messages/{mid}", headers=a, json={"body": "siktir"})).json()["error"]["code"] == "message_profanity"
    # Süre sınırı
    real = messaging.utcnow
    monkeypatch.setattr(messaging, "utcnow", lambda: real() + timedelta(minutes=16))
    assert (await client.patch(f"/conversations/{cid}/messages/{mid}", headers=a, json={"body": "geç"})).json()["error"]["code"] == "edit_window_passed"
    monkeypatch.setattr(messaging, "utcnow", real)
    # Silinmiş mesaj düzenlenemez
    await client.post(f"/conversations/{cid}/messages/delete", headers=a, json={"ids": [mid]})
    assert (await client.patch(f"/conversations/{cid}/messages/{mid}", headers=a, json={"body": "x"})).status_code == 404

    # Grup
    gid = (await client.post("/groups", headers=a, json={"name": "Düzenleme", "member_usernames": ["okuyan2"]})).json()["id"]
    await client.post(f"/groups/{gid}/accept", headers=b)
    gm = (await client.post(f"/groups/{gid}/messages", headers=b, json={"body": "yazim hatasi"})).json()["id"]
    r = await client.patch(f"/groups/{gid}/messages/{gm}", headers=b, json={"body": "yazım hatası"})
    assert r.status_code == 200 and r.json()["edited_at"] and r.json()["body"] == "yazım hatası"
    assert (await client.patch(f"/groups/{gid}/messages/{gm}", headers=a, json={"body": "x"})).json()["error"]["code"] == "cannot_edit_message"
    items = (await client.get(f"/groups/{gid}/messages", headers=a)).json()["items"]
    system = next(m for m in items if m["kind"] == "system")
    assert (await client.patch(f"/groups/{gid}/messages/{system['id']}", headers=a, json={"body": "x"})).status_code == 403
