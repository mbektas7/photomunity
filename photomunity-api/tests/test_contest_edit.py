"""Yayınlanmış yarışmayı düzenleme: tarih/içerik değişikliği, kilitli alanlar, geçmiş aşama kuralları, bildirim ve
bilgilendirme e-postaları; organizatör anonim yarışmada da katılımcıları görür."""
import uuid
from datetime import datetime, timedelta, timezone

import pytest
from sqlalchemy import update

from app.core.database import SessionLocal
from app.models import Contest
from app.services.email import render
from tests.test_api import register, verify_emails
from tests.test_phase1_complete import notifications, upload_photo
from tests.test_phase2 import DEADLINE, RESULTS, T0, VOTING_END, clock, contest_body, make_community, outbox  # noqa: F401

pytestmark = pytest.mark.asyncio


def _types(page):
    return [n["type"] for n in page["items"]]


async def test_edit_published_contest_notifies_and_emails(client, fake_storage, clock, outbox):  # noqa: F811
    owner, _ = await register(client, "organizator")
    slug = await make_community(client, owner)
    fan, _ = await register(client, "izleyici")
    await client.post(f"/communities/{slug}/join", headers=fan)
    judge, _ = await register(client, "juri1")

    cid = (await client.post(f"/communities/{slug}/contests", headers=owner, json=contest_body("jury"))).json()["id"]
    await client.post(f"/contests/{cid}/judges", headers=owner, json={"username": "juri1", "weight": 1})
    await client.post(f"/contests/{cid}/judges", headers=owner, json={"email": "bekleyen@example.com", "weight": 1})
    # Taslakta değişiklik bildirim/e-posta üretmez
    assert (await client.patch(f"/contests/{cid}", headers=owner, json={"rules": "Taslak kural"})).status_code == 200
    await client.post(f"/contests/{cid}/publish", headers=owner)

    entrants = []
    for name in ("girisci1", "girisci2"):
        h, _ = await register(client, name)
        photo = await upload_photo(client, h, fake_storage, title=name)
        assert (await client.post(f"/contests/{cid}/entries", headers=h, json={"photo_id": photo})).status_code == 201
        entrants.append(h)
    outbox.clear()

    # Kilitli alanlar: değerlendirme yöntemi, anonimlik, min_votes (aynı değeri göndermek sorun değil)
    for body in ({"judging_mode": "public"}, {"anonymous": False}, {"min_votes": 9}):
        r = await client.patch(f"/contests/{cid}", headers=owner, json=body)
        assert r.status_code == 409 and r.json()["error"]["code"] == "contest_locked"
    same = await client.patch(f"/contests/{cid}", headers=owner, json={"judging_mode": "jury", "anonymous": True,
                                                                     "rules": "Taslak kural"})
    assert same.status_code == 200
    assert outbox == [] and "contest_updated" not in _types(await notifications(client, fan))  # anlamlı değişiklik yok

    # Sıra bozulursa ya da yeni tarih geçmişteyse 422
    r = await client.patch(f"/contests/{cid}", headers=owner, json={"voting_end": (DEADLINE - timedelta(hours=1)).isoformat()})
    assert r.status_code == 422 and r.json()["error"]["code"] == "invalid_dates"
    r = await client.patch(f"/contests/{cid}", headers=owner, json={"submission_deadline": (T0 - timedelta(hours=1)).isoformat()})
    assert r.status_code == 422 and r.json()["error"]["code"] == "invalid_dates"
    # Yetkisiz düzenleme
    assert (await client.patch(f"/contests/{cid}", headers=fan, json={"rules": "x"})).status_code == 403

    # Tarih uzatma: herkese bildirim, katılımcı ve jüriye e-posta (yalnız doğrulanmış adreslere)
    await verify_emails()
    new_end = VOTING_END + timedelta(days=2)
    new_results = RESULTS + timedelta(days=2)
    r = await client.patch(f"/contests/{cid}", headers=owner, json={
        "voting_end": new_end.isoformat(), "results_at": new_results.isoformat(), "description": "Yeni açıklama"})
    assert r.status_code == 200, r.text
    assert r.json()["description"] == "Yeni açıklama" and r.json()["voting_end"].startswith(new_end.isoformat()[:19])
    for h in (fan, judge, *entrants):
        n = (await notifications(client, h))["items"][0]
        assert n["type"] == "contest_updated"
        assert n["data"]["contest_id"] == cid and n["data"]["changed"] == ["description", "voting_end", "results_at"]
        assert "Karadeniz'de Sonbahar" in n["text"]
    assert "contest_updated" not in _types(await notifications(client, owner))
    assert sorted(m["to"] for m in outbox) == ["girisci1@example.com", "girisci2@example.com", "juri1@example.com"]
    mail = outbox[0]
    assert mail["template"] == "contest_updated" and mail["link"].endswith(f"/contests/{cid}")
    changes = {c["field"]: c for c in mail["params"]["changes"]}
    assert set(changes) == {"description", "voting_end", "results_at"}
    assert changes["voting_end"]["old"].startswith(VOTING_END.isoformat()[:19])
    subject, page = render("contest_updated", "tr", mail["link"], params=mail["params"])
    assert subject == "Karadeniz'de Sonbahar yarışmasında değişiklik"
    assert "Oylama bitişi" in page and "→" in page and "Açıklama</strong> güncellendi" in page and "UTC" in page
    subject_en, page_en = render("contest_updated", "en", mail["link"], params=mail["params"])
    assert subject_en == "Changes to Karadeniz'de Sonbahar" and "Voting ends" in page_en

    # E-posta tercihi kapatılınca e-posta gitmez (uygulama içi bildirim yine gelir)
    s = (await client.patch("/me/notification-settings", headers=entrants[1], json={"email": {"contest_updated": False}})).json()
    assert s["email"] == {"contest_updated": False, "weekly_digest": True} and s["push"]["contest_updated"] is True
    outbox.clear()
    # Saatte en fazla bir güncelleme e-postası: hemen ardından gelen değişiklik yalnız uygulama içi bildirim üretir
    r = await client.patch(f"/contests/{cid}", headers=owner, json={"prizes": [{"rank": 1, "title": "Ara ödül"}]})
    assert r.status_code == 200 and outbox == []
    assert (await notifications(client, entrants[0]))["items"][0]["data"]["changed"] == ["prizes"]
    async with SessionLocal() as db:  # bir saat geçmiş gibi
        await db.execute(update(Contest).where(Contest.id == uuid.UUID(cid))
                         .values(update_emailed_at=datetime.now(timezone.utc) - timedelta(hours=1, minutes=1)))
        await db.commit()
    r = await client.patch(f"/contests/{cid}", headers=owner, json={"prizes": [{"rank": 1, "title": "Yeni ödül"}]})
    assert r.status_code == 200 and [p["title"] for p in r.json()["prizes"]] == ["Yeni ödül"]
    assert sorted(m["to"] for m in outbox) == ["girisci1@example.com", "juri1@example.com"]
    assert all("unsubscribe" in m["headers"]["List-Unsubscribe"] for m in outbox)
    assert (await notifications(client, entrants[1]))["items"][0]["data"]["changed"] == ["prizes"]

    # Katılım kapandı: son gönderim tarihi artık taşınamaz, oylama bitişi taşınabilir
    clock.set(DEADLINE + timedelta(hours=1))
    r = await client.patch(f"/contests/{cid}", headers=owner, json={"submission_deadline": (DEADLINE + timedelta(days=1)).isoformat()})
    assert r.status_code == 409 and r.json()["error"]["code"] == "contest_phase_passed"
    assert (await client.patch(f"/contests/{cid}", headers=owner, json={"voting_end": (new_end + timedelta(hours=5)).isoformat()})).status_code == 200
    # Oylama bitti (sonuç bekleniyor): oylama bitişi değişmez; sonuç ilanı ve içerik değişebilir
    clock.set(new_end + timedelta(hours=6))
    r = await client.patch(f"/contests/{cid}", headers=owner, json={"voting_end": (new_results - timedelta(hours=1)).isoformat()})
    assert r.json()["error"]["code"] == "contest_phase_passed"
    assert (await client.patch(f"/contests/{cid}", headers=owner, json={"title": "Karadeniz'de Sonbahar 2026"})).status_code == 200
    assert (await notifications(client, judge))["items"][0]["data"]["contest"] == "Karadeniz'de Sonbahar 2026"
    # Bitti: hiçbir şey değişmez
    clock.set(new_results + timedelta(hours=1))
    r = await client.patch(f"/contests/{cid}", headers=owner, json={"rules": "Geç kalan kural"})
    assert r.status_code == 409 and r.json()["error"]["code"] == "contest_locked"


async def test_admin_sees_entrants_in_anonymous_contest(client, fake_storage, clock):  # noqa: F811
    owner, _ = await register(client, "duzenleyen")
    slug = await make_community(client, owner)
    judge_h, _ = await register(client, "hakem")
    cid = (await client.post(f"/communities/{slug}/contests", headers=owner, json=contest_body("jury"))).json()["id"]
    await client.post(f"/contests/{cid}/judges", headers=owner, json={"username": "hakem", "weight": 1})
    await client.post(f"/contests/{cid}/publish", headers=owner)
    ids = []
    for name in ("gizli1", "gizli2"):
        h, _ = await register(client, name)
        photo = await upload_photo(client, h, fake_storage, title=name)
        ids.append((await client.post(f"/contests/{cid}/entries", headers=h, json={"photo_id": photo})).json()["id"])
    await client.post(f"/contests/{cid}/entries/{ids[1]}/disqualify", headers=owner, json={"reason": "Kompozit"})

    def check_admin(rows, with_dq=True):
        by_id = {r["id"]: r for r in rows}
        assert set(by_id) == (set(ids) if with_dq else {ids[0]})
        for r in rows:
            assert r["user"]["username"] in ("gizli1", "gizli2")
            assert r["number"] in (1, 2) and r["created_at"]
            assert {"thumb", "feed", "full"} <= set(r["images"])
        if with_dq:
            assert by_id[ids[1]]["disqualified"] is True and by_id[ids[1]]["disqualify_reason"] == "Kompozit"

    for t in (T0, DEADLINE + timedelta(hours=1), VOTING_END + timedelta(hours=1), RESULTS + timedelta(hours=1)):
        clock.set(t)
        rows = (await client.get(f"/contests/{cid}/entries?view=admin", headers=owner)).json()
        check_admin(rows)
    # Jüri anonim görür (oylama sürerken)
    clock.set(DEADLINE + timedelta(hours=1))
    judged = (await client.get(f"/contests/{cid}/entries", headers=judge_h)).json()
    assert judged and all(r["user"] is None for r in judged)
