"""Kullanıcı içeriğinde küfür/hakaret denetimi (App Store 1.2): yorum, fotoğraf metni, topluluk, gönderi,
eleştiri, etkinlik, koleksiyon ve profil. Engellenen istek hiçbir şeyi kaydetmez."""
from datetime import datetime, timedelta, timezone

import pytest

from tests.test_api import register
from tests.test_phase1_complete import upload_photo
from tests.test_phase2 import make_community

pytestmark = pytest.mark.asyncio


def code(r):
    assert r.status_code == 422, r.text
    return r.json()["error"]["code"]


async def test_comment_profanity(client, fake_storage):
    owner, _ = await register(client, "sahip")
    other, _ = await register(client, "yorumcu")
    photo = await upload_photo(client, owner, fake_storage)
    r = await client.post(f"/photos/{photo}/comments", headers=other, json={"body": "s.i.k.t.i.r git"})
    assert code(r) == "comment_profanity"
    assert r.json()["error"]["message"].startswith("Yorumunda küfür")
    en = await client.post(f"/photos/{photo}/comments", headers={**other, "Accept-Language": "en"}, json={"body": "what the fuck"})
    assert en.json()["error"]["message"].startswith("Your comment contains profanity")
    # Masum kelimeler geçer
    ok = await client.post(f"/photos/{photo}/comments", headers=other, json={"body": "Sıkıntılı bir ışık ama çok güzel, Scunthorpe gibi"})
    assert ok.status_code == 201, ok.text
    page = (await client.get(f"/photos/{photo}/comments", headers=other)).json()
    assert len(page["items"]) == 1


async def test_photo_text_profanity(client, fake_storage):
    owner, _ = await register(client, "fotografci")
    data_photo = await upload_photo(client, owner, fake_storage, title="Sisli sabah")
    for body in ({"title": "orospu"}, {"description": "bu bir shit kare"}, {"tags": ["manzara", "amk"]},
                 {"critique_requested": True, "critique_question": "fuck?"}):
        r = await client.patch(f"/photos/{data_photo}", headers=owner, json=body)
        assert code(r) == "photo_text_profanity", body
    detail = (await client.get(f"/photos/{data_photo}", headers=owner)).json()
    assert detail["title"] == "Sisli sabah" and not detail["critique_requested"]
    assert (await client.patch(f"/photos/{data_photo}", headers=owner, json={"title": "Götürdüğüm sabah"})).status_code == 200

    # Yükleme tamamlanırken de denetlenir; kare beklemede kalır
    up = (await client.post("/photos/upload-url", headers=owner, json={"content_type": "image/jpeg", "size_bytes": 5_000_000})).json()
    r = await client.post(f"/photos/{up['photo_id']}/complete", headers=owner, json={"title": "piç"})
    assert code(r) == "photo_text_profanity"


async def test_community_and_post_profanity(client, fake_storage):
    owner, _ = await register(client, "kurucu")
    assert code(await client.post("/communities", headers=owner, json={"name": "Siktir Kulübü"})) == "community_name_profanity"
    assert code(await client.post("/communities", headers=owner,
                                  json={"name": "Gece Kulübü", "description": "bitch"})) == "community_name_profanity"
    slug = await make_community(client, owner)
    assert code(await client.patch(f"/communities/{slug}", headers=owner, json={"name": "Yarak Derneği"})) == "community_name_profanity"
    assert code(await client.patch(f"/communities/{slug}", headers=owner, json={"description": "a m k"})) == "community_name_profanity"
    r = await client.patch(f"/communities/{slug}", headers=owner, json={"description": "Amca ve yeğenler"})
    assert r.status_code == 200 and r.json()["name"] == "Trabzon Fotoğraf Evi Derneği"

    assert code(await client.post(f"/communities/{slug}/posts", headers=owner,
                                  json={"kind": "news", "title": "Duyuru", "body": "fuck this"})) == "post_profanity"
    assert (await client.post(f"/communities/{slug}/posts", headers=owner,
                              json={"kind": "news", "title": "Duyuru", "body": "Cumartesi buluşuyoruz"})).status_code == 201


async def test_critique_profanity(client, fake_storage):
    owner, _ = await register(client, "murat")
    critic, _ = await register(client, "selin")
    photo = await upload_photo(client, owner, fake_storage)
    await client.patch(f"/photos/{photo}", headers=owner, json={"critique_requested": True})
    crit = {"composition": 3, "light": 4, "focus": 4, "editing": 2, "good": "Işık güzel", "improve": "berbat, gerizekalı"}
    assert code(await client.put(f"/photos/{photo}/critiques", headers=critic, json=crit)) == "critique_profanity"
    r = await client.put(f"/photos/{photo}/critiques", headers=critic, json={**crit, "improve": "Ufku indir."})
    assert r.status_code == 200, r.text
    assert code(await client.put(f"/photos/{photo}/critiques", headers=critic, json={**crit, "good": "bullshit"})) == "critique_profanity"


async def test_event_profanity(client, fake_storage):
    owner, _ = await register(client, "kurucu")
    slug = await make_community(client, owner)
    starts = datetime.now(timezone.utc) + timedelta(days=3)
    body = {"title": "Samanyolu gecesi", "starts_at": starts.isoformat(), "location_name": "Zigana"}
    assert code(await client.post(f"/communities/{slug}/events", headers=owner, json={**body, "title": "Orospu gecesi"})) == "event_profanity"
    r = await client.post(f"/communities/{slug}/events", headers=owner, json=body)
    assert r.status_code == 201, r.text
    assert code(await client.patch(f"/events/{r.json()['id']}", headers=owner, json={"bring": "shit"})) == "event_profanity"


async def test_collection_profanity(client, fake_storage):
    user, _ = await register(client, "derleyen")
    assert code(await client.post("/collections", headers=user, json={"title": "Fuck yeah"})) == "collection_profanity"
    r = await client.post("/collections", headers=user, json={"title": "Favoriler"})
    assert r.status_code == 201, r.text
    assert code(await client.patch(f"/collections/{r.json()['id']}", headers=user, json={"description": "amına"})) == "collection_profanity"


async def test_profile_profanity(client):
    user, _ = await register(client, "profil")
    for body in ({"display_name": "Kahpe"}, {"bio": "f u c k"}, {"username": "orospucocugu"}):
        assert code(await client.patch("/me", headers=user, json=body)) == "profile_profanity", body
    me = (await client.get("/me", headers=user)).json()
    assert me["username"] == "profil"
    r = await client.patch("/me", headers=user, json={"display_name": "Amca Niger", "bio": "Götürmek, sıkıntı, ama"})
    assert r.status_code == 200, r.text
