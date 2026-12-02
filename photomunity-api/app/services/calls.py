"""Birebir görüntülü/sesli aramalar: LiveKit token'ları, durum geçişleri, arama geçmişi mesajı, push ve gerçek zamanlı olaylar.

Durum geçişleri koşullu UPDATE ile yapılır (WHERE status = <beklenen>); böylece API ile worker aynı aramayı aynı anda
sonlandırmaya çalışsa da yan etkiler (cevapsız bildirimi, sistem mesajı, oda silme) yalnız bir kez üretilir.
"""
import logging
import time
import uuid
from datetime import datetime, timedelta

import httpx
import jwt
from fastapi import BackgroundTasks
from sqlalchemy import or_, select, update
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.core import database
from app.core.config import get_settings
from app.core.security import as_aware, utcnow
from app.models import Call, Conversation, ConversationRead, DeviceToken, Message, User
from app.schemas import CallOut, UserCard
from app.services import apns, push
from app.services.notifications import deliver, notify
from app.services.realtime import hub

log = logging.getLogger("photomunity.calls")

RING_TIMEOUT = timedelta(seconds=40)
ACTIVE = ("ringing", "ongoing")
FINAL = ("ended", "declined", "missed", "cancelled")
# Arama durumu → sohbetteki arama geçmişi mesajının durumu
HISTORY_STATUS = {"ended": "completed", "missed": "missed", "declined": "declined", "cancelled": "cancelled"}
TOKEN_TTL = timedelta(hours=2)


# ---------- LiveKit ----------
def livekit_token(call_id: uuid.UUID, user: User) -> str:
    s = get_settings()
    now = int(time.time())
    return jwt.encode({
        "iss": s.livekit_api_key, "sub": str(user.id), "name": user.display_name or user.username,
        "nbf": now, "exp": now + int(TOKEN_TTL.total_seconds()),
        "video": {"room": str(call_id), "roomJoin": True, "canPublish": True, "canSubscribe": True},
    }, s.livekit_api_secret, algorithm="HS256")


def _admin_token(room: str) -> str:
    s = get_settings()
    now = int(time.time())
    return jwt.encode({"iss": s.livekit_api_key, "sub": "photomunity-api", "nbf": now, "exp": now + 60,
                       "video": {"room": room, "roomCreate": True, "roomAdmin": True}},
                      s.livekit_api_secret, algorithm="HS256")


async def delete_room(room: str) -> None:
    """Odayı kapatır (karşı taraf da düşer). En iyi çaba: hata yutulur."""
    s = get_settings()
    if not s.calls_enabled:
        return
    try:
        async with httpx.AsyncClient(timeout=3) as client:
            r = await client.post(f"{s.livekit_api_host.rstrip('/')}/twirp/livekit.RoomService/DeleteRoom",
                                  json={"room": room}, headers={"Authorization": f"Bearer {_admin_token(room)}"})
        if r.status_code >= 400 and r.status_code != 404:
            log.info("LiveKit DeleteRoom %s: %s", r.status_code, r.text[:200])
    except Exception:
        log.info("LiveKit DeleteRoom başarısız (oda: %s)", room, exc_info=True)


# ---------- Çıktı ----------
def duration_sec(call: Call) -> int | None:
    if call.status != "ended" or not call.answered_at or not call.ended_at:
        return None
    return max(0, int((as_aware(call.ended_at) - as_aware(call.answered_at)).total_seconds()))


def token_allowed(call: Call, viewer_id: uuid.UUID) -> bool:
    """Token yalnız odaya girmesi gereken katılımcıya: çalarken arayana, görüşme sürerken iki tarafa."""
    return call.status == "ongoing" or (call.status == "ringing" and viewer_id == call.caller_id)


async def call_out(db: AsyncSession, call: Call, viewer: User | None = None) -> CallOut:
    """viewer verilirse ve uygunsa (token_allowed) LiveKit token'ı eklenir; gerçek zamanlı olaylarda viewer verilmez."""
    users = {u.id: u for u in await db.scalars(select(User).where(User.id.in_((call.caller_id, call.callee_id))))}
    s = get_settings()
    token = None
    if viewer is not None and s.calls_enabled and token_allowed(call, viewer.id):
        token = livekit_token(call.id, viewer)
    return CallOut(
        id=call.id, conversation_id=call.conversation_id, kind=call.kind, status=call.status,
        caller=UserCard.model_validate(users[call.caller_id]), callee=UserCard.model_validate(users[call.callee_id]),
        created_at=call.created_at, answered_at=call.answered_at, ended_at=call.ended_at,
        duration_sec=duration_sec(call), url=s.livekit_url or None, token=token,
    )


# ---------- Yan etkiler ----------
class Effects(list):
    """Commit sonrası çalışacak işler: API'de BackgroundTasks'a eklenir, worker'da sırayla beklenir."""

    def add(self, fn, *args) -> None:
        self.append((fn, args))

    def schedule(self, background: BackgroundTasks) -> None:
        for fn, args in self:
            background.add_task(fn, *args)

    async def run(self) -> None:
        for fn, args in self:
            try:
                await fn(*args)
            except Exception:
                log.exception("Arama yan etkisi başarısız")


class Change:
    """Commit edilmeyi bekleyen bir durum değişikliği ve ürettiği kayıtlar."""

    def __init__(self, call: Call, message_id: uuid.UUID | None = None, notification_id: uuid.UUID | None = None):
        self.call, self.message_id, self.notification_id = call, message_id, notification_id


async def transition(db: AsyncSession, call: Call, status: str, now: datetime | None = None) -> Change | None:
    """Koşullu geçiş: arama hâlâ beklenen durumdaysa günceller (sonlanmada arama geçmişi mesajı ve cevapsız bildirimi
    de oturuma eklenir; commit çağırana aittir). Başka biri önce davrandıysa aramayı tazeler ve None döner."""
    now = now or utcnow()
    values: dict = {"status": status}
    if status == "ongoing":
        values["answered_at"] = now
    else:
        values["ended_at"] = now
    res = await db.execute(update(Call).where(Call.id == call.id, Call.status == call.status).values(**values)
                           .execution_options(synchronize_session=False))
    await db.refresh(call)
    if res.rowcount != 1:
        return None
    if status not in FINAL:
        return Change(call)

    conv = await db.get(Conversation, call.conversation_id)
    msg = Message(id=uuid.uuid4(), conversation_id=call.conversation_id, sender_id=call.caller_id, created_at=now, system={
        "code": "call", "actor_id": str(call.caller_id), "target_id": None, "name": None,
        "call": {"kind": call.kind, "status": HISTORY_STATUS[status], "duration_sec": duration_sec(call)}})
    db.add(msg)
    if conv is not None:
        conv.last_message_at = now
    if status in ("ended", "declined"):
        # Konuşulan ya da bilerek reddedilen arama aranan için "okunmamış" sayılmaz (arayan için zaten sayılmaz)
        read = await db.get(ConversationRead, (call.conversation_id, call.callee_id))
        if read:
            if as_aware(read.last_read_at) < as_aware(now):
                read.last_read_at = now
        else:
            db.add(ConversationRead(conversation_id=call.conversation_id, user_id=call.callee_id, last_read_at=now))
    n = None
    if status == "missed":
        n = await notify(db, user_id=call.callee_id, type="call_missed", actor_id=call.caller_id,
                         data={"conversation_id": str(call.conversation_id), "call_id": str(call.id), "kind": call.kind})
    return Change(call, msg.id, n.id if n else None)


async def expire_stale(db: AsyncSession, user_ids: list[uuid.UUID] | None = None, now: datetime | None = None) -> list[Change]:
    """40 saniyedir çalan aramaları cevapsıza çevirir (user_ids verilirse yalnız onların aramaları). Commit çağırana aittir."""
    now = now or utcnow()
    q = select(Call).where(Call.status == "ringing", Call.created_at <= now - RING_TIMEOUT)
    if user_ids is not None:
        q = q.where(or_(Call.caller_id.in_(user_ids), Call.callee_id.in_(user_ids)))
    changes = []
    for call in list(await db.scalars(q)):
        ch = await transition(db, call, "missed", now)
        if ch:
            changes.append(ch)
    return changes


async def effects_for(db: AsyncSession, changes: list[Change]) -> Effects:
    """Commit sonrası çağrılır: gerçek zamanlı olaylar, push'lar, oda silme ve bildirim teslimi."""
    from app.api.v1.messaging import _message_outs

    eff = Effects()
    for ch in changes:
        call = ch.call
        both = [call.caller_id, call.callee_id]
        out = await call_out(db, call)
        eff.add(hub.publish, both, {"type": "call", "call": out.model_dump(mode="json")})
        if call.status == "ringing":
            eff.add(push_incoming, call.id)
        else:
            # Aranan kişinin diğer Android cihazları çalmayı bıraksın (cevaplandı / iptal / cevapsız / reddedildi)
            if call.status in ("ongoing", "cancelled", "missed", "declined"):
                eff.add(push_call_ended, call.callee_id, call.id)
            if call.status in FINAL:
                eff.add(delete_room, str(call.id))
        if ch.message_id:
            msg = await db.scalar(select(Message).where(Message.id == ch.message_id).options(selectinload(Message.photo)))
            conv = await db.get(Conversation, call.conversation_id)
            caller = await db.get(User, call.caller_id)
            [mout] = await _message_outs(db, [msg], caller)
            eff.add(hub.publish, both, {"type": "message", "conversation_id": str(call.conversation_id),
                                        "status": conv.status if conv else "accepted", "message": mout.model_dump(mode="json")})
        if ch.notification_id:
            eff.add(deliver, [ch.notification_id])
    return eff


async def expire_tick() -> int:
    """Worker: süresi dolan tüm çalan aramaları cevapsız yapar. Sonlanan arama sayısını döner."""
    async with database.SessionLocal() as db:
        changes = await expire_stale(db)
        if not changes:
            return 0
        await db.commit()
        eff = await effects_for(db, changes)
    await eff.run()
    return len(changes)


# ---------- Push ----------
async def _tokens(db: AsyncSession, user_id: uuid.UUID, platform: str) -> list[str]:
    return list(await db.scalars(select(DeviceToken.token).where(DeviceToken.user_id == user_id, DeviceToken.platform == platform)))


async def _drop(db: AsyncSession, tokens: list[str]) -> None:
    if tokens:
        from sqlalchemy import delete

        await db.execute(delete(DeviceToken).where(DeviceToken.token.in_(tokens)))
        await db.commit()


async def push_incoming(call_id: uuid.UUID) -> None:
    """Gelen arama: iOS'a APNs VoIP (CallKit), Android'e yalnız veri içeren yüksek öncelikli FCM."""
    async with database.SessionLocal() as db:
        call = await db.get(Call, call_id)
        if not call or call.status != "ringing":
            return
        caller = await db.get(User, call.caller_id)
        info = {"call_id": str(call.id), "caller_name": caller.display_name or caller.username,
                "caller_username": caller.username, "caller_avatar": caller.avatar_url, "kind": call.kind,
                "conversation_id": str(call.conversation_id)}

        voip = await _tokens(db, call.callee_id, push.VOIP_PLATFORM)
        if voip:
            payload = {"aps": {}, **info, "id": str(call.id), "nameCaller": info["caller_name"],
                       "handle": caller.username, "isVideo": call.kind == "video"}
            client = apns.get_apns()
            if client is None:
                log.info("VoIP push (dev) -> %s: %s", call.callee_id, payload)
            else:
                await _drop(db, [t for t in voip if not await client.send_voip(t, payload)])

        android = await _tokens(db, call.callee_id, "android")
        if android:
            data = {"type": "call_incoming", **{k: v or "" for k, v in info.items()}}
            fcm = push.get_fcm()
            if fcm is None:
                log.info("call push (dev) -> %s: %s", call.callee_id, data)
            else:
                await _drop(db, [t for t in android if not await fcm.send_data(t, data)])


async def push_call_ended(user_id: uuid.UUID, call_id: uuid.UUID) -> None:
    """Android'de çalan arama ekranını kapatır. iOS bunu gerçek zamanlı olaydan / GET ile öğrenir (VoIP kullanılmaz)."""
    async with database.SessionLocal() as db:
        android = await _tokens(db, user_id, "android")
        if not android:
            return
        data = {"type": "call_ended", "call_id": str(call_id)}
        fcm = push.get_fcm()
        if fcm is None:
            log.info("call push (dev) -> %s: %s", user_id, data)
            return
        await _drop(db, [t for t in android if not await fcm.send_data(t, data)])
