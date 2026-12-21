import uuid
from datetime import datetime, timedelta

import jwt
from fastapi import APIRouter, BackgroundTasks, Depends, Query, Request, Response, WebSocket, WebSocketDisconnect
from starlette.concurrency import run_in_threadpool
from sqlalchemy import and_, delete, func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload

from app.api.deps import get_current_user
from app.api.v1.photos import _cards
from app.core import database
from app.core.config import get_settings
from app.core.database import get_db, insert_ignore, upsert
from app.core.errors import AppError, request_locale
from app.core.security import as_aware, decode_token, utcnow
from app.models import Block, Conversation, ConversationRead, Message, MessageReaction, Photo, PhotoStatus, Report, User
from app.schemas import (
    ConversationOut, GifOut, ImageVariant, LocationIn, MessageIn, MessageOut, MessagePage, MessageEditIn, MessageQuote, MessagesDeleteIn,
    MessagesDeletedOut, PinIn, PinnedOut, ReactionIn,
    ReactionOut, StartConversationIn, SystemEventOut, UserCard,
)
from app.services import giphy, storage
from app.services.profanity import contains_profanity
from app.services.moderation import moderate
from app.services.profile_images import NEWS_LONG_EDGE, ProfileImageError, process_news_image
from app.services.notifications import deliver as notify_deliver, notify, push_direct
from app.services.ratelimit import rate_limit
from app.services.realtime import hub

router = APIRouter(tags=["messaging"])
PENDING_LIMIT = 3  # istek kabul edilene kadar gönderilebilecek mesaj


def _pair(a: uuid.UUID, b: uuid.UUID) -> tuple[uuid.UUID, uuid.UUID]:
    return (a, b) if str(a) < str(b) else (b, a)


async def _blocked(db: AsyncSession, a: uuid.UUID, b: uuid.UUID) -> bool:
    return bool(await db.scalar(select(Block.blocker_id).where(or_(
        and_(Block.blocker_id == a, Block.blocked_id == b), and_(Block.blocker_id == b, Block.blocked_id == a)))))


async def _conversation(db: AsyncSession, cid: uuid.UUID, user: User) -> Conversation:
    c = await db.get(Conversation, cid)
    if not c or user.id not in (c.user_low_id, c.user_high_id):
        raise AppError(404, "not_found")
    # Reddedilmiş istek alıcıdan gizlenir
    if c.status == "declined" and c.requested_by != user.id:
        raise AppError(404, "not_found")
    return c


def _kind(m: Message) -> str:
    if m.deleted_at is not None:
        return "deleted"
    if m.system:
        return "system"
    if m.image:
        return "image"
    if m.gif:
        return "gif"
    if m.photo_id:
        return "photo"
    if m.latitude is not None:
        return "location"
    return "text"


async def _message_outs(db: AsyncSession, messages: list[Message], viewer: User) -> list[MessageOut]:
    photos = [m.photo for m in messages if m.photo is not None and m.photo.status == PhotoStatus.published and not m.photo.hidden]
    if photos:
        # selectinload ile gelen fotoğrafların sahiplerini yükle
        ids = [p.id for p in photos]
        photos = list(await db.scalars(select(Photo).where(Photo.id.in_(ids)).options(selectinload(Photo.user))))
    cards = {c.id: c for c in await _cards(db, photos, viewer)} if photos else {}
    reply_ids = {m.reply_to_id for m in messages if m.reply_to_id}
    replies = {r.id: r for r in await db.scalars(select(Message).where(Message.id.in_(reply_ids)))} if reply_ids else {}
    # Grup mesajlarında gönderen ve sistem olayındaki kişiler kart olarak döner
    user_ids: set[uuid.UUID] = set()
    for m in messages:
        if m.group_id:
            user_ids.add(m.sender_id)
        for k in ("actor_id", "target_id"):  # birebirde de sistem mesajı olabilir (arama geçmişi)
            if (m.system or {}).get(k):
                user_ids.add(uuid.UUID(m.system[k]))
    users = {u.id: UserCard.model_validate(u) for u in await db.scalars(select(User).where(User.id.in_(user_ids)))} if user_ids else {}

    def card(v: str | None) -> UserCard | None:
        return users.get(uuid.UUID(v)) if v else None

    mids = [m.id for m in messages]
    reactions: dict[uuid.UUID, list[ReactionOut]] = {}
    if mids:
        for r in await db.scalars(select(MessageReaction).where(MessageReaction.message_id.in_(mids))
                                  .order_by(MessageReaction.created_at)):
            reactions.setdefault(r.message_id, []).append(ReactionOut(user_id=r.user_id, emoji=r.emoji))
    out = []
    for m in messages:
        q = replies.get(m.reply_to_id) if m.reply_to_id else None
        out.append(MessageOut(
            id=m.id, conversation_id=m.conversation_id, group_id=m.group_id, kind=_kind(m), sender_id=m.sender_id,
            sender=users.get(m.sender_id) if m.group_id else None,
            system=SystemEventOut(code=m.system["code"], actor=card(m.system.get("actor_id")), target=card(m.system.get("target_id")),
                                  name=m.system.get("name"), call=m.system.get("call"),
                                  message_id=m.system.get("message_id")) if m.system else None,
            body=m.body, created_at=m.created_at, edited_at=m.edited_at,
            photo=cards.get(m.photo_id) if m.photo_id else None,
            location=LocationIn(latitude=m.latitude, longitude=m.longitude, name=m.location_name) if m.latitude is not None else None,
            reply_to=MessageQuote(id=q.id, sender_id=q.sender_id, kind=_kind(q),
                                  preview=None if q.deleted_at else (q.body or "")[:140] or None) if q else None,
            image=ImageVariant(url=storage.public_url(m.image["key"]), width=m.image["width"], height=m.image["height"]) if m.image else None,
            gif=GifOut(**m.gif) if m.gif else None,
            reactions=reactions.get(m.id, []),
        ))
    return out


async def _last_read(db: AsyncSession, cid: uuid.UUID, user_id: uuid.UUID) -> datetime | None:
    return await db.scalar(select(ConversationRead.last_read_at).where(
        ConversationRead.conversation_id == cid, ConversationRead.user_id == user_id))


PIN_CODES = ("pinned", "unpinned")


async def _unread(db: AsyncSession, c: Conversation, user_id: uuid.UUID) -> int:
    last = await _last_read(db, c.id, user_id)
    # Sabitleme sistem mesajları okunmamış sayılmaz (arama geçmişi sayılır)
    q = select(func.count()).select_from(Message).where(
        Message.conversation_id == c.id, Message.sender_id != user_id, Message.deleted_at.is_(None),
        or_(Message.system.is_(None), Message.system["code"].as_string().not_in(PIN_CODES)))
    if last:
        q = q.where(Message.created_at > last)
    return await db.scalar(q) or 0


async def _unread_counts(db: AsyncSession, cids: list[uuid.UUID], user_id: uuid.UUID) -> dict[uuid.UUID, int]:
    """_unread'in toplu hâli: sohbet başına okunmamış sayısı, tek gruplu sorguda (sık yoklanan uçlar için)."""
    if not cids:
        return {}
    read = and_(ConversationRead.conversation_id == Message.conversation_id, ConversationRead.user_id == user_id)
    q = (select(Message.conversation_id, func.count()).select_from(Message).outerjoin(ConversationRead, read)
         .where(Message.conversation_id.in_(cids), Message.sender_id != user_id, Message.deleted_at.is_(None),
                or_(Message.system.is_(None), Message.system["code"].as_string().not_in(PIN_CODES)),
                or_(ConversationRead.last_read_at.is_(None), Message.created_at > ConversationRead.last_read_at))
         .group_by(Message.conversation_id))
    return dict((await db.execute(q)).all())


async def pinned_outs(db: AsyncSession, owners: list, viewer: User,
                      visible_from: dict[uuid.UUID, datetime | None] | None = None) -> dict[uuid.UUID, PinnedOut]:
    """Sohbet/grup satırlarının sabitlenmiş mesajları, toplu sorgularla: {satır id: PinnedOut}. Silinmiş mesaj,
    hesabı silinmiş sabitleyen ya da visible_from'a göre izleyicinin göremediği (katılmadan önceki) mesaj dönmez;
    visible_from'da değeri None olan satırın sabitlemesi gösterilmez (davetli)."""
    owners = [o for o in owners if o.pinned_message_id and o.pinned_by_id]
    if not owners:
        return {}
    msgs = {m.id: m for m in await db.scalars(
        select(Message).where(Message.id.in_({o.pinned_message_id for o in owners}), Message.deleted_at.is_(None),
                              Message.system.is_(None)).options(selectinload(Message.photo)))}
    if not msgs:
        return {}
    users = {u.id: u for u in await db.scalars(select(User).where(User.id.in_({o.pinned_by_id for o in owners})))}
    outs = {o.id: o for o in await _message_outs(db, list(msgs.values()), viewer)}
    result = {}
    for o in owners:
        m, by = msgs.get(o.pinned_message_id), users.get(o.pinned_by_id)
        if not m or not by:
            continue
        if visible_from is not None and o.id in visible_from:
            since = visible_from[o.id]
            if since is None or as_aware(m.created_at) < as_aware(since):
                continue
        result[o.id] = PinnedOut(message=outs[m.id], pinned_by=UserCard.model_validate(by), pinned_at=o.pinned_at)
    return result


def clear_pin(owner, message_ids) -> bool:
    """Herkesten silinen mesaj sabitliyse sabitlemeyi kaldırır (commit çağırana aittir). Kaldırdıysa True."""
    if owner.pinned_message_id is not None and owner.pinned_message_id in set(message_ids):
        owner.pinned_message_id = owner.pinned_by_id = owner.pinned_at = None
        return True
    return False


_LOAD = object()


async def _conversation_out(db: AsyncSession, c: Conversation, user: User, pinned=_LOAD) -> ConversationOut:
    if pinned is _LOAD:
        pinned = (await pinned_outs(db, [c], user)).get(c.id)
    other = await db.get(User, c.other(user.id))
    last = await db.scalar(select(Message).where(Message.conversation_id == c.id, Message.deleted_at.is_(None))
                           .order_by(Message.created_at.desc())
                           .options(selectinload(Message.photo)).limit(1))
    [last_out] = await _message_outs(db, [last], user) if last else [None]
    return ConversationOut(
        id=c.id, other=UserCard.model_validate(other), status=c.status,
        is_request_to_me=c.status == "request" and c.requested_by != user.id,
        last_message=last_out, unread=await _unread(db, c, user.id), last_message_at=c.last_message_at,
        other_last_read_at=await _last_read(db, c.id, other.id), pinned=pinned,
    )


async def _conversation_outs(db: AsyncSession, rows: list[Conversation], user: User, pins: dict) -> list[ConversationOut]:
    """Sohbet listesi için _conversation_out'un toplu hâli: karşı taraflar, son mesajlar, okunmamış sayıları ve
    okundu bilgileri sohbet sayısından bağımsız, sabit sayıda sorguyla yüklenir."""
    if not rows:
        return []
    cids = [c.id for c in rows]
    others = {u.id: u for u in await db.scalars(select(User).where(User.id.in_({c.other(user.id) for c in rows})))}
    rn = func.row_number().over(partition_by=Message.conversation_id, order_by=Message.created_at.desc()).label("rn")
    sub = select(Message.id, rn).where(Message.conversation_id.in_(cids), Message.deleted_at.is_(None)).subquery()
    lasts = list(await db.scalars(select(Message).where(Message.id.in_(select(sub.c.id).where(sub.c.rn == 1)))
                                  .options(selectinload(Message.photo))))
    last_outs = {m.conversation_id: o for m, o in zip(lasts, await _message_outs(db, lasts, user))}
    unread = await _unread_counts(db, cids, user.id)
    reads = {(r.conversation_id, r.user_id): r.last_read_at for r in await db.scalars(
        select(ConversationRead).where(ConversationRead.conversation_id.in_(cids), ConversationRead.user_id != user.id))}
    out = []
    for c in rows:
        other = others[c.other(user.id)]
        out.append(ConversationOut(
            id=c.id, other=UserCard.model_validate(other), status=c.status,
            is_request_to_me=c.status == "request" and c.requested_by != user.id,
            last_message=last_outs.get(c.id), unread=unread.get(c.id, 0), last_message_at=c.last_message_at,
            other_last_read_at=reads.get((c.id, other.id)), pinned=pins.get(c.id),
        ))
    return out


def _visible_to(user_id: uuid.UUID):
    blocked = select(Block.blocked_id).where(Block.blocker_id == user_id)
    blockers = select(Block.blocker_id).where(Block.blocked_id == user_id)
    return and_(
        or_(Conversation.user_low_id == user_id, Conversation.user_high_id == user_id),
        Conversation.user_low_id.not_in(blocked), Conversation.user_high_id.not_in(blocked),
        Conversation.user_low_id.not_in(blockers), Conversation.user_high_id.not_in(blockers),
    )


@router.get("/conversations", response_model=list[ConversationOut])
async def list_conversations(folder: str = Query("inbox", pattern="^(inbox|requests)$"), limit: int = Query(50, le=100),
                             user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    q = select(Conversation).where(_visible_to(user.id))
    if folder == "requests":
        q = q.where(Conversation.status == "request", Conversation.requested_by != user.id)
    else:
        q = q.where(or_(Conversation.status == "accepted", Conversation.requested_by == user.id))
    rows = list(await db.scalars(q.order_by(Conversation.last_message_at.desc()).limit(limit)))
    pins = await pinned_outs(db, rows, user)
    return await _conversation_outs(db, rows, user, pins)


@router.get("/messages/unread-count")
async def unread_count(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    inbox = requests = 0
    convs = list(await db.scalars(select(Conversation).where(_visible_to(user.id), Conversation.status != "declined")))
    counts = await _unread_counts(db, [c.id for c in convs], user.id)
    for c in convs:
        n = counts.get(c.id, 0)
        if c.status == "request" and c.requested_by != user.id:
            requests += 1 if n else 0
        else:
            inbox += n
    from app.api.v1.groups import group_unread_counts

    groups, group_invites = await group_unread_counts(db, user.id)
    # groups: aktif gruplardaki okunmamış mesaj toplamı; group_invites: bekleyen grup davetleri
    return {"inbox": inbox, "requests": requests, "groups": groups, "group_invites": group_invites}


async def validate_content(db: AsyncSession, body: MessageIn) -> str:
    """Birebir ve grup mesajlarında ortak içerik denetimi: boş mesaj, küfür, paylaşılabilir fotoğraf. Metni döner."""
    text = (body.body or "").strip()
    if not text and not body.photo_id and not body.location and not body.image_key and not body.gif:
        raise AppError(422, "empty_message")
    if contains_profanity(text):
        raise AppError(422, "message_profanity")
    if body.photo_id:
        photo = await db.get(Photo, body.photo_id)
        if not photo or photo.status != PhotoStatus.published or photo.hidden:
            raise AppError(422, "photo_not_eligible")
    return text


async def build_message(db: AsyncSession, background: BackgroundTasks, sender: User, body: MessageIn, text: str, *,
                        conversation_id: uuid.UUID | None = None, group_id: uuid.UUID | None = None,
                        visible_from: datetime | None = None) -> Message:
    """Yanıt hedefi, GIF ve görseli hazırlayıp mesajı oturuma ekler (commit çağırana aittir)."""
    if body.reply_to_id:
        target = await db.get(Message, body.reply_to_id)
        if (not target or target.deleted_at is not None or target.system
                or target.conversation_id != conversation_id or target.group_id != group_id
                or (visible_from is not None and as_aware(target.created_at) < as_aware(visible_from))):
            raise AppError(404, "not_found")
    gif = await giphy.fetch(body.gif.id, body.gif.kind) if body.gif else None
    prefix = f"photos/messages/{conversation_id}" if conversation_id else f"photos/groups/{group_id}/messages"
    image = await message_image(prefix, sender, body.image_key, background) if body.image_key else None
    msg = Message(conversation_id=conversation_id, group_id=group_id, sender_id=sender.id, body=text or None,
                  photo_id=body.photo_id,
                  latitude=body.location.latitude if body.location else None,
                  longitude=body.location.longitude if body.location else None,
                  location_name=body.location.name if body.location else None,
                  reply_to_id=body.reply_to_id, image=image, gif=gif)
    db.add(msg)
    return msg


def preview_text(text: str, msg: Message) -> str:
    return text[:80] if text else ("📷" if msg.photo_id or msg.image else "GIF" if msg.gif else "📍")


async def _send(db: AsyncSession, background: BackgroundTasks, c: Conversation, sender: User, body: MessageIn) -> MessageOut:
    text = await validate_content(db, body)
    other_id = c.other(sender.id)
    if await _blocked(db, sender.id, other_id):
        raise AppError(403, "cannot_message")

    notify_type = "new_message"
    if c.status == "declined" and sender.id == c.requested_by:
        sent = await db.scalar(select(func.count()).select_from(Message).where(Message.conversation_id == c.id))
        if sent >= PENDING_LIMIT:
            raise AppError(429, "request_pending")
    if c.status == "request":
        if sender.id == c.requested_by:
            sent = await db.scalar(select(func.count()).select_from(Message).where(Message.conversation_id == c.id))
            if sent >= PENDING_LIMIT:
                raise AppError(429, "request_pending")
            notify_type = "message_request" if sent == 0 else ""
        else:
            c.status = "accepted"  # alıcının yanıtı isteği kabul etmek demektir
    deliver = c.status != "declined"  # reddedilmiş istekte mesaj saklanır ama alıcıya ulaşmaz

    msg = await build_message(db, background, sender, body, text, conversation_id=c.id)
    c.last_message_at = utcnow()
    await _mark_read(db, c.id, sender.id)
    await db.commit()
    msg = await db.scalar(select(Message).where(Message.id == msg.id).options(selectinload(Message.photo)))
    [out] = await _message_outs(db, [msg], sender)

    recipients = [sender.id] + ([other_id] if deliver else [])
    background.add_task(hub.publish, recipients, {"type": "message", "conversation_id": str(c.id), "status": c.status,
                                                  "message": out.model_dump(mode="json")})
    if deliver and notify_type:
        preview = preview_text(text, msg)
        if notify_type == "message_request":
            # İstek bildirim listesine de yazılır (push kapalı/çalışmıyorsa da görülsün); push deliver() ile gider
            n = await notify(db, user_id=other_id, type="message_request", actor_id=sender.id,
                             data={"conversation_id": str(c.id), "preview": preview})
            await db.commit()
            if n:
                background.add_task(notify_deliver, [n.id])
        else:
            background.add_task(push_direct, other_id, notify_type, sender.display_name,
                                {"conversation_id": str(c.id), "username": sender.username}, {"preview": preview})
    return out


async def message_image(prefix: str, sender: User, key: str, background: BackgroundTasks) -> dict:
    """Galeriden/kameradan yüklenen görsel: kırpılmaz, uzun kenar en fazla 2048 px, WebP, EXIF'siz, denetimden geçer.
    Yalnız bu sohbette gösterilir; adresi tahmin edilemez."""
    if not key.startswith(f"uploads/{sender.id}/") or ".." in key:
        raise AppError(400, "invalid_key")
    try:
        data = await run_in_threadpool(storage.get_object, key)
    except Exception:
        raise AppError(400, "storage_missing")
    background.add_task(run_in_threadpool, storage.delete_objects, [key])
    try:
        # Sohbet görselinde alt sınır yok (çıkartma, ekran görüntüsü, küçük görseller de gönderilebilsin)
        webp, w, h = await run_in_threadpool(process_news_image, data, NEWS_LONG_EDGE, 1)
    except ProfileImageError as e:
        raise AppError(422, e.code)
    if not (await run_in_threadpool(moderate, webp)).safe:
        raise AppError(422, "inappropriate_content")
    new_key = f"{prefix}/{uuid.uuid4().hex}.webp"
    await run_in_threadpool(storage.put_object, new_key, webp, "image/webp")
    return {"key": new_key, "width": w, "height": h}


async def _mark_read(db: AsyncSession, cid: uuid.UUID, user_id: uuid.UUID) -> None:
    row = await db.get(ConversationRead, (cid, user_id))
    if row:
        row.last_read_at = utcnow()
    else:
        db.add(ConversationRead(conversation_id=cid, user_id=user_id, last_read_at=utcnow()))


@router.post("/conversations", response_model=ConversationOut, status_code=201,
             dependencies=[rate_limit("conversation_start", 20, 86400, by="user")])
async def start_conversation(body: StartConversationIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                             db: AsyncSession = Depends(get_db)):
    """Var olan sohbete yazar ya da yenisini başlatır. Yeni sohbet yalnızca herkese açık profillere başlatılabilir."""
    other = await db.scalar(select(User).where(User.username == body.username.lower(), User.is_active.is_(True)))
    if not other or other.id == user.id:
        raise AppError(404, "not_found")
    low, high = _pair(user.id, other.id)
    c = await db.scalar(select(Conversation).where(Conversation.user_low_id == low, Conversation.user_high_id == high))
    if c is None:
        if not other.is_public or await _blocked(db, user.id, other.id):
            raise AppError(403, "cannot_message")
        c = Conversation(id=uuid.uuid4(), user_low_id=low, user_high_id=high, requested_by=user.id, status="request")
        db.add(c)
        await db.flush()
    await _send(db, background, c, user, body)
    return await _conversation_out(db, c, user)


@router.get("/conversations/with/{username}", response_model=ConversationOut | None)
async def conversation_with(username: str, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    other = await db.scalar(select(User).where(User.username == username.lower()))
    if not other:
        raise AppError(404, "not_found")
    low, high = _pair(user.id, other.id)
    c = await db.scalar(select(Conversation).where(Conversation.user_low_id == low, Conversation.user_high_id == high))
    if not c or (c.status == "declined" and c.requested_by != user.id):
        return None
    return await _conversation_out(db, c, user)


@router.get("/conversations/{cid}", response_model=ConversationOut)
async def get_conversation(cid: uuid.UUID, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    return await _conversation_out(db, await _conversation(db, cid, user), user)


@router.get("/conversations/{cid}/messages", response_model=MessagePage)
async def list_messages(cid: uuid.UUID, before: datetime | None = None, limit: int = Query(40, le=100),
                        user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    c = await _conversation(db, cid, user)
    q = (select(Message).where(Message.conversation_id == c.id, Message.deleted_at.is_(None))
         .options(selectinload(Message.photo)))
    if before:
        q = q.where(Message.created_at < before)
    rows = list(await db.scalars(q.order_by(Message.created_at.desc()).limit(limit + 1)))
    page = rows[:limit]
    return MessagePage(items=list(reversed(await _message_outs(db, page, user))),
                       next_cursor=page[-1].created_at.isoformat() if len(rows) > limit else None)


@router.post("/conversations/{cid}/messages", response_model=MessageOut, status_code=201,
             dependencies=[rate_limit("message", 60, 60, by="user")])
async def send_message(cid: uuid.UUID, body: MessageIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                       db: AsyncSession = Depends(get_db)):
    return await _send(db, background, await _conversation(db, cid, user), user, body)


@router.post("/conversations/{cid}/accept", response_model=ConversationOut)
async def accept(cid: uuid.UUID, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    c = await _conversation(db, cid, user)
    if c.status == "request" and c.requested_by != user.id:
        c.status = "accepted"
        await db.commit()
    return await _conversation_out(db, c, user)


@router.post("/conversations/{cid}/decline", status_code=204)
async def decline(cid: uuid.UUID, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    c = await _conversation(db, cid, user)
    if c.status == "request" and c.requested_by != user.id:
        c.status = "declined"  # gönderen bilgilendirilmez; istek alıcıdan kaybolur
        await db.commit()
    return Response(status_code=204)


@router.post("/conversations/{cid}/read", status_code=204)
async def mark_read(cid: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                    db: AsyncSession = Depends(get_db)):
    c = await _conversation(db, cid, user)
    await _mark_read(db, c.id, user.id)
    await db.commit()
    background.add_task(hub.publish, [c.other(user.id)], {"type": "read", "conversation_id": str(c.id), "at": utcnow().isoformat()})
    return Response(status_code=204)


# ---------- Tepkiler ----------
async def reactions_of(db: AsyncSession, message_id: uuid.UUID) -> list[ReactionOut]:
    rows = await db.scalars(select(MessageReaction).where(MessageReaction.message_id == message_id).order_by(MessageReaction.created_at))
    return [ReactionOut(user_id=r.user_id, emoji=r.emoji) for r in rows]


async def set_reaction(db: AsyncSession, m: Message, user_id: uuid.UUID, emoji: str | None) -> None:
    """emoji None ise tepkiyi kaldırır. Commit eder."""
    if emoji is None:
        await db.execute(delete(MessageReaction).where(MessageReaction.message_id == m.id, MessageReaction.user_id == user_id))
    else:
        # Tek ifadede ekle-ya da-değiştir: hızlı art arda dokunuşlar benzersizlik hatası vermez
        await upsert(db, MessageReaction, ["message_id", "user_id"], update=["emoji"],
                     message_id=m.id, user_id=user_id, emoji=emoji)
    await db.commit()


async def soft_delete(db: AsyncSession, rows: list[Message]) -> list[str]:
    """Herkesten silme: deleted_at işaretlenir, içerik temizlenir (şikâyet edilmişse denetim için korunur), tepkiler
    silinir. Commit eder; silinecek depolama anahtarlarını döner."""
    rows = [m for m in rows if m.deleted_at is None]
    if not rows:
        return []
    reported = set(await db.scalars(select(Report.target_id).where(
        Report.target_type == "message", Report.target_id.in_([m.id for m in rows]))))
    keys = []
    now = utcnow()
    for m in rows:
        m.deleted_at = now
        if m.id in reported:
            continue  # şikâyet incelemesi için içerik korunur (kimseye gösterilmez)
        if m.image:
            keys.append(m.image["key"])
        m.body, m.image, m.gif, m.photo_id = None, None, None, None
        m.latitude = m.longitude = m.location_name = None
    await db.execute(delete(MessageReaction).where(MessageReaction.message_id.in_([m.id for m in rows])))
    await db.commit()
    return keys


async def _publish_reactions(db: AsyncSession, background: BackgroundTasks, c: Conversation, m: Message) -> list[ReactionOut]:
    reactions = await reactions_of(db, m.id)
    background.add_task(hub.publish, [c.user_low_id, c.user_high_id], {
        "type": "reaction", "conversation_id": str(c.id), "message_id": str(m.id),
        "reactions": [r.model_dump(mode="json") for r in reactions]})
    return reactions


async def _message(db: AsyncSession, cid: uuid.UUID, mid: uuid.UUID, user: User) -> tuple[Conversation, Message]:
    c = await _conversation(db, cid, user)
    m = await db.get(Message, mid)
    if not m or m.conversation_id != c.id or m.deleted_at is not None:
        raise AppError(404, "not_found")
    if await _blocked(db, user.id, c.other(user.id)):
        raise AppError(403, "cannot_message")
    return c, m


# Gönderilen mesaj bu süre içinde düzenlenebilir (WhatsApp/Instagram gibi)
EDIT_WINDOW = timedelta(minutes=15)


async def apply_edit(m: Message, user: User, body: MessageEditIn) -> None:
    """Mesaj metnini düzenler: yalnız gönderen, yalnız metni olan (sistem olmayan, silinmemiş) mesaj, süre içinde.
    Ek (fotoğraf/görsel/GIF/konum) varsa metin boşaltılabilir; yalnız metinse boş olamaz. Küfür denetimi uygulanır."""
    if m.sender_id != user.id or m.system or m.deleted_at is not None:
        raise AppError(403, "cannot_edit_message")
    if utcnow() - as_aware(m.created_at) > EDIT_WINDOW:
        raise AppError(409, "edit_window_passed")
    text = body.body.strip()
    has_attachment = bool(m.photo_id or m.image or m.gif or m.latitude is not None)
    if not text and not has_attachment:
        raise AppError(422, "empty_message")
    if not m.body and not text:
        return
    if contains_profanity(text):
        raise AppError(422, "message_profanity")
    if text == (m.body or ""):
        return
    m.body = text or None
    m.edited_at = utcnow()


@router.patch("/conversations/{cid}/messages/{mid}", response_model=MessageOut,
              dependencies=[rate_limit("message_edit", 60, 60, by="user")])
async def edit_message(cid: uuid.UUID, mid: uuid.UUID, body: MessageEditIn, background: BackgroundTasks,
                       user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    c, m = await _message(db, cid, mid, user)
    await apply_edit(m, user, body)
    await db.commit()
    m = await db.scalar(select(Message).where(Message.id == m.id).options(selectinload(Message.photo)))
    [out] = await _message_outs(db, [m], user)
    background.add_task(hub.publish, [c.user_low_id, c.user_high_id], {
        "type": "message_edited", "conversation_id": str(c.id), "message": out.model_dump(mode="json")})
    if c.pinned_message_id == m.id:
        await _publish_pin(db, background, c, user)
    return out


@router.post("/conversations/{cid}/messages/delete", response_model=MessagesDeletedOut,
             dependencies=[rate_limit("message_delete", 60, 60, by="user")])
async def delete_messages(cid: uuid.UUID, body: MessagesDeleteIn, background: BackgroundTasks,
                          user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Kendi mesajlarını herkesten siler (tek tek ya da seçerek toplu). İki taraf da artık görmez."""
    c = await _conversation(db, cid, user)
    ids = list(dict.fromkeys(body.ids))
    rows = list(await db.scalars(select(Message).where(Message.id.in_(ids), Message.conversation_id == c.id)))
    if len(rows) != len(ids):
        raise AppError(404, "not_found")
    if any(m.sender_id != user.id or m.system for m in rows):
        raise AppError(403, "cannot_delete_message")
    unpinned = clear_pin(c, ids)  # soft_delete commit eder
    keys = await soft_delete(db, rows)
    if keys:
        background.add_task(storage.delete_objects, keys)
    deleted = [str(i) for i in ids]
    background.add_task(hub.publish, [c.user_low_id, c.user_high_id],
                        {"type": "messages_deleted", "conversation_id": str(c.id), "ids": deleted})
    if unpinned:
        await _publish_pin(db, background, c, user)
    return MessagesDeletedOut(ids=ids)


# ---------- Sabitleme ----------
async def _publish_pin(db: AsyncSession, background: BackgroundTasks, c: Conversation, user: User,
                       pinned=_LOAD) -> PinnedOut | None:
    if pinned is _LOAD:
        pinned = (await pinned_outs(db, [c], user)).get(c.id)
    background.add_task(hub.publish, [c.user_low_id, c.user_high_id], {
        "type": "pinned", "conversation_id": str(c.id), "pinned": pinned.model_dump(mode="json") if pinned else None})
    return pinned


async def _pin_system(db: AsyncSession, background: BackgroundTasks, c: Conversation, user: User, code: str,
                      message_id: uuid.UUID) -> None:
    """"X bir mesajı sabitledi / sabitlemeyi kaldırdı" sistem mesajını ekler, commit eder ve yayınlar."""
    now = utcnow()
    msg = Message(id=uuid.uuid4(), conversation_id=c.id, sender_id=user.id, created_at=now, system={
        "code": code, "actor_id": str(user.id), "target_id": None, "name": None, "message_id": str(message_id)})
    db.add(msg)
    c.last_message_at = now
    await db.commit()
    msg = await db.scalar(select(Message).where(Message.id == msg.id).options(selectinload(Message.photo)))
    [out] = await _message_outs(db, [msg], user)
    background.add_task(hub.publish, [c.user_low_id, c.user_high_id], {
        "type": "message", "conversation_id": str(c.id), "status": c.status, "message": out.model_dump(mode="json")})


@router.put("/conversations/{cid}/pin", response_model=ConversationOut,
            dependencies=[rate_limit("message_pin", 60, 60, by="user")])
async def pin_message(cid: uuid.UUID, body: PinIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                      db: AsyncSession = Depends(get_db)):
    """Mesajı sabitler (sohbet başına bir tane; öncekinin yerini alır). Kabul edilmiş sohbette iki taraf da yapabilir."""
    c = await _conversation(db, cid, user)
    if c.status != "accepted":
        raise AppError(409, "cannot_pin_message")
    if await _blocked(db, user.id, c.other(user.id)):
        raise AppError(403, "cannot_message")
    m = await db.get(Message, body.message_id)
    if not m or m.conversation_id != c.id or m.deleted_at is not None:
        raise AppError(404, "not_found")
    if m.system:
        raise AppError(409, "cannot_pin_message")
    if c.pinned_message_id != m.id:
        c.pinned_message_id, c.pinned_by_id, c.pinned_at = m.id, user.id, utcnow()
        await _pin_system(db, background, c, user, "pinned", m.id)
        pinned = await _publish_pin(db, background, c, user)
        return await _conversation_out(db, c, user, pinned=pinned)
    return await _conversation_out(db, c, user)


@router.delete("/conversations/{cid}/pin", response_model=ConversationOut)
async def unpin_message(cid: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                        db: AsyncSession = Depends(get_db)):
    c = await _conversation(db, cid, user)
    if c.pinned_message_id is not None:
        old = c.pinned_message_id
        c.pinned_message_id = c.pinned_by_id = c.pinned_at = None
        await _pin_system(db, background, c, user, "unpinned", old)
        await _publish_pin(db, background, c, user, pinned=None)
    return await _conversation_out(db, c, user, pinned=None)


@router.put("/conversations/{cid}/messages/{mid}/reaction", response_model=list[ReactionOut],
            dependencies=[rate_limit("reaction", 120, 60, by="user")])
async def react(cid: uuid.UUID, mid: uuid.UUID, body: ReactionIn, background: BackgroundTasks,
                user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Mesaja tepki ekler ya da değiştirir (kişi başına bir tepki)."""
    c, m = await _message(db, cid, mid, user)
    await set_reaction(db, m, user.id, body.emoji)
    return await _publish_reactions(db, background, c, m)


@router.delete("/conversations/{cid}/messages/{mid}/reaction", response_model=list[ReactionOut])
async def unreact(cid: uuid.UUID, mid: uuid.UUID, background: BackgroundTasks,
                  user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    c, m = await _message(db, cid, mid, user)
    await set_reaction(db, m, user.id, None)
    return await _publish_reactions(db, background, c, m)


# ---------- GIF ve çıkartma (GIPHY) ----------
@router.get("/gifs", response_model=list[GifOut], dependencies=[rate_limit("gifs", 120, 60, by="user")])
async def gifs(request: Request, q: str | None = Query(None, max_length=50), kind: str = Query("gif", pattern="^(gif|sticker)$"),
               offset: int = Query(0, ge=0, le=500), limit: int = Query(24, ge=1, le=50),
               _: User = Depends(get_current_user)):
    """Arama yoksa popüler olanlar. GIPHY anahtarı tanımlı değilse 503 gifs_unavailable."""
    return await giphy.search((q or "").strip() or None, kind, limit, offset, request_locale(request))


# ---------- Engelleme ----------
@router.post("/users/{username}/block", status_code=204)
async def block(username: str, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    from app.models import Follow

    target = await db.scalar(select(User).where(User.username == username.lower()))
    if not target or target.id == user.id:
        raise AppError(404, "not_found")
    await insert_ignore(db, Block, blocker_id=user.id, blocked_id=target.id)
    # Engelleme karşılıklı takibi de kaldırır
    await db.execute(delete(Follow).where(or_(and_(Follow.follower_id == user.id, Follow.followee_id == target.id),
                                              and_(Follow.follower_id == target.id, Follow.followee_id == user.id))))
    await db.commit()
    return Response(status_code=204)


@router.delete("/users/{username}/block", status_code=204)
async def unblock(username: str, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    target = await db.scalar(select(User).where(User.username == username.lower()))
    if target:
        await db.execute(delete(Block).where(Block.blocker_id == user.id, Block.blocked_id == target.id))
        await db.commit()
    return Response(status_code=204)


@router.get("/me/blocks", response_model=list[UserCard])
async def my_blocks(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    rows = await db.scalars(select(User).join(Block, Block.blocked_id == User.id).where(Block.blocker_id == user.id))
    return [UserCard.model_validate(u) for u in rows]


# ---------- Gerçek zamanlı ----------
@router.post("/realtime/ticket")
async def realtime_ticket(user: User = Depends(get_current_user)):
    """Web istemcisi için 60 saniyelik WebSocket bileti (erişim token'ı tarayıcıya verilmez)."""
    s = get_settings()
    from datetime import timedelta

    token = jwt.encode({"sub": str(user.id), "type": "ws", "exp": utcnow() + timedelta(seconds=60)}, s.jwt_secret, algorithm=s.jwt_algorithm)
    return {"ticket": token}


@router.websocket("/ws")
async def websocket(ws: WebSocket, ticket: str | None = None, token: str | None = None):
    """Bağlantı: ?ticket=<bilet> (web) ya da ?token=<erişim token'ı> (mobil)."""
    try:
        payload = decode_token(ticket, "ws") if ticket else decode_token(token or "", "access")
        user_id = uuid.UUID(payload["sub"])
    except (jwt.PyJWTError, ValueError, KeyError):
        await ws.close(code=4401)
        return
    async with database.SessionLocal() as db:
        user = await db.get(User, user_id)
        if not user or not user.is_active:
            await ws.close(code=4401)
            return
    await ws.accept()
    hub.connect(user_id, ws)
    try:
        while True:
            msg = await ws.receive_text()
            if msg == "ping":
                await ws.send_text('{"type":"pong"}')
    except WebSocketDisconnect:
        pass
    finally:
        hub.disconnect(user_id, ws)
