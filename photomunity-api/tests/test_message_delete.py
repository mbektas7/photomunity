"""Mesajı herkesten silme (tek/toplu) ve küfür engeli."""
import pytest

from tests.test_api import register

pytestmark = pytest.mark.asyncio


async def test_delete_for_everyone_and_profanity(client, fake_storage):
    a, _ = await register(client, "silen")
    b, _ = await register(client, "goren")
    cid = (await client.post("/conversations", headers=a, json={"username": "goren", "body": "merhaba"})).json()["id"]
    await client.post(f"/conversations/{cid}/accept", headers=b)

    # Küfür engeli: istekte ve sohbette
    bad = await client.post(f"/conversations/{cid}/messages", headers=a, json={"body": "siktir git"})
    assert bad.status_code == 422 and bad.json()["error"]["code"] == "message_profanity"
    bad2 = await client.post("/conversations", headers=b, json={"username": "silen", "body": "amk"})
    assert bad2.json()["error"]["code"] == "message_profanity"
    assert (await client.post(f"/conversations/{cid}/messages", headers=a, json={"body": "sıkıntı yok, götürürüm"})).status_code == 201

    ids = []
    for text in ("bir", "iki", "üç"):
        ids.append((await client.post(f"/conversations/{cid}/messages", headers=a, json={"body": text})).json()["id"])
    theirs = (await client.post(f"/conversations/{cid}/messages", headers=b, json={"body": "cevap", "reply_to_id": ids[2]})).json()
    await client.put(f"/conversations/{cid}/messages/{ids[0]}/reaction", headers=b, json={"emoji": "❤️"})

    # Başkasının mesajı silinemez; karışık listede hiçbir şey silinmez
    r = await client.post(f"/conversations/{cid}/messages/delete", headers=a, json={"ids": [ids[0], theirs["id"]]})
    assert r.status_code == 403 and r.json()["error"]["code"] == "cannot_delete_message"

    # Tek mesaj, sonra toplu
    assert (await client.post(f"/conversations/{cid}/messages/delete", headers=a, json={"ids": [ids[1]]})).json() == {"ids": [ids[1]]}
    assert (await client.post(f"/conversations/{cid}/messages/delete", headers=a, json={"ids": [ids[0], ids[2]]})).status_code == 200
    for h in (a, b):
        bodies = [m["body"] for m in (await client.get(f"/conversations/{cid}/messages", headers=h)).json()["items"]]
        assert "bir" not in bodies and "iki" not in bodies and "üç" not in bodies and "cevap" in bodies
        quote = next(m for m in (await client.get(f"/conversations/{cid}/messages", headers=h)).json()["items"]
                     if m["id"] == theirs["id"])["reply_to"]
        assert quote["kind"] == "deleted" and quote["preview"] is None
    # Son mesaj önizlemesi ve okunmamış sayısı silinenleri saymaz
    conv = (await client.get(f"/conversations/{cid}", headers=a)).json()
    assert conv["last_message"]["body"] == "cevap"
    # Silinmiş mesaja tepki/yanıt verilemez; tekrar silmek sorun değil
    assert (await client.put(f"/conversations/{cid}/messages/{ids[0]}/reaction", headers=b, json={"emoji": "👍"})).status_code == 404
    assert (await client.post(f"/conversations/{cid}/messages", headers=b, json={"body": "x", "reply_to_id": ids[0]})).status_code == 404
    assert (await client.post(f"/conversations/{cid}/messages/delete", headers=a, json={"ids": [ids[0]]})).status_code == 200
