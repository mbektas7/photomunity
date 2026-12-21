"""Haftalık e-posta özeti: pazartesi 06:00 UTC (09:00 İstanbul) worker cron'u gönderir.

İçerik (son 7 gün): kullanıcının karelerine gelen beğeni/yorum, yeni takipçiler, haftanın en çok beğenilen karesi,
güncel haftalık tema, topluluklarındaki yaklaşan etkinlikler, son günü 7 gün içinde olan yarışmalar ve takip
ettiklerinden 1–3 popüler kare. Gösterilecek anlamlı bir şey yoksa gönderilmez. Kullanıcı başına ISO hafta başına
bir kez (users.last_digest_week). email.weekly_digest tercihi kapalıysa gönderilmez.
"""
import logging
import uuid
from datetime import datetime, timedelta

import jwt
from sqlalchemy import func, or_, select

from app.api.deps import not_blocked
from app.core import database
from app.core.config import get_settings
from app.core.security import _encode, as_aware, decode_token, utcnow
from app.models import (
    Comment, Community, CommunityEvent, CommunityMember, Contest, Follow, Like, Photo, PhotoStatus, User, WeeklyTheme,
)
from app.services import storage
from app.services.email import format_dt, send_template
from app.services.notifications import email_enabled

log = logging.getLogger("photomunity.digest")

PREF = "weekly_digest"
UNSUBSCRIBE_TYPE = "unsubscribe"
# Abonelikten çıkma bağlantısı olan e-posta listeleri (notification_prefs["email"] anahtarları)
UNSUBSCRIBE_LISTS = (PREF, "contest_updated")


def iso_week(now: datetime) -> str:
    y, w, _ = now.isocalendar()
    return f"{y}-W{w:02d}"


# ---------------------------------------------------------------- abonelikten çıkma
def unsubscribe_token(user_id: uuid.UUID, list_: str = PREF) -> str:
    """İmzalı, süresiz (JWT_SECRET ile) abonelikten çıkma belirteci."""
    return _encode({"sub": str(user_id), "type": UNSUBSCRIBE_TYPE, "list": list_})


def unsubscribe_target(token: str) -> tuple[uuid.UUID, str] | None:
    """(kullanıcı id, liste) ya da geçersizse None."""
    try:
        payload = decode_token(token, UNSUBSCRIBE_TYPE)
        if payload.get("list") not in UNSUBSCRIBE_LISTS:
            return None
        return uuid.UUID(payload["sub"]), payload["list"]
    except (jwt.PyJWTError, ValueError, KeyError, TypeError):
        return None


def user_id_from_token(token: str) -> uuid.UUID | None:
    target = unsubscribe_target(token)
    return target[0] if target and target[1] == PREF else None


def set_email_pref(user: User, list_: str, enabled: bool) -> None:
    prefs = dict(user.notification_prefs or {})
    prefs["email"] = {**prefs.get("email", {}), list_: enabled}
    user.notification_prefs = prefs


def set_digest_pref(user: User, enabled: bool) -> None:
    set_email_pref(user, PREF, enabled)


def _lang(user: User) -> str:
    return "en" if (user.locale or "tr").startswith("en") else "tr"


def unsubscribe_links(user: User, list_: str = PREF) -> tuple[str, dict[str, str]]:
    s = get_settings()
    token = unsubscribe_token(user.id, list_)
    web = f"{s.frontend_url.rstrip('/')}/{_lang(user)}/unsubscribe?token={token}"
    if s.api_public_url:
        one_click = f"{s.api_public_url.rstrip('/')}/email/unsubscribe/one-click?token={token}"
        headers = {"List-Unsubscribe": f"<{one_click}>, <{web}>", "List-Unsubscribe-Post": "List-Unsubscribe=One-Click"}
    else:
        headers = {"List-Unsubscribe": f"<{web}>"}
    return web, headers


# ---------------------------------------------------------------- içerik
def _thumb(photo: Photo) -> str | None:
    v = (photo.variants or {}).get("thumb") or (photo.variants or {}).get("feed")
    return storage.public_url(v["key"]) if v else None


async def build_digest(db, user: User, now: datetime | None = None) -> dict:
    now = now or utcnow()
    since = now - timedelta(days=7)
    soon = now + timedelta(days=7)
    lang = _lang(user)
    base = get_settings().frontend_url.rstrip("/")
    mine = select(Photo.id).where(Photo.user_id == user.id)

    likes = await db.scalar(select(func.count()).select_from(Like).where(
        Like.photo_id.in_(mine), Like.created_at >= since, Like.user_id != user.id)) or 0
    comments = await db.scalar(select(func.count()).select_from(Comment).where(
        Comment.photo_id.in_(mine), Comment.created_at >= since, Comment.deleted_at.is_(None),
        Comment.user_id != user.id)) or 0
    followers = await db.scalar(select(func.count()).select_from(Follow).where(
        Follow.followee_id == user.id, Follow.created_at >= since)) or 0

    top_photo = None
    row = (await db.execute(
        select(Photo, func.count(Like.user_id).label("n")).join(Like, Like.photo_id == Photo.id)
        .where(Photo.user_id == user.id, Photo.status == PhotoStatus.published, Photo.hidden.is_(False),
               Like.created_at >= since, Like.user_id != user.id)
        .group_by(Photo.id).order_by(func.count(Like.user_id).desc(), Photo.published_at.desc()).limit(1))).first()
    if row and _thumb(row[0]):
        p = row[0]
        top_photo = {"id": str(p.id), "title": p.title, "likes": row[1], "thumb": _thumb(p), "url": f"{base}/{lang}/p/{p.id}"}

    theme = None
    t = await db.scalar(select(WeeklyTheme).where(WeeklyTheme.starts_at <= now, WeeklyTheme.ends_at > now)
                        .order_by(WeeklyTheme.starts_at.desc()).limit(1))
    if t:
        theme = {"title": t.title_en if lang == "en" else t.title_tr, "url": f"{base}/{lang}/themes/{t.id}"}

    my_communities = select(CommunityMember.community_id).where(CommunityMember.user_id == user.id)
    events = [
        {"title": ev.title, "community": c.name, "when": format_dt(as_aware(ev.starts_at), lang),
         "place": ev.location_name, "url": f"{base}/{lang}/events/{ev.id}"}
        for ev, c in (await db.execute(
            select(CommunityEvent, Community).join(Community, Community.id == CommunityEvent.community_id)
            .where(CommunityEvent.community_id.in_(my_communities), CommunityEvent.cancelled_at.is_(None),
                   Community.hidden.is_(False), CommunityEvent.starts_at > now, CommunityEvent.starts_at <= soon)
            .order_by(CommunityEvent.starts_at).limit(3))).all()
    ]

    member_of = set(await db.scalars(my_communities))
    contest_rows = (await db.execute(
        select(Contest, Community).join(Community, Community.id == Contest.community_id)
        .where(Contest.published_at.is_not(None), Contest.hidden.is_(False), Contest.cancelled_at.is_(None),
               Community.hidden.is_(False), Contest.submission_deadline > now, Contest.submission_deadline <= soon)
        .order_by(Contest.submission_deadline).limit(20))).all()
    contest_rows.sort(key=lambda r: (r[0].community_id not in member_of, as_aware(r[0].submission_deadline)))
    contests = [{"title": c.title, "community": com.name, "deadline": format_dt(as_aware(c.submission_deadline), lang),
                 "url": f"{base}/{lang}/contests/{c.id}"} for c, com in contest_rows[:3]]

    followees = select(Follow.followee_id).where(Follow.follower_id == user.id)
    like_n = func.count(Like.user_id)
    popular_rows = (await db.execute(
        select(Photo, User.username, like_n.label("n")).join(User, User.id == Photo.user_id)
        .outerjoin(Like, Like.photo_id == Photo.id)
        .where(Photo.user_id.in_(followees), Photo.status == PhotoStatus.published, Photo.hidden.is_(False),
               Photo.published_at >= since, User.is_active.is_(True), *not_blocked(Photo.user_id, user))
        .group_by(Photo.id, User.username).having(like_n > 0)
        .order_by(like_n.desc(), Photo.published_at.desc()).limit(3))).all()
    popular = [{"id": str(p.id), "username": username, "thumb": _thumb(p), "url": f"{base}/{lang}/p/{p.id}"}
               for p, username, _ in popular_rows if _thumb(p)]

    stats = {"likes": likes, "comments": comments, "followers": followers}
    # Tema ve üyesi olmadığı toplulukların yarışmaları tek başına e-posta sebebi değildir (herkese aynı olurdu)
    own_contest = any(c.community_id in member_of for c, _ in contest_rows[:3])
    meaningful = bool(likes or comments or followers or top_photo or events or own_contest or popular)
    return {"name": user.display_name or user.username, "stats": stats, "top_photo": top_photo, "theme": theme,
            "events": events, "contests": contests, "popular": popular, "meaningful": meaningful,
            "home_url": f"{base}/{lang}/feed", "week": iso_week(now)}


def render_preview(user: User, data: dict) -> str:
    from app.services.email import render

    web, _ = unsubscribe_links(user)
    return render("weekly_digest", _lang(user), web, params=data)[1]


# ---------------------------------------------------------------- gönderim
def eligible(user: User) -> bool:
    return bool(user.is_active and user.email and user.email_verified and email_enabled(user, PREF))


async def send_digest(db, user: User, now: datetime | None = None) -> bool:
    """Tek kullanıcıya bu haftanın özetini gönderir. Gönderildiyse True. Commit içerir."""
    now = now or utcnow()
    week = iso_week(now)
    if not eligible(user) or user.last_digest_week == week:
        return False
    data = await build_digest(db, user, now)
    if not data["meaningful"]:
        return False
    # En fazla bir kez: önce hafta işaretlenir, sonra gönderilir
    user.last_digest_week = week
    await db.commit()
    web, headers = unsubscribe_links(user)
    await send_template(user.email, "weekly_digest", _lang(user), link=web, params=data, headers=headers)
    return True


async def run_weekly_digest(now: datetime | None = None) -> int:
    """Uygun tüm kullanıcılara gruplar halinde gönderir; aynı hafta yeniden çalışırsa gönderilenler atlanır."""
    now = now or utcnow()
    week = iso_week(now)
    batch = get_settings().digest_batch_size
    sent = 0
    last_id: uuid.UUID | None = None
    while True:
        async with database.SessionLocal() as db:
            q = (select(User).where(User.is_active.is_(True), User.email_verified.is_(True),
                                    or_(User.last_digest_week.is_(None), User.last_digest_week != week))
                 .order_by(User.id).limit(batch))
            if last_id is not None:
                q = q.where(User.id > last_id)
            ids = list(await db.scalars(q.with_only_columns(User.id)))
            if not ids:
                break
            last_id = ids[-1]
            for uid in ids:
                try:
                    u = await db.get(User, uid)
                    if u is not None:
                        sent += await send_digest(db, u, now)
                except Exception:
                    await db.rollback()
                    log.exception("Haftalık özet gönderilemedi: %s", uid)
    log.info("Haftalık özet: %s e-posta (%s)", sent, week)
    return sent
