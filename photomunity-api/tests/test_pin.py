"""Mesaj sabitleme: birebir ve grup, izinler, sistem mesajları, gerçek zamanlı olaylar, silinince otomatik kaldırma."""
import pytest

from app.services.realtime import hub
from tests.test_api import register

pytestmark = pytest.mark.asyncio


@pytest.fixture
def events(monkeypatch):
    captured: list[tuple[set[str], dict]] = []

    async def fake_publish(user_ids, event):
        captured.append(({str(u) for u in user_ids}, event))

    monkeypatch.setattr(hub, "publish", fake_publish)
    return captured


def of_type(events, kind):
    return [(users, e) for users, e in events if e["type"] == kind]


async def test_direct_pin_flow(client, events):
    a, ra = await register(client, "sabitleyen")
    b, rb = await register(client, "karsi")
    c, _ = await register(client, "yabanci")
    aid, bid = ra["user"]["id"], rb["user"]["id"]
    cid = (await client.post("/conversations", headers=a, json={"username": "karsi", "body": "ilk"})).json()["id"]
    first = (await client.get(f"/conversations/{cid}/messages", headers=a)).json()["items"][0]["id"]

    # Kabul edilmemiş sohbette sabitlenemez
    r = await client.put(f"/conversations/{cid}/pin", headers=a, json={"message_id": first})
    assert r.status_code == 409 and r.json()["error"]["code"] == "cannot_pin_message"
    await client.post(f"/conversations/{cid}/accept", headers=b)
    second = (await client.post(f"/conversations/{cid}/messages", headers=b, json={"body": "ikinci"})).json()["id"]

    # Başkası 404
    assert (await client.put(f"/conversations/{cid}/pin", headers=c, json={"message_id": first})).status_code == 404
    # Başka sohbetin mesajı 404
    other_cid = (await client.post("/conversations", headers=c, json={"username": "karsi", "body": "x"})).json()["id"]
    other_mid = (await client.get(f"/conversations/{other_cid}/messages", headers=c)).json()["items"][0]["id"]
    assert (await client.put(f"/conversations/{cid}/pin", headers=a, json={"message_id": other_mid})).status_code == 404

    events.clear()
    r = await client.put(f"/conversations/{cid}/pin", headers=a, json={"message_id": first})
    assert r.status_code == 200, r.text
    pinned = r.json()["pinned"]
    assert pinned["message"]["id"] == first and pinned["pinned_by"]["id"] == aid and pinned["pinned_at"]
    # Gerçek zamanlı: sistem mesajı + pinned olayı iki tarafa
    [(users, ev)] = of_type(events, "pinned")
    assert users == {aid, bid} and ev["conversation_id"] == cid and ev["pinned"]["message"]["id"] == first
    [(users, ev)] = of_type(events, "message")
    sysmsg = ev["message"]
    assert users == {aid, bid} and sysmsg["kind"] == "system" and sysmsg["system"]["code"] == "pinned"
    assert sysmsg["system"]["actor"]["id"] == aid and sysmsg["system"]["message_id"] == first
    # Sistem mesajı mesaj listesinde; karşı tarafta okunmamış sayılmaz
    items = (await client.get(f"/conversations/{cid}/messages", headers=b)).json()["items"]
    assert items[-1]["kind"] == "system" and items[-1]["system"]["code"] == "pinned"
    conv_b = (await client.get(f"/conversations/{cid}", headers=b)).json()
    assert conv_b["pinned"]["message"]["id"] == first and conv_b["unread"] == 0

    # Aynı mesajı tekrar sabitlemek değişiklik yapmaz
    events.clear()
    assert (await client.put(f"/conversations/{cid}/pin", headers=a, json={"message_id": first})).json()["pinned"]["message"]["id"] == first
    assert events == []

    # Karşı taraf da sabitleyebilir; yenisi eskisinin yerini alır
    r = await client.put(f"/conversations/{cid}/pin", headers=b, json={"message_id": second})
    assert r.json()["pinned"]["message"]["id"] == second and r.json()["pinned"]["pinned_by"]["id"] == bid

    # Sistem mesajı sabitlenemez
    sys_id = items[-1]["id"]
    r = await client.put(f"/conversations/{cid}/pin", headers=a, json={"message_id": sys_id})
    assert r.status_code == 409 and r.json()["error"]["code"] == "cannot_pin_message"

    # Liste uç noktası
    [listed] = [x for x in (await client.get("/conversations", headers=a)).json() if x["id"] == cid]
    assert listed["pinned"]["message"]["id"] == second

    # Kaldır
    events.clear()
    r = await client.delete(f"/conversations/{cid}/pin", headers=a)
    assert r.status_code == 200 and r.json()["pinned"] is None
    [(users, ev)] = of_type(events, "pinned")
    assert users == {aid, bid} and ev["pinned"] is None
    [(_, ev)] = of_type(events, "message")
    assert ev["message"]["system"]["code"] == "unpinned" and ev["message"]["system"]["message_id"] == second
    # Boşken kaldırmak değişiklik yapmaz
    events.clear()
    assert (await client.delete(f"/conversations/{cid}/pin", headers=a)).json()["pinned"] is None
    assert events == []


async def test_direct_pin_edit_and_auto_unpin(client, events):
    a, ra = await register(client, "yazan9")
    b, rb = await register(client, "okur9")
    cid = (await client.post("/conversations", headers=a, json={"username": "okur9", "body": "yanlis"})).json()["id"]
    await client.post(f"/conversations/{cid}/accept", headers=b)
    mid = (await client.get(f"/conversations/{cid}/messages", headers=a)).json()["items"][0]["id"]
    await client.put(f"/conversations/{cid}/pin", headers=b, json={"message_id": mid})

    events.clear()
    await client.patch(f"/conversations/{cid}/messages/{mid}", headers=a, json={"body": "doğru"})
    pinned = (await client.get(f"/conversations/{cid}", headers=b)).json()["pinned"]
    assert pinned["message"]["body"] == "doğru" and pinned["message"]["edited_at"]
    [(_, ev)] = of_type(events, "pinned")
    assert ev["pinned"]["message"]["body"] == "doğru"

    # Herkesten silinince sabitleme kalkar
    events.clear()
    await client.post(f"/conversations/{cid}/messages/delete", headers=a, json={"ids": [mid]})
    assert (await client.get(f"/conversations/{cid}", headers=b)).json()["pinned"] is None
    [(users, ev)] = of_type(events, "pinned")
    assert users == {ra["user"]["id"], rb["user"]["id"]} and ev["pinned"] is None
    # Silinmiş mesaj sabitlenemez
    assert (await client.put(f"/conversations/{cid}/pin", headers=b, json={"message_id": mid})).status_code == 404


async def test_group_pin_flow(client, events):
    admin, ra = await register(client, "grupyonetici")
    member, rm = await register(client, "grupuye")
    late, rl = await register(client, "gecgelen")
    gid = (await client.post("/groups", headers=admin, json={"name": "Sabit", "member_usernames": ["grupuye", "gecgelen"]})).json()["id"]
    await client.post(f"/groups/{gid}/accept", headers=member)
    mid = (await client.post(f"/groups/{gid}/messages", headers=member, json={"body": "toplantı cuma"})).json()["id"]

    # Üye (yönetici değil) 403, davetli 404
    r = await client.put(f"/groups/{gid}/pin", headers=member, json={"message_id": mid})
    assert r.status_code == 403 and r.json()["error"]["code"] == "not_group_admin"
    assert (await client.delete(f"/groups/{gid}/pin", headers=member)).status_code == 403
    assert (await client.put(f"/groups/{gid}/pin", headers=late, json={"message_id": mid})).status_code == 404

    events.clear()
    r = await client.put(f"/groups/{gid}/pin", headers=admin, json={"message_id": mid})
    assert r.status_code == 200, r.text
    assert r.json()["pinned"]["message"]["id"] == mid and r.json()["pinned"]["pinned_by"]["id"] == ra["user"]["id"]
    active = {ra["user"]["id"], rm["user"]["id"]}
    [(users, ev)] = of_type(events, "group_pinned")
    assert users == active and ev["group_id"] == gid and ev["pinned"]["message"]["id"] == mid
    [(users, ev)] = of_type(events, "group_message")
    assert users == active and ev["message"]["system"]["code"] == "pinned"
    assert ev["message"]["system"]["message_id"] == mid and ev["message"]["system"]["actor"]["id"] == ra["user"]["id"]

    # Üye görür (tekil + liste); davetli görmez
    assert (await client.get(f"/groups/{gid}", headers=member)).json()["pinned"]["message"]["id"] == mid
    [listed] = [g for g in (await client.get("/groups", headers=member)).json() if g["id"] == gid]
    assert listed["pinned"]["message"]["body"] == "toplantı cuma"
    assert (await client.get(f"/groups/{gid}", headers=late)).json()["pinned"] is None
    [inv] = (await client.get("/groups/invites", headers=late)).json()
    assert inv["pinned"] is None
    # Katılmadan önceki mesaj sonradan katılana gösterilmez
    await client.post(f"/groups/{gid}/accept", headers=late)
    assert (await client.get(f"/groups/{gid}", headers=late)).json()["pinned"] is None

    # Sistem mesajı sabitlenemez
    sys_id = next(m["id"] for m in (await client.get(f"/groups/{gid}/messages", headers=admin)).json()["items"] if m["kind"] == "system")
    r = await client.put(f"/groups/{gid}/pin", headers=admin, json={"message_id": sys_id})
    assert r.status_code == 409 and r.json()["error"]["code"] == "cannot_pin_message"

    # Yeni mesaj sabitlenince geç katılan da görür; olayda doğru değeri alır
    new = (await client.post(f"/groups/{gid}/messages", headers=member, json={"body": "yeni"})).json()["id"]
    events.clear()
    await client.put(f"/groups/{gid}/pin", headers=admin, json={"message_id": new})
    [(users, ev)] = of_type(events, "group_pinned")
    assert rl["user"]["id"] in users and ev["pinned"]["message"]["id"] == new
    # Düzenleme yansır
    await client.patch(f"/groups/{gid}/messages/{new}", headers=member, json={"body": "yeni (güncel)"})
    assert (await client.get(f"/groups/{gid}", headers=late)).json()["pinned"]["message"]["body"] == "yeni (güncel)"

    # Herkesten silinince kalkar
    events.clear()
    await client.post(f"/groups/{gid}/messages/delete", headers=member, json={"ids": [new]})
    assert (await client.get(f"/groups/{gid}", headers=admin)).json()["pinned"] is None
    [(users, ev)] = of_type(events, "group_pinned")
    assert ev["pinned"] is None and users == active | {rl["user"]["id"]}

    # Kaldır
    await client.put(f"/groups/{gid}/pin", headers=admin, json={"message_id": mid})
    events.clear()
    r = await client.delete(f"/groups/{gid}/pin", headers=admin)
    assert r.status_code == 200 and r.json()["pinned"] is None
    [(_, ev)] = of_type(events, "group_pinned")
    assert ev["pinned"] is None
    [(_, ev)] = of_type(events, "group_message")
    assert ev["message"]["system"]["code"] == "unpinned" and ev["message"]["system"]["message_id"] == mid
