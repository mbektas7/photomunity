"""Grup sohbetleri: oluşturma, davet/kabul/ret, yetkiler, ayrılma ve yönetici devri, mesajlar, okunmamış sayıları."""
import pytest

import app.api.v1.groups as groups_api
from tests.conftest import make_jpeg
from tests.test_api import register
from tests.test_phase1_complete import notifications, upload_photo

pytestmark = pytest.mark.asyncio


async def unread(client, h):
    return (await client.get("/messages/unread-count", headers=h)).json()


async def test_group_invites_permissions_and_visibility(client):
    a, _ = await register(client, "kurucu")
    b, _ = await register(client, "uye.bir")
    c, _ = await register(client, "uye.iki")
    d, _ = await register(client, "engelleyen")
    p, _ = await register(client, "kapali")
    f, _ = await register(client, "kapali.takipci")
    await client.patch("/me", headers=p, json={"is_public": False})
    await client.patch("/me", headers=f, json={"is_public": False})
    await client.post("/users/kurucu/follow", headers=f)  # kapalı ama kurucuyu takip ediyor → davet edilebilir
    await client.post("/users/kurucu/block", headers=d)

    bad = await client.post("/groups", headers=a, json={"name": "   ", "member_usernames": []})
    assert bad.status_code == 422 and bad.json()["error"]["code"] == "invalid_group_name"
    assert (await client.post("/groups", headers=a, json={"name": "siktir grubu"})).json()["error"]["code"] == "group_name_profanity"

    r = await client.post("/groups", headers=a, json={
        "name": "  Gece   Çekimi  ", "member_usernames": ["uye.bir", "@UYE.IKI", "yok.boyle", "engelleyen", "kapali", "kapali.takipci", "kurucu"]})
    assert r.status_code == 201, r.text
    g = r.json()
    gid = g["id"]
    assert g["name"] == "Gece Çekimi" and g["my_role"] == "admin" and g["my_status"] == "active"
    assert g["member_count"] == 1 and g["invited_count"] == 3
    assert {s["username"]: s["code"] for s in g["skipped"]} == {
        "yok.boyle": "not_found", "engelleyen": "cannot_message", "kapali": "cannot_message"}
    assert g["last_message"]["kind"] == "system" and g["last_message"]["system"]["code"] == "created"

    # Davetli: davet listesinde görür, mesajları göremez
    inv = (await client.get("/groups/invites", headers=b)).json()
    assert [i["id"] for i in inv] == [gid] and inv[0]["my_status"] == "invited" and inv[0]["invited_by"]["username"] == "kurucu"
    assert inv[0]["last_message"] is None
    assert (await unread(client, b))["group_invites"] == 1
    n = (await notifications(client, b))["items"][0]
    assert n["type"] == "group_invite" and n["data"]["group_id"] == gid and n["text"] == "Kurucu seni Gece Çekimi grubuna davet etti."
    assert (await client.get(f"/groups/{gid}", headers=b)).json()["my_status"] == "invited"
    assert (await client.get(f"/groups/{gid}/messages", headers=b)).status_code == 404
    assert (await client.get(f"/groups/{gid}/members", headers=b)).status_code == 404
    assert (await client.post(f"/groups/{gid}/messages", headers=b, json={"body": "selam"})).status_code == 404
    assert (await client.get("/groups", headers=b)).json() == []
    assert (await client.get(f"/groups/{gid}", headers=d)).status_code == 404

    early = (await client.post(f"/groups/{gid}/messages", headers=a, json={"body": "Katılmadan önce yazıldı"})).json()
    assert early["group_id"] == gid and early["conversation_id"] is None and early["sender"]["username"] == "kurucu"

    # Kabul: katıldığı andan önceki mesajları görmez, "katıldı" sistem mesajını görür
    joined = (await client.post(f"/groups/{gid}/accept", headers=b)).json()
    assert joined["my_status"] == "active" and joined["member_count"] == 2
    items = (await client.get(f"/groups/{gid}/messages", headers=b)).json()["items"]
    assert [m["kind"] for m in items] == ["system"]
    assert items[0]["system"]["code"] == "joined" and items[0]["system"]["actor"]["username"] == "uye.bir"
    assert (await client.put(f"/groups/{gid}/messages/{early['id']}/reaction", headers=b, json={"emoji": "👍"})).status_code == 404
    assert (await client.post(f"/groups/{gid}/accept", headers=b)).status_code == 200  # tekrar: zararsız
    assert (await client.post(f"/groups/{gid}/accept", headers=d)).json()["error"]["code"] == "no_invite"

    # Ret: satır kalkar
    assert (await client.post(f"/groups/{gid}/decline", headers=c)).status_code == 204
    assert (await client.get("/groups/invites", headers=c)).json() == []
    assert (await client.post(f"/groups/{gid}/decline", headers=c)).status_code == 404

    members = (await client.get(f"/groups/{gid}/members", headers=b)).json()
    assert [(m["user"]["username"], m["role"], m["status"]) for m in members] == [
        ("kurucu", "admin", "active"), ("uye.bir", "member", "active"), ("kapali.takipci", "member", "invited")]

    # Yalnız yöneticiler: davet, yeniden adlandırma, çıkarma, rol
    assert (await client.post(f"/groups/{gid}/invites", headers=b, json={"usernames": ["uye.iki"]})).json()["error"]["code"] == "not_group_admin"
    assert (await client.patch(f"/groups/{gid}", headers=b, json={"name": "Benim"})).status_code == 403
    again = (await client.post(f"/groups/{gid}/invites", headers=a, json={"usernames": ["uye.iki", "uye.bir", "kapali.takipci", "engelleyen"]})).json()
    assert [u["username"] for u in again["invited"]] == ["uye.iki"]
    assert {s["username"]: s["code"] for s in again["skipped"]} == {
        "uye.bir": "already_member", "kapali.takipci": "already_invited", "engelleyen": "cannot_message"}
    c_id = (await client.get("/users/uye.iki")).json()["id"]
    assert (await client.delete(f"/groups/{gid}/invites/{c_id}", headers=a)).status_code == 204
    assert (await client.get("/groups/invites", headers=c)).json() == []

    # Kapasite (davetliler dahil)
    groups_api.MAX_MEMBERS, old = 3, groups_api.MAX_MEMBERS
    try:
        full = await client.post(f"/groups/{gid}/invites", headers=a, json={"usernames": ["uye.iki"]})
        assert full.status_code == 409 and full.json()["error"]["code"] == "group_full"
    finally:
        groups_api.MAX_MEMBERS = old

    renamed = (await client.patch(f"/groups/{gid}", headers=a, json={"name": "Samanyolu Ekibi"})).json()
    assert renamed["name"] == "Samanyolu Ekibi" and renamed["last_message"]["system"]["code"] == "renamed"
    assert renamed["last_message"]["system"]["name"] == "Samanyolu Ekibi"

    b_id = (await client.get("/users/uye.bir")).json()["id"]
    assert (await client.patch(f"/groups/{gid}/members/{b_id}", headers=a, json={"role": "admin"})).json()["role"] == "admin"
    assert (await client.patch(f"/groups/{gid}/members/{b_id}", headers=b, json={"role": "member"})).json()["role"] == "member"
    a_id = (await client.get("/users/kurucu")).json()["id"]
    last = await client.patch(f"/groups/{gid}/members/{a_id}", headers=a, json={"role": "member"})
    assert last.status_code == 409 and last.json()["error"]["code"] == "last_admin"

    # Çıkarma: çıkarılan üye artık göremez
    assert (await client.delete(f"/groups/{gid}/members/{b_id}", headers=b)).status_code == 204  # kendini = ayrıl
    assert (await client.get(f"/groups/{gid}", headers=b)).status_code == 404
    await client.post(f"/groups/{gid}/invites", headers=a, json={"usernames": ["uye.bir"]})
    await client.post(f"/groups/{gid}/accept", headers=b)
    assert (await client.delete(f"/groups/{gid}/members/{b_id}", headers=a)).status_code == 204
    assert (await client.get(f"/groups/{gid}/messages", headers=b)).status_code == 404
    codes = [m["system"]["code"] for m in (await client.get(f"/groups/{gid}/messages", headers=a)).json()["items"] if m["system"]]
    assert codes == ["created", "joined", "renamed", "promoted", "demoted", "left", "joined", "removed"]
    removed = (await client.get(f"/groups/{gid}/messages", headers=a)).json()["items"][-1]["system"]
    assert removed["actor"]["username"] == "kurucu" and removed["target"]["username"] == "uye.bir"


async def test_group_messages_reactions_delete_unread_and_handover(client, fake_storage):
    a, _ = await register(client, "anil")
    b, _ = await register(client, "berk")
    c, _ = await register(client, "cem")
    gid = (await client.post("/groups", headers=a, json={"name": "Astro", "member_usernames": ["berk", "cem"]})).json()["id"]
    for h in (b, c):
        await client.post(f"/groups/{gid}/accept", headers=h)
    assert (await unread(client, b)) == {"inbox": 0, "requests": 0, "groups": 0, "group_invites": 0}

    # Profanity, boş mesaj
    bad = await client.post(f"/groups/{gid}/messages", headers=a, json={"body": "amk"})
    assert bad.status_code == 422 and bad.json()["error"]["code"] == "message_profanity"
    assert (await client.post(f"/groups/{gid}/messages", headers=a, json={"body": " "})).json()["error"]["code"] == "empty_message"

    # Metin, fotoğraf, konum, görsel
    photo = await upload_photo(client, a, fake_storage)
    m1 = (await client.post(f"/groups/{gid}/messages", headers=a, json={"body": "Bu gece Tuz Gölü?"})).json()
    m2 = (await client.post(f"/groups/{gid}/messages", headers=a, json={"photo_id": photo,
                                                                       "location": {"latitude": 38.7, "longitude": 33.4, "name": "Tuz Gölü"}})).json()
    assert m1["kind"] == "text" and m2["kind"] == "photo" and m2["location"]["name"] == "Tuz Gölü"
    data = make_jpeg(1200, 800)
    up = (await client.post("/me/images/upload-url", headers=b, json={"kind": "message", "content_type": "image/jpeg", "size_bytes": len(data)})).json()
    fake_storage[up["fields"]["key"]] = data
    m3 = (await client.post(f"/groups/{gid}/messages", headers=b, json={"image_key": up["fields"]["key"], "reply_to_id": m1["id"]})).json()
    assert m3["kind"] == "image" and m3["image"]["width"] == 1200 and m3["reply_to"]["id"] == m1["id"]
    assert any(k.startswith(f"photos/groups/{gid}/messages/") for k in fake_storage)

    # Okunmamış: b'nin kendi mesajı sayılmaz, okununca sıfırlanır; sistem mesajları sayılmaz
    assert (await unread(client, c))["groups"] == 3
    assert (await unread(client, b))["groups"] == 0  # göndermek okundu sayar
    listed = (await client.get("/groups", headers=c)).json()
    assert listed[0]["id"] == gid and listed[0]["unread"] == 3 and listed[0]["last_message"]["id"] == m3["id"]
    await client.post(f"/groups/{gid}/read", headers=c)
    assert (await unread(client, c))["groups"] == 0
    c_id = (await client.get("/users/cem")).json()["id"]
    read_at = {m["user"]["id"]: m["last_read_at"] for m in (await client.get(f"/groups/{gid}/members", headers=a)).json()}
    assert read_at[c_id] is not None

    # Tepkiler
    r = await client.put(f"/groups/{gid}/messages/{m1['id']}/reaction", headers=b, json={"emoji": "🔭"})
    assert r.json() == [{"user_id": r.json()[0]["user_id"], "emoji": "🔭"}]
    await client.put(f"/groups/{gid}/messages/{m1['id']}/reaction", headers=c, json={"emoji": "❤️"})
    assert len((await client.delete(f"/groups/{gid}/messages/{m1['id']}/reaction", headers=b)).json()) == 1
    items = (await client.get(f"/groups/{gid}/messages", headers=c)).json()["items"]
    assert next(m for m in items if m["id"] == m1["id"])["reactions"][0]["emoji"] == "❤️"
    system_id = next(m["id"] for m in items if m["kind"] == "system")
    assert (await client.put(f"/groups/{gid}/messages/{system_id}/reaction", headers=c, json={"emoji": "👍"})).status_code == 404

    # Herkesten silme: yalnız kendi mesajı; sistem mesajı silinemez
    assert (await client.post(f"/groups/{gid}/messages/delete", headers=b, json={"ids": [m1["id"]]})).json()["error"]["code"] == "cannot_delete_message"
    assert (await client.post(f"/groups/{gid}/messages/delete", headers=a, json={"ids": [system_id]})).status_code == 403
    assert (await client.post(f"/groups/{gid}/messages/delete", headers=a, json={"ids": [m1["id"], m2["id"]]})).status_code == 200
    items = (await client.get(f"/groups/{gid}/messages", headers=c)).json()["items"]
    ids = [m["id"] for m in items]
    assert m1["id"] not in ids and m2["id"] not in ids
    assert next(m for m in items if m["id"] == m3["id"])["reply_to"]["kind"] == "deleted"

    # Şikâyet: üye başkasının grup mesajını bildirebilir; üye olmayan bildiremez
    outsider, _ = await register(client, "disarda")
    assert (await client.post("/reports", headers=c, json={"target_type": "message", "target_id": m3["id"], "reason": "spam"})).status_code == 201
    assert (await client.post("/reports", headers=outsider, json={"target_type": "message", "target_id": m3["id"], "reason": "spam"})).status_code == 404

    # Sessize alma
    assert (await client.patch(f"/groups/{gid}/me", headers=c, json={"muted": True})).json()["muted"] is True

    # Grup fotoğrafı (kırpılmaz)
    data = make_jpeg(1600, 900)
    up = (await client.post("/me/images/upload-url", headers=a, json={"kind": "group", "content_type": "image/jpeg", "size_bytes": len(data)})).json()
    fake_storage[up["fields"]["key"]] = data
    assert (await client.put(f"/groups/{gid}/photo", headers=b, json={"key": up["fields"]["key"]})).status_code == 403
    g = (await client.put(f"/groups/{gid}/photo", headers=a, json={"key": up["fields"]["key"]})).json()
    assert (g["photo"]["width"], g["photo"]["height"]) == (1024, 576) and g["last_message"]["system"]["code"] == "photo_changed"
    g = (await client.delete(f"/groups/{gid}/photo", headers=a)).json()
    assert g["photo"] is None and g["last_message"]["system"]["code"] == "photo_removed"

    # Son yönetici ayrılınca en eski aktif üye yönetici olur; herkes ayrılınca grup silinir
    assert (await client.post(f"/groups/{gid}/leave", headers=a)).status_code == 204
    members = (await client.get(f"/groups/{gid}/members", headers=b)).json()
    assert [(m["user"]["username"], m["role"]) for m in members] == [("berk", "admin"), ("cem", "member")]
    tail = (await client.get(f"/groups/{gid}/messages", headers=b)).json()["items"][-2:]
    assert [m["system"]["code"] for m in tail] == ["left", "promoted"] and tail[1]["system"]["target"]["username"] == "berk"
    await client.post(f"/groups/{gid}/leave", headers=b)
    assert (await client.get(f"/groups/{gid}/members", headers=c)).json()[0]["role"] == "admin"
    await client.post(f"/groups/{gid}/leave", headers=c)
    assert (await client.get(f"/groups/{gid}", headers=c)).status_code == 404
    assert (await client.get("/groups", headers=c)).json() == []
