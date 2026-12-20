"""Bildirim oluşturma ve teslim (uygulama içi kayıt + tercihe bağlı push)."""
import logging
import uuid

from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.core import database
from app.models import DeviceToken, Notification, User
from app.services.push import VOIP_PLATFORM, get_fcm, user_sound

log = logging.getLogger("photomunity.notifications")

# Push varsayılanları (kullanıcı ayarlardan değiştirebilir). Uygulama içi bildirim her zaman oluşturulur.
PUSH_DEFAULTS: dict[str, bool] = {
    "new_follower": True,
    "photo_liked": False,
    "photo_published": True,
    "photo_rejected": True,
    "community_admin_invite": True,
    "community_join_request": True,
    "community_join_approved": True,
    "contest_new": True,
    "contest_deadline": True,
    "contest_judge_invite": True,
    "contest_results": True,
    "contest_entry_disqualified": True,
    "new_message": True,
    "message_request": True,
    "photo_comment": True,
    "comment_reply": True,
    "theme_won": True,
    "critique_new": True,
    "event_new": True,
    "event_reminder": True,
    "event_cancelled": True,
    "plan_reminder": True,
    "plan_weather": True,
    "plan_join": True,
    "contest_updated": True,
    "group_invite": True,
    "new_group_message": True,
    "call_missed": True,
    "report_new": True,  # yalnız site yöneticilerine gider (App Review 1.2: şikâyetlere zamanında müdahale)
}

# E-posta tercihleri (yalnız bilgilendirme e-postaları; hesap güvenliği e-postaları kapatılamaz)
EMAIL_DEFAULTS: dict[str, bool] = {
    "contest_updated": True,
    "weekly_digest": True,  # pazartesi sabahı haftalık özet
}

TEXT: dict[str, dict[str, str]] = {
    "new_follower": {"tr": "{actor} seni takip etmeye başladı.", "en": "{actor} started following you."},
    "photo_liked": {"tr": "{actor} fotoğrafını beğendi.", "en": "{actor} liked your photo."},
    "photo_published": {"tr": "Fotoğrafın yayınlandı.", "en": "Your photo is published."},
    "photo_rejected": {"tr": "Fotoğrafın yayınlanamadı. Sebebini görmek için dokun.", "en": "Your photo couldn't be published. Tap to see why."},
    "community_admin_invite": {"tr": "{actor} seni {community} topluluğuna yönetici olarak ekledi.", "en": "{actor} made you an admin of {community}."},
    "community_join_request": {"tr": "{actor}, {community} topluluğuna katılmak istiyor.", "en": "{actor} wants to join {community}."},
    "community_join_approved": {"tr": "{community} topluluğuna katılma isteğin onaylandı.", "en": "Your request to join {community} was approved."},
    "contest_new": {"tr": "{community} yeni bir yarışma açtı: {contest}", "en": "{community} opened a new contest: {contest}"},
    "contest_deadline": {"tr": "{contest} için son gönderim yarın.", "en": "Submissions for {contest} close tomorrow."},
    "contest_judge_invite": {"tr": "{contest} yarışmasında jüri olarak davet edildin.", "en": "You're invited to judge {contest}."},
    "contest_results": {"tr": "{contest} sonuçlandı.", "en": "Results are out for {contest}."},
    "contest_won": {"tr": "Tebrikler! {contest} yarışmasında {rank}. oldun.", "en": "Congratulations! You placed #{rank} in {contest}."},
    "contest_entry_disqualified": {"tr": "{contest} yarışmasındaki katılımın geçersiz sayıldı.", "en": "Your entry in {contest} was disqualified."},
    "new_message": {"tr": "{actor}: {preview}", "en": "{actor}: {preview}"},
    "message_request": {"tr": "{actor} sana mesaj göndermek istiyor.", "en": "{actor} wants to send you a message."},
    "photo_comment": {"tr": "{actor} fotoğrafına yorum yaptı: {preview}", "en": "{actor} commented on your photo: {preview}"},
    "comment_reply": {"tr": "{actor} yorumuna cevap verdi: {preview}", "en": "{actor} replied to your comment: {preview}"},
    # Revizyon 7 ({theme} ve {plan} bildirimin verisindeki theme_tr/theme_en, plan_tr/plan_en alanlarından dile göre seçilir)
    "theme_won": {"tr": "Tebrikler! #{number} {theme} temasını en çok beğenilen karenle kazandın.", "en": "Congratulations! Your photo won weekly theme #{number}: {theme}."},
    "critique_new": {"tr": "{actor} fotoğrafını eleştirdi.", "en": "{actor} left a critique on your photo."},
    "event_new": {"tr": "{community} yeni bir etkinlik düzenliyor: {event}", "en": "{community} is hosting a new event: {event}"},
    "event_reminder": {"tr": "Yarın: {event} ({community})", "en": "Tomorrow: {event} ({community})"},
    "event_cancelled": {"tr": "{event} etkinliği iptal edildi.", "en": "{event} was cancelled."},
    "plan_reminder": {"tr": "Hatırlatma: {plan} çekimine {hours} saat kaldı.", "en": "Reminder: {hours} hours until your {plan} shoot."},
    "plan_weather": {"tr": "Hava bozuluyor: {plan} için bulut oranı %{cloud} bekleniyor.", "en": "Weather alert: {cloud}% cloud cover expected for {plan}."},
    "plan_join": {"tr": "{actor} {plan} çekimine katılıyor.", "en": "{actor} is joining your {plan} shoot."},
    "contest_updated": {"tr": "{contest} yarışmasında değişiklik yapıldı. Ayrıntılar için dokun.", "en": "{contest} was updated. Tap to see what changed."},
    "group_invite": {"tr": "{actor} seni {group} grubuna davet etti.", "en": "{actor} invited you to the group {group}."},
    "new_group_message": {"tr": "{group} · {actor}: {preview}", "en": "{group} · {actor}: {preview}"},
    # {call_kind} bildirimin verisindeki kind'dan (video | audio) dile göre üretilir
    "call_missed": {"tr": "{actor} seni {call_kind} aradı (cevapsız arama).", "en": "Missed {call_kind} call from {actor}."},
    # Yöneticilere: {target} verideki target_type'tan dile göre üretilir
    "report_new": {"tr": "Yeni şikâyet: {target}. İncelemek için dokun.", "en": "New report: {target}. Tap to review."},
}

REPORT_TARGET_TEXT: dict[str, dict[str, str]] = {
    "tr": {"photo": "fotoğraf", "user": "kullanıcı", "comment": "yorum", "message": "mesaj", "community": "topluluk",
           "group": "grup", "critique": "eleştiri", "event": "etkinlik"},
    "en": {"photo": "photo", "user": "user", "comment": "comment", "message": "message", "community": "community",
           "group": "group", "critique": "critique", "event": "event"},
}

CALL_KIND_TEXT: dict[str, dict[str, str]] = {
    "tr": {"video": "görüntülü", "audio": "sesli"},
    "en": {"video": "video", "audio": "voice"},
}


def render(n: Notification, locale: str) -> str:
    if n.type == "announcement":  # yönetimin duyurusu: metin TR/EN olarak bildirimin içinde
        d = n.data or {}
        lang = "tr" if locale == "tr" else "en"
        return f"{d.get(f'title_{lang}', '')}: {d.get(f'body_{lang}', '')}"
    template = TEXT.get(n.type, {}).get(locale) or TEXT.get(n.type, {}).get("en") or n.type
    params = {"actor": n.actor.display_name if n.actor else "", **{k: str(v) for k, v in (n.data or {}).items()}}
    # Dile göre metin: {"theme_tr": "...", "theme_en": "..."} → {theme}
    lang = "tr" if locale == "tr" else "en"
    for k, v in (n.data or {}).items():
        if k.endswith(f"_{lang}"):
            params[k[:-3]] = str(v)
    if n.type == "report_new":
        tt = (n.data or {}).get("target_type")
        params["target"] = REPORT_TARGET_TEXT[lang].get(tt, tt or "")
    if n.type == "call_missed":
        params["call_kind"] = CALL_KIND_TEXT[lang].get((n.data or {}).get("kind"), CALL_KIND_TEXT[lang]["video"])
    try:
        return template.format(**params)
    except KeyError:
        return template


def email_enabled(user: User, type_: str) -> bool:
    prefs = (user.notification_prefs or {}).get("email", {})
    return bool(prefs.get(type_, EMAIL_DEFAULTS.get(type_, True)))


def push_enabled(user: User, type_: str) -> bool:
    prefs = (user.notification_prefs or {}).get("push", {})
    return bool(prefs.get(type_, PUSH_DEFAULTS.get(type_, True)))


async def notify(
    db: AsyncSession,
    *,
    user_id: uuid.UUID,
    type: str,
    actor_id: uuid.UUID | None = None,
    photo_id: uuid.UUID | None = None,
    data: dict | None = None,
    dedupe: bool = False,
) -> Notification | None:
    """Bildirimi oturuma ekler (commit çağırana aittir). Kişi kendi eylemi için bildirim almaz."""
    if actor_id is not None and actor_id == user_id:
        return None
    if dedupe:
        exists = await db.scalar(select(Notification.id).where(
            Notification.user_id == user_id, Notification.type == type,
            Notification.actor_id == actor_id, Notification.photo_id == photo_id))
        if exists:
            return None
    n = Notification(id=uuid.uuid4(), user_id=user_id, type=type, actor_id=actor_id, photo_id=photo_id, data=data or {})
    db.add(n)
    return n


async def deliver(notification_ids: list[uuid.UUID]) -> None:
    """Commit sonrası arka planda çağrılır: alıcının tercihine göre push gönderir."""
    if not notification_ids:
        return
    fcm = get_fcm()
    async with database.SessionLocal() as db:
        rows = await db.scalars(select(Notification).where(Notification.id.in_(notification_ids))
                                .options(selectinload(Notification.actor)))
        for n in rows:
            user = await db.get(User, n.user_id)
            if not user or not user.is_active or not push_enabled(user, n.type):
                continue
            tokens = list(await db.scalars(select(DeviceToken.token).where(DeviceToken.user_id == user.id,
                                                                    DeviceToken.platform != VOIP_PLATFORM)))
            if not tokens:
                continue
            body = render(n, user.locale)
            data = {"type": n.type, "notification_id": str(n.id)}
            if n.photo_id:
                data["photo_id"] = str(n.photo_id)
            if n.actor:
                data["username"] = n.actor.username
            for k in ("community_slug", "contest_id", "comment_id", "conversation_id", "theme_id", "critique_id",
                      "event_id", "plan_id", "group_id", "call_id", "kind", "report_id", "target_type"):
                if k in (n.data or {}):
                    data[k] = str(n.data[k])
            if fcm is None:
                log.info("push (dev) -> %s: %s %s", user.username, body, data)
                continue
            sound = user_sound(user.notification_prefs)
            invalid = [t for t in tokens if not await fcm.send(t, "Photomunity", body, data, sound)]
            if invalid:
                await db.execute(delete(DeviceToken).where(DeviceToken.token.in_(invalid)))
        await db.commit()


async def push_direct(user_id: uuid.UUID, type_: str, actor_name: str, data: dict[str, str], params: dict | None = None) -> None:
    """Bildirim listesine yazılmayan anlık push (mesajlar gibi). Tercih ve cihaz kontrolü deliver() ile aynıdır."""
    fcm = get_fcm()
    async with database.SessionLocal() as db:
        user = await db.get(User, user_id)
        if not user or not user.is_active or not push_enabled(user, type_):
            return
        tokens = list(await db.scalars(select(DeviceToken.token).where(DeviceToken.user_id == user.id,
                                                                    DeviceToken.platform != VOIP_PLATFORM)))
        if not tokens:
            return
        template = TEXT[type_].get(user.locale) or TEXT[type_]["en"]
        body = template.format(actor=actor_name, **(params or {}))
        if fcm is None:
            log.info("push (dev) -> %s: %s %s", user.username, body, data)
            return
        sound = user_sound(user.notification_prefs)
        invalid = [t for t in tokens if not await fcm.send(t, "Photomunity", body, {"type": type_, **data}, sound)]
        if invalid:
            await db.execute(delete(DeviceToken).where(DeviceToken.token.in_(invalid)))
            await db.commit()
