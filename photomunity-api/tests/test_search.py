"""Akıllı arama: Türkçe katlama, VE eşleşmesi, sıralama, görünürlük/engeller, YZ etiketleri (TR+EN), kısa sorgu."""
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy import select

from app.core.database import SessionLocal
from app.models import Like, Photo, PhotoExif, PhotoStatus, User
from app.services.search import normalize, set_search_text
from tests.test_api import register

pytestmark = pytest.mark.asyncio

NOW = datetime.now(timezone.utc)


async def make_photo(username, title=None, description=None, tags=(), ai_tags=(), place=None, age_hours=1,
                     hidden=False, camera=None, likes_from=()):
    async with SessionLocal() as db:
        user = await db.scalar(select(User).where(User.username == username))
        pid = uuid.uuid4()
        p = Photo(id=pid, user_id=user.id, title=title, description=description, tags=list(tags), original_key="k",
                  content_type="image/jpeg", status=PhotoStatus.published, hidden=hidden, rejection_codes=[], quality={},
                  variants={"thumb": {"key": f"photos/{pid}/thumb.webp", "width": 480, "height": 320},
                            "feed": {"key": f"photos/{pid}/feed.webp", "width": 1440, "height": 960}},
                  ai_tags=list(ai_tags), ai_tags_hidden=[], location_name=place,
                  latitude=41.0 if place else None, longitude=39.7 if place else None,
                  published_at=NOW - timedelta(hours=age_hours))
        db.add(p)
        exif = None
        if camera:
            exif = PhotoExif(photo_id=pid, camera_make=camera[0], camera_model=camera[1], raw={})
            db.add(exif)
        set_search_text(p, user, exif)
        for liker in likes_from:
            lid = await db.scalar(select(User.id).where(User.username == liker))
            db.add(Like(user_id=lid, photo_id=pid))
        await db.commit()
        return str(pid)


async def search(client, q, headers=None, **params):
    return await client.get("/search/photos", params={"q": q, **params}, headers=headers or {})


def ids(r):
    assert r.status_code == 200, r.text
    return [p["id"] for p in r.json()["items"]]


async def test_normalize_turkish():
    assert normalize("Sisli DAĞ, İstanbul'da ışık!") == "sisli dag istanbul da isik"
    assert normalize("ÇĞÖŞÜ çğöşü Iı") == "cgosu cgosu ii"
    assert normalize("Café Crème") == "cafe creme"


async def test_folding_and_and_and_fields(client):
    await register(client, "ayse")
    sis = await make_photo("ayse", title="Sisli Dağ", place="Uzungöl", camera=("Sony", "ILCE-7M4"))
    await make_photo("ayse", title="Deniz kenarı")

    assert ids(await search(client, "sisli dag")) == [sis]
    assert ids(await search(client, "SİSLİ DAĞ")) == [sis]
    assert ids(await search(client, "sisli uzungol")) == [sis]   # yer adı
    assert ids(await search(client, "ilce-7m4 sisli")) == [sis]   # kamera
    assert ids(await search(client, "ayse dag")) == [sis]         # fotoğrafçı
    assert ids(await search(client, "sisli deniz")) == []         # her kelime eşleşmeli
    r = await search(client, "a")
    assert r.status_code == 422 and r.json()["error"]["code"] == "query_too_short"
    assert (await search(client, " !")).json()["error"]["code"] == "query_too_short"


async def test_ai_tags_both_languages(client):
    await register(client, "ali")
    p = await make_photo("ali", title="Sabah", ai_tags=[{"tr": "sis", "en": "fog"}, {"tr": "orman", "en": "forest"}])
    assert ids(await search(client, "fog")) == [p]
    assert ids(await search(client, "orman")) == [p]
    assert ids(await search(client, "foggy")) == []


async def test_ranking_title_over_description_then_likes(client):
    await register(client, "avci")
    for u in ("fan1", "fan2", "fan3"):
        await register(client, u)
    in_desc = await make_photo("avci", title="Kuş", description="Kayalıklarda bir kartal", age_hours=1, likes_from=("fan1", "fan2", "fan3"))
    in_title = await make_photo("avci", title="Kartal", age_hours=48)
    in_title_liked = await make_photo("avci", title="Genç kartal", age_hours=72, likes_from=("fan1",))
    assert ids(await search(client, "kartal")) == [in_title_liked, in_title, in_desc]


async def test_visibility_blocks_and_paging(client):
    viewer, _ = await register(client, "bakan")
    gizli, _ = await register(client, "gizli")
    await register(client, "engelli")
    await register(client, "acik")
    await client.patch("/me", headers=gizli, json={"is_public": False})
    private = await make_photo("gizli", title="Yayla gizli")
    blocked = await make_photo("engelli", title="Yayla engel")
    await make_photo("acik", title="Yayla saklı", hidden=True)
    public = [await make_photo("acik", title=f"Yayla {i}", age_hours=i) for i in range(1, 4)]

    anon = ids(await search(client, "yayla"))
    assert private not in anon and blocked in anon and len(anon) == 4

    await client.post("/users/engelli/block", headers=viewer)
    seen = ids(await search(client, "yayla", viewer))
    assert blocked not in seen and private not in seen
    await client.post("/users/gizli/follow", headers=viewer)
    assert private in ids(await search(client, "yayla", viewer))

    r1 = await search(client, "yayla", viewer, limit=2)
    page1 = ids(r1)
    cursor = r1.json()["next_cursor"]
    assert len(page1) == 2 and cursor
    r2 = await search(client, "yayla", viewer, limit=2, cursor=cursor)
    assert len(ids(r2)) == 2 and r2.json()["next_cursor"] is None
    assert set(page1 + ids(r2)) == {*public, private}


async def test_search_text_follows_edits(client):
    h, _ = await register(client, "duzenleyen")
    p = await make_photo("duzenleyen", title="Eski")
    assert ids(await search(client, "gunbatimi")) == []
    r = await client.patch(f"/photos/{p}", headers=h, json={"title": "Gün batımı", "tags": ["Karadeniz"]})
    assert r.status_code == 200, r.text
    assert ids(await search(client, "gunbatimi")) == []  # kelimeler ayrı
    assert ids(await search(client, "gun batimi karadeniz")) == [p]
    await client.patch("/me", headers=h, json={"display_name": "Mavi Göl"})
    assert ids(await search(client, "mavi gol")) == [p]
