"""Grup sohbetleri.

Mesaj gövdesi, fotoğraf/konum/görsel/GIF, yanıt, tepki, herkesten silme ve küfür denetimi birebir sohbetle aynı
yardımcıları kullanır (app.api.v1.messaging). Üyelik davetle olur: davetli kabul edene kadar mesajları göremez ve
katıldığı andan önceki mesajları hiç görmez. Davet, üye çıkarma, yeniden adlandırma, fotoğraf ve rol değişikliği
yalnızca grup yöneticilerinindir.
"""
import uuid
from datetime import datetime, timedelta

from fastapi import APIRouter, BackgroundTasks, Depends, Query, Response
from sqlalchemy import and_, delete, false, func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlalchemy.orm import selectinload
from starlette.concurrency import run_in_threadpool

from app.api.deps import get_current_user
from app.api.v1.messaging import (
    _blocked, _message_outs, apply_edit, build_message, clear_pin, pinned_outs, preview_text, reactions_of, set_reaction,
    soft_delete, validate_content,
)
from app.core.database import get_db
from app.core.errors import AppError
from app.core.security import as_aware, utcnow
from app.models import (
    Block, ChatGroup, ChatGroupMember, Conversation, Follow, Message, MessageReaction, User,
)
from app.schemas import (
    GroupCreatedOut, GroupIn, GroupInvitesIn, GroupInvitesOut, GroupMeIn, GroupMemberOut, GroupMemberRoleIn, GroupOut,
    GroupPhotoIn, GroupUpdate, ImageVariant, InviteSkip, MessageEditIn, MessageIn, MessageOut, MessagePage, MessagesDeleteIn,
    MessagesDeletedOut, PinIn, PinnedOut, ReactionIn, ReactionOut, UserCard,
)
from app.services import storage
from app.services.moderation import moderate
from app.services.notifications import deliver, notify, push_direct
from app.services.profanity import contains_profanity
from app.services.profile_images import ProfileImageError, process_news_image
from app.services.ratelimit import rate_limit
from app.services.realtime import hub

router = APIRouter(tags=["groups"])
MAX_MEMBERS = 50  # aktif + davetli
GROUP_PHOTO_EDGE = 1024
GROUP_PHOTO_MIN = 200


# ---------------------------------------------------------------- yardımcılar
def _clean_name(raw: str) -> str:
    name = " ".join((raw or "").split())
    if not 1 <= len(name) <= 60:
        raise AppError(422, "invalid_group_name")
    if contains_profanity(name):
        raise AppError(422, "group_name_profanity")
    return name


async def _load(db: AsyncSession, gid: uuid.UUID, user: User, *, active: bool = True,
                admin: bool = False) -> tuple[ChatGroup, ChatGroupMember]:
    g = await db.get(ChatGroup, gid)
    m = await db.get(ChatGroupMember, (gid, user.id)) if g else None
    if not g or not m or (active and m.status != "active"):
        raise AppError(404, "not_found")
    if admin and m.role != "admin":
        raise AppError(403, "not_group_admin")
    return g, m


async def _active_ids(db: AsyncSession, gid: uuid.UUID) -> list[uuid.UUID]:
    return list(await db.scalars(select(ChatGroupMember.user_id).where(
        ChatGroupMember.group_id == gid, ChatGroupMember.status == "active")))


def _photo(g: ChatGroup) -> ImageVariant | None:
    p = g.photo
    return ImageVariant(url=storage.public_url(p["key"]), width=p["width"], height=p["height"]) if p else None


def _visible(q, m: ChatGroupMember):
    """Üye yalnız katıldığı andan sonraki mesajları görür."""
    return q.where(Message.created_at >= m.joined_at) if m.joined_at else q.where(false())


async def _unread(db: AsyncSession, m: ChatGroupMember) -> int:
    if m.status != "active":
        return 0
    q = select(func.count()).select_from(Message).where(
        Message.group_id == m.group_id, Message.sender_id != m.user_id, Message.deleted_at.is_(None), Message.system.is_(None))
    q = _visible(q, m)
    if m.last_read_at:
        q = q.where(Message.created_at > m.last_read_at)
    return await db.scalar(q) or 0


async def group_unread_counts(db: AsyncSession, user_id: uuid.UUID) -> tuple[int, int]:
    """(aktif gruplardaki okunmamış mesaj toplamı, bekleyen grup davetleri). Sessize alınmış gruplar da sayılır."""
    # Sık yoklanan uç: grup sayısından bağımsız iki sorgu (_unread ile aynı kurallar)
    invites = await db.scalar(select(func.count()).select_from(ChatGroupMember).where(
        ChatGroupMember.user_id == user_id, ChatGroupMember.status == "invited")) or 0
    m = ChatGroupMember
    total = await db.scalar(
        select(func.count()).select_from(Message).join(m, and_(m.group_id == Message.group_id, m.user_id == user_id))
        .where(m.status == "active", m.joined_at.is_not(None), Message.created_at >= m.joined_at,
               or_(m.last_read_at.is_(None), Message.created_at > m.last_read_at),
               Message.sender_id != user_id, Message.deleted_at.is_(None), Message.system.is_(None))) or 0
    return total, invites


_LOAD = object()


async def _group_out(db: AsyncSession, g: ChatGroup, m: ChatGroupMember, viewer: User, cls=GroupOut, pinned=_LOAD, **extra):
    if pinned is _LOAD:
        pinned = (await pinned_outs(db, [g], viewer, {g.id: m.joined_at if m.status == "active" else None})).get(g.id)
    counts = dict((await db.execute(select(ChatGroupMember.status, func.count()).where(
        ChatGroupMember.group_id == g.id).group_by(ChatGroupMember.status))).all())
    preview = list(await db.scalars(
        select(User).join(ChatGroupMember, ChatGroupMember.user_id == User.id)
        .where(ChatGroupMember.group_id == g.id, ChatGroupMember.status == "active", User.id != viewer.id)
        .order_by(ChatGroupMember.joined_at).limit(5)))
    if not preview and m.status == "active":
        preview = [viewer]
    last_out = None
    if m.status == "active":
        last = await db.scalar(_visible(select(Message).where(Message.group_id == g.id, Message.deleted_at.is_(None)), m)
                               .order_by(Message.created_at.desc()).options(selectinload(Message.photo)).limit(1))
        if last:
            [last_out] = await _message_outs(db, [last], viewer)
    inviter = await db.get(User, m.invited_by) if m.status == "invited" and m.invited_by else None
    return cls(id=g.id, name=g.name, photo=_photo(g), created_by=g.created_by, created_at=g.created_at,
               updated_at=g.updated_at, last_message_at=g.last_message_at, my_role=m.role, my_status=m.status,
               muted=m.muted, invited_by=UserCard.model_validate(inviter) if inviter else None,
               member_count=counts.get("active", 0), invited_count=counts.get("invited", 0),
               members_preview=[UserCard.model_validate(u) for u in preview], last_message=last_out,
               unread=await _unread(db, m), pinned=pinned, **extra)


def _system(db: AsyncSession, g: ChatGroup, sender_id: uuid.UUID, code: str, *, actor_id: uuid.UUID | None = None,
            target_id: uuid.UUID | None = None, name: str | None = None, at: datetime | None = None,
            message_id: uuid.UUID | None = None) -> Message:
    """Sistem mesajı ("X gruba katıldı"). Commit çağırana aittir."""
    at = at or utcnow()
    system = {"code": code, "actor_id": str(actor_id) if actor_id else None,
              "target_id": str(target_id) if target_id else None, "name": name}
    if message_id:
        system["message_id"] = str(message_id)
    msg = Message(id=uuid.uuid4(), group_id=g.id, sender_id=sender_id, created_at=at, system=system)
    db.add(msg)
    g.last_message_at = at
    return msg


async def _outs(db: AsyncSession, ids: list[uuid.UUID], viewer: User) -> list[MessageOut]:
    if not ids:
        return []
    rows = list(await db.scalars(select(Message).where(Message.id.in_(ids)).options(selectinload(Message.photo))
                                 .order_by(Message.created_at)))
    return await _message_outs(db, rows, viewer)


async def _broadcast_messages(db: AsyncSession, background: BackgroundTasks, gid: uuid.UUID, ids: list[uuid.UUID],
                              viewer: User, extra_users: list[uuid.UUID] = ()) -> list[MessageOut]:
    outs = await _outs(db, ids, viewer)
    users = list({*await _active_ids(db, gid), *extra_users})
    for out in outs:
        background.add_task(hub.publish, users, {"type": "group_message", "group_id": str(gid),
                                                 "message": out.model_dump(mode="json")})
    return outs


async def _member_event(db: AsyncSession, background: BackgroundTasks, gid: uuid.UUID, event: str, user_id: uuid.UUID,
                        role: str | None = None, extra_users: list[uuid.UUID] = ()) -> None:
    users = list({*await _active_ids(db, gid), *extra_users})
    background.add_task(hub.publish, users, {"type": "group_member", "group_id": str(gid), "event": event,
                                             "user_id": str(user_id), "role": role})


async def _can_invite(db: AsyncSession, inviter: User, target: User) -> bool:
    """Birebir mesaj isteği kurallarıyla aynı ruh: engel (iki yönde de) yoksa ve hedef herkese açıksa ya da davet edeni
    takip ediyorsa ya da aralarında kabul edilmiş bir sohbet varsa davet edilebilir."""
    if await _blocked(db, inviter.id, target.id):
        return False
    if target.is_public:
        return True
    if await db.get(Follow, (target.id, inviter.id)):
        return True
    return bool(await db.scalar(select(Conversation.id).where(
        Conversation.status == "accepted",
        or_(and_(Conversation.user_low_id == inviter.id, Conversation.user_high_id == target.id),
            and_(Conversation.user_low_id == target.id, Conversation.user_high_id == inviter.id)))))


async def _invite(db: AsyncSession, g: ChatGroup, inviter: User, usernames: list[str]) -> tuple[list[User], list[InviteSkip]]:
    names = list(dict.fromkeys(u.strip().lstrip("@").lower() for u in usernames if u and u.strip()))
    names = [n for n in names if n != inviter.username]
    rows = {r.user_id: r for r in await db.scalars(select(ChatGroupMember).where(ChatGroupMember.group_id == g.id))}
    found = {u.username: u for u in await db.scalars(select(User).where(User.username.in_(names), User.is_active.is_(True)))} if names else {}
    eligible: list[User] = []
    skipped: list[InviteSkip] = []
    for n in names:
        u = found.get(n)
        if not u:
            skipped.append(InviteSkip(username=n, code="not_found"))
        elif u.id in rows:
            skipped.append(InviteSkip(username=n, code="already_member" if rows[u.id].status == "active" else "already_invited"))
        elif not await _can_invite(db, inviter, u):
            skipped.append(InviteSkip(username=n, code="cannot_message"))
        else:
            eligible.append(u)
    if len(rows) + len(eligible) > MAX_MEMBERS:
        raise AppError(409, "group_full")
    for u in eligible:
        db.add(ChatGroupMember(group_id=g.id, user_id=u.id, role="member", status="invited", invited_by=inviter.id))
    return eligible, skipped


async def _after_invite(db: AsyncSession, background: BackgroundTasks, g: ChatGroup, inviter: User,
                        invited: list[User]) -> None:
    """Davet bildirimi (uygulama içi + push) ve gerçek zamanlı olaylar. Davet satırları commit'lenmiş olmalı."""
    if not invited:
        return
    created = []
    for u in invited:
        n = await notify(db, user_id=u.id, type="group_invite", actor_id=inviter.id,
                         data={"group_id": str(g.id), "group": g.name})
        if n:
            created.append(n)
    await db.commit()
    if created:
        background.add_task(deliver, [n.id for n in created])
    actor = UserCard.model_validate(inviter).model_dump(mode="json")
    background.add_task(hub.publish, [u.id for u in invited], {
        "type": "group_invite", "group_id": str(g.id), "group": g.name, "actor": actor})
    for u in invited:
        await _member_event(db, background, g.id, "invited", u.id, "member")


async def _delete_group(db: AsyncSession, background: BackgroundTasks, g: ChatGroup) -> None:
    """Grubu tüm mesajları, tepkileri ve üyelikleriyle siler (SQLite'ta da çalışsın diye açıkça)."""
    keys = [m["key"] for m in await db.scalars(select(Message.image).where(Message.group_id == g.id, Message.image.is_not(None))) if m]
    if g.photo:
        keys.append(g.photo["key"])
    pending = list(await db.scalars(select(ChatGroupMember.user_id).where(ChatGroupMember.group_id == g.id)))
    mids = select(Message.id).where(Message.group_id == g.id)
    await db.execute(delete(MessageReaction).where(MessageReaction.message_id.in_(mids)))
    await db.execute(delete(Message).where(Message.group_id == g.id))
    await db.execute(delete(ChatGroupMember).where(ChatGroupMember.group_id == g.id))
    await db.delete(g)
    await db.commit()
    if keys:
        background.add_task(run_in_threadpool, storage.delete_objects, keys)
    if pending:
        background.add_task(hub.publish, pending, {"type": "group_deleted", "group_id": str(g.id)})


async def _leave(db: AsyncSession, background: BackgroundTasks, g: ChatGroup, m: ChatGroupMember, user: User) -> None:
    was_admin = m.role == "admin"
    await db.delete(m)
    await db.flush()
    remaining = list(await db.scalars(select(ChatGroupMember).where(
        ChatGroupMember.group_id == g.id, ChatGroupMember.status == "active").order_by(ChatGroupMember.joined_at)))
    if not remaining:
        await _delete_group(db, background, g)
        return
    now = utcnow()
    ids = [_system(db, g, user.id, "left", actor_id=user.id, at=now).id]
    promoted = None
    if was_admin and not any(r.role == "admin" for r in remaining):
        promoted = remaining[0]  # son yönetici ayrıldı: en eski aktif üye yönetici olur
        promoted.role = "admin"
        ids.append(_system(db, g, user.id, "promoted", target_id=promoted.user_id, at=now + timedelta(microseconds=1)).id)
    await db.commit()
    await _member_event(db, background, g.id, "left", user.id, extra_users=[user.id])
    if promoted:
        await _member_event(db, background, g.id, "role_changed", promoted.user_id, "admin")
    await _broadcast_messages(db, background, g.id, ids, user)


async def _push_group(user_ids: list[uuid.UUID], actor_name: str, data: dict[str, str], params: dict) -> None:
    for uid in user_ids:
        await push_direct(uid, "new_group_message", actor_name, data, params)


# ---------------------------------------------------------------- grup
@router.post("/groups", response_model=GroupCreatedOut, status_code=201,
             dependencies=[rate_limit("group_create", 20, 86400, by="user")])
async def create_group(body: GroupIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                       db: AsyncSession = Depends(get_db)):
    """Kurucu aktif yönetici olur; member_usernames davet edilir (kabul edince katılırlar). Davet edilemeyenler
    `skipped` listesinde döner (not_found | cannot_message); grup en fazla 50 kişi olabilir (409 group_full)."""
    name = _clean_name(body.name)
    now = utcnow()
    g = ChatGroup(id=uuid.uuid4(), name=name, created_by=user.id, created_at=now, updated_at=now, last_message_at=now)
    db.add(g)
    m = ChatGroupMember(group_id=g.id, user_id=user.id, role="admin", status="active", created_at=now, joined_at=now,
                        last_read_at=now)
    db.add(m)
    await db.flush()
    invited, skipped = await _invite(db, g, user, body.member_usernames)
    _system(db, g, user.id, "created", actor_id=user.id, name=name, at=now)
    await db.commit()
    await _after_invite(db, background, g, user, invited)
    return await _group_out(db, g, m, user, cls=GroupCreatedOut, skipped=skipped)


@router.get("/groups", response_model=list[GroupOut])
async def list_groups(limit: int = Query(50, ge=1, le=100), user: User = Depends(get_current_user),
                      db: AsyncSession = Depends(get_db)):
    """Aktif üyesi olduğum gruplar, son mesaja göre."""
    rows = (await db.execute(select(ChatGroup, ChatGroupMember).join(ChatGroupMember, ChatGroupMember.group_id == ChatGroup.id)
                             .where(ChatGroupMember.user_id == user.id, ChatGroupMember.status == "active")
                             .order_by(ChatGroup.last_message_at.desc()).limit(limit))).all()
    pins = await pinned_outs(db, [g for g, _ in rows], user, {g.id: m.joined_at for g, m in rows})
    return [await _group_out(db, g, m, user, pinned=pins.get(g.id)) for g, m in rows]


@router.get("/groups/invites", response_model=list[GroupOut])
async def list_invites(user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    rows = (await db.execute(select(ChatGroup, ChatGroupMember).join(ChatGroupMember, ChatGroupMember.group_id == ChatGroup.id)
                             .where(ChatGroupMember.user_id == user.id, ChatGroupMember.status == "invited")
                             .order_by(ChatGroupMember.created_at.desc()))).all()
    return [await _group_out(db, g, m, user, pinned=None) for g, m in rows]  # davetli sabitlemeyi görmez


@router.get("/groups/{gid}", response_model=GroupOut)
async def get_group(gid: uuid.UUID, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Aktif üye ve davetli görebilir (davetli son mesajı görmez)."""
    g, m = await _load(db, gid, user, active=False)
    return await _group_out(db, g, m, user)


@router.patch("/groups/{gid}", response_model=GroupOut)
async def rename_group(gid: uuid.UUID, body: GroupUpdate, background: BackgroundTasks, user: User = Depends(get_current_user),
                       db: AsyncSession = Depends(get_db)):
    g, m = await _load(db, gid, user, admin=True)
    name = _clean_name(body.name)
    if name != g.name:
        g.name = name
        g.updated_at = utcnow()
        msg = _system(db, g, user.id, "renamed", actor_id=user.id, name=name)
        await db.commit()
        await _broadcast_group_updated(db, background, g)
        await _broadcast_messages(db, background, g.id, [msg.id], user)
    return await _group_out(db, g, m, user)


async def _broadcast_group_updated(db: AsyncSession, background: BackgroundTasks, g: ChatGroup) -> None:
    photo = _photo(g)
    background.add_task(hub.publish, await _active_ids(db, g.id), {
        "type": "group_updated", "group_id": str(g.id), "name": g.name,
        "photo": photo.model_dump(mode="json") if photo else None})


@router.put("/groups/{gid}/photo", response_model=GroupOut)
async def set_group_photo(gid: uuid.UUID, body: GroupPhotoIn, background: BackgroundTasks,
                          user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Önce POST /me/images/upload-url (kind "group") ile yükle, sonra dönen fields.key'i gönder. Görsel kırpılmaz;
    uzun kenar en fazla 1024 px, WebP, EXIF'siz, içerik denetiminden geçer."""
    g, m = await _load(db, gid, user, admin=True)
    key = body.key
    if not key.startswith(f"uploads/{user.id}/") or ".." in key:
        raise AppError(400, "invalid_key")
    try:
        data = await run_in_threadpool(storage.get_object, key)
    except Exception:
        raise AppError(400, "storage_missing")
    background.add_task(run_in_threadpool, storage.delete_objects, [key])
    try:
        webp, w, h = await run_in_threadpool(process_news_image, data, GROUP_PHOTO_EDGE, GROUP_PHOTO_MIN)
    except ProfileImageError as e:
        raise AppError(422, e.code)
    if not (await run_in_threadpool(moderate, webp)).safe:
        raise AppError(422, "inappropriate_content")
    new_key = f"photos/groups/{g.id}/photo-{uuid.uuid4().hex[:12]}.webp"
    await run_in_threadpool(storage.put_object, new_key, webp, "image/webp")
    old = g.photo["key"] if g.photo else None
    g.photo = {"key": new_key, "width": w, "height": h}
    g.updated_at = utcnow()
    msg = _system(db, g, user.id, "photo_changed", actor_id=user.id)
    await db.commit()
    if old:
        background.add_task(run_in_threadpool, storage.delete_objects, [old])
    await _broadcast_group_updated(db, background, g)
    await _broadcast_messages(db, background, g.id, [msg.id], user)
    return await _group_out(db, g, m, user)


@router.delete("/groups/{gid}/photo", response_model=GroupOut)
async def delete_group_photo(gid: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                             db: AsyncSession = Depends(get_db)):
    g, m = await _load(db, gid, user, admin=True)
    if g.photo:
        old = g.photo["key"]
        g.photo = None
        g.updated_at = utcnow()
        msg = _system(db, g, user.id, "photo_removed", actor_id=user.id)
        await db.commit()
        background.add_task(run_in_threadpool, storage.delete_objects, [old])
        await _broadcast_group_updated(db, background, g)
        await _broadcast_messages(db, background, g.id, [msg.id], user)
    return await _group_out(db, g, m, user)


# ---------------------------------------------------------------- davetler
@router.post("/groups/{gid}/invites", response_model=GroupInvitesOut, status_code=201,
             dependencies=[rate_limit("group_invite", 100, 3600, by="user")])
async def invite(gid: uuid.UUID, body: GroupInvitesIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                 db: AsyncSession = Depends(get_db)):
    """Yalnız yöneticiler davet eder."""
    g, _ = await _load(db, gid, user, admin=True)
    invited, skipped = await _invite(db, g, user, body.usernames)
    await db.commit()
    await _after_invite(db, background, g, user, invited)
    return GroupInvitesOut(invited=[UserCard.model_validate(u) for u in invited], skipped=skipped)


async def _cancel_invite(db: AsyncSession, background: BackgroundTasks, g: ChatGroup, target: ChatGroupMember) -> None:
    uid = target.user_id
    await db.delete(target)
    await db.commit()
    background.add_task(hub.publish, [uid], {"type": "group_invite_cancelled", "group_id": str(g.id)})
    await _member_event(db, background, g.id, "invite_cancelled", uid)


@router.delete("/groups/{gid}/invites/{user_id}", status_code=204)
async def cancel_invite(gid: uuid.UUID, user_id: uuid.UUID, background: BackgroundTasks,
                        user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    g, _ = await _load(db, gid, user, admin=True)
    target = await db.get(ChatGroupMember, (g.id, user_id))
    if not target or target.status != "invited":
        raise AppError(404, "not_found")
    await _cancel_invite(db, background, g, target)
    return Response(status_code=204)


@router.post("/groups/{gid}/accept", response_model=GroupOut)
async def accept_invite(gid: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                        db: AsyncSession = Depends(get_db)):
    g = await db.get(ChatGroup, gid)
    m = await db.get(ChatGroupMember, (gid, user.id)) if g else None
    if not g or not m:
        raise AppError(404, "no_invite")
    if m.status == "invited":
        now = utcnow()
        m.status, m.joined_at, m.last_read_at = "active", now, now
        msg = _system(db, g, user.id, "joined", actor_id=user.id, at=now)
        await db.commit()
        await _member_event(db, background, g.id, "joined", user.id, m.role)
        await _broadcast_messages(db, background, g.id, [msg.id], user)
    return await _group_out(db, g, m, user)


@router.post("/groups/{gid}/decline", status_code=204)
async def decline_invite(gid: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                         db: AsyncSession = Depends(get_db)):
    m = await db.get(ChatGroupMember, (gid, user.id))
    if not m or m.status != "invited":
        raise AppError(404, "no_invite")
    await db.delete(m)
    await db.commit()
    await _member_event(db, background, gid, "declined", user.id)
    return Response(status_code=204)


# ---------------------------------------------------------------- üyeler
@router.get("/groups/{gid}/members", response_model=list[GroupMemberOut])
async def list_members(gid: uuid.UUID, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Aktif üyeler (önce yöneticiler, katılım sırasıyla), ardından bekleyen davetler (status "invited")."""
    g, _ = await _load(db, gid, user)
    rows = list(await db.scalars(select(ChatGroupMember).where(ChatGroupMember.group_id == g.id)
                                 .options(selectinload(ChatGroupMember.user))))
    rows.sort(key=lambda r: (r.status != "active", r.role != "admin", as_aware(r.joined_at or r.created_at)))
    return [GroupMemberOut(user=UserCard.model_validate(r.user), role=r.role, status=r.status, invited_by=r.invited_by,
                           created_at=r.created_at, joined_at=r.joined_at,
                           last_read_at=r.last_read_at if r.status == "active" else None) for r in rows]


@router.post("/groups/{gid}/leave", status_code=204)
async def leave(gid: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                db: AsyncSession = Depends(get_db)):
    """Her üye istediği an ayrılabilir. Son yönetici ayrılırsa en eski aktif üye yönetici olur; kimse kalmazsa grup silinir."""
    g, m = await _load(db, gid, user)
    await _leave(db, background, g, m, user)
    return Response(status_code=204)


@router.delete("/groups/{gid}/members/{user_id}", status_code=204)
async def remove_member(gid: uuid.UUID, user_id: uuid.UUID, background: BackgroundTasks,
                        user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Kendi kimliğinle çağırırsan gruptan ayrılırsın. Yönetici başkasını çıkarır (davetliyse davet iptal edilir)."""
    if user_id == user.id:
        g, m = await _load(db, gid, user)
        await _leave(db, background, g, m, user)
        return Response(status_code=204)
    g, _ = await _load(db, gid, user, admin=True)
    target = await db.get(ChatGroupMember, (g.id, user_id))
    if not target:
        raise AppError(404, "not_found")
    if target.status == "invited":
        await _cancel_invite(db, background, g, target)
        return Response(status_code=204)
    await db.delete(target)
    msg = _system(db, g, user.id, "removed", actor_id=user.id, target_id=user_id)
    await db.commit()
    background.add_task(hub.publish, [user_id], {"type": "group_removed", "group_id": str(g.id)})
    await _member_event(db, background, g.id, "removed", user_id)
    await _broadcast_messages(db, background, g.id, [msg.id], user)
    return Response(status_code=204)


@router.patch("/groups/{gid}/members/{user_id}", response_model=GroupMemberOut)
async def set_role(gid: uuid.UUID, user_id: uuid.UUID, body: GroupMemberRoleIn, background: BackgroundTasks,
                   user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Yönetici yapar ya da yöneticiliği alır. Son yönetici düşürülemez (409 last_admin)."""
    g, _ = await _load(db, gid, user, admin=True)
    target = await db.scalar(select(ChatGroupMember).where(ChatGroupMember.group_id == g.id, ChatGroupMember.user_id == user_id)
                             .options(selectinload(ChatGroupMember.user)))
    if not target or target.status != "active":
        raise AppError(404, "not_found")
    if target.role != body.role:
        if body.role == "member":
            admins = await db.scalar(select(func.count()).select_from(ChatGroupMember).where(
                ChatGroupMember.group_id == g.id, ChatGroupMember.status == "active", ChatGroupMember.role == "admin"))
            if admins <= 1:
                raise AppError(409, "last_admin")
        target.role = body.role
        msg = _system(db, g, user.id, "promoted" if body.role == "admin" else "demoted", actor_id=user.id, target_id=user_id)
        await db.commit()
        await _member_event(db, background, g.id, "role_changed", user_id, body.role)
        await _broadcast_messages(db, background, g.id, [msg.id], user)
    return GroupMemberOut(user=UserCard.model_validate(target.user), role=target.role, status=target.status,
                          invited_by=target.invited_by, created_at=target.created_at, joined_at=target.joined_at,
                          last_read_at=target.last_read_at)


@router.patch("/groups/{gid}/me", response_model=GroupOut)
async def update_me(gid: uuid.UUID, body: GroupMeIn, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Sessize alınan grubun mesajları push göndermez (okunmamış sayısına yine dahildir)."""
    g, m = await _load(db, gid, user)
    m.muted = body.muted
    await db.commit()
    return await _group_out(db, g, m, user)


# ---------------------------------------------------------------- mesajlar
@router.get("/groups/{gid}/messages", response_model=MessagePage)
async def list_messages(gid: uuid.UUID, before: datetime | None = None, limit: int = Query(40, ge=1, le=100),
                        user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    g, m = await _load(db, gid, user)
    q = _visible(select(Message).where(Message.group_id == g.id, Message.deleted_at.is_(None)), m).options(selectinload(Message.photo))
    if before:
        q = q.where(Message.created_at < before)
    rows = list(await db.scalars(q.order_by(Message.created_at.desc()).limit(limit + 1)))
    page = rows[:limit]
    return MessagePage(items=list(reversed(await _message_outs(db, page, user))),
                       next_cursor=page[-1].created_at.isoformat() if len(rows) > limit else None)


@router.post("/groups/{gid}/messages", response_model=MessageOut, status_code=201,
             dependencies=[rate_limit("message", 60, 60, by="user")])
async def send_message(gid: uuid.UUID, body: MessageIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                       db: AsyncSession = Depends(get_db)):
    g, m = await _load(db, gid, user)
    text = await validate_content(db, body)
    msg = await build_message(db, background, user, body, text, group_id=g.id, visible_from=m.joined_at)
    now = utcnow()
    msg.created_at = now
    g.last_message_at = now
    m.last_read_at = now
    await db.commit()
    [out] = await _broadcast_messages(db, background, g.id, [msg.id], user)

    # Push: sessize almamış, göndereni engellememiş diğer aktif üyelere
    others = list(await db.scalars(select(ChatGroupMember.user_id).where(
        ChatGroupMember.group_id == g.id, ChatGroupMember.status == "active", ChatGroupMember.muted.is_(False),
        ChatGroupMember.user_id != user.id,
        ChatGroupMember.user_id.not_in(select(Block.blocker_id).where(Block.blocked_id == user.id)))))
    if others:
        background.add_task(_push_group, others, user.display_name, {"group_id": str(g.id), "username": user.username},
                            {"group": g.name, "preview": preview_text(text, msg)})
    return out


@router.post("/groups/{gid}/read", status_code=204)
async def mark_read(gid: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                    db: AsyncSession = Depends(get_db)):
    g, m = await _load(db, gid, user)
    now = utcnow()
    m.last_read_at = now
    await db.commit()
    others = [u for u in await _active_ids(db, g.id) if u != user.id]
    background.add_task(hub.publish, others, {"type": "group_read", "group_id": str(g.id), "user_id": str(user.id),
                                              "at": now.isoformat()})
    return Response(status_code=204)


async def _group_message(db: AsyncSession, gid: uuid.UUID, mid: uuid.UUID, user: User) -> tuple[ChatGroup, Message]:
    g, m = await _load(db, gid, user)
    msg = await db.get(Message, mid)
    if (not msg or msg.group_id != g.id or msg.deleted_at is not None or msg.system
            or as_aware(msg.created_at) < as_aware(m.joined_at)):
        raise AppError(404, "not_found")
    return g, msg


async def _react(db: AsyncSession, background: BackgroundTasks, gid: uuid.UUID, mid: uuid.UUID, user: User,
                 emoji: str | None) -> list[ReactionOut]:
    g, msg = await _group_message(db, gid, mid, user)
    await set_reaction(db, msg, user.id, emoji)
    reactions = await reactions_of(db, msg.id)
    background.add_task(hub.publish, await _active_ids(db, g.id), {
        "type": "group_reaction", "group_id": str(g.id), "message_id": str(msg.id),
        "reactions": [r.model_dump(mode="json") for r in reactions]})
    return reactions


@router.put("/groups/{gid}/messages/{mid}/reaction", response_model=list[ReactionOut],
            dependencies=[rate_limit("reaction", 120, 60, by="user")])
async def react(gid: uuid.UUID, mid: uuid.UUID, body: ReactionIn, background: BackgroundTasks,
                user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    return await _react(db, background, gid, mid, user, body.emoji)


@router.delete("/groups/{gid}/messages/{mid}/reaction", response_model=list[ReactionOut])
async def unreact(gid: uuid.UUID, mid: uuid.UUID, background: BackgroundTasks,
                  user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    return await _react(db, background, gid, mid, user, None)


@router.patch("/groups/{gid}/messages/{mid}", response_model=MessageOut,
              dependencies=[rate_limit("message_edit", 60, 60, by="user")])
async def edit_message(gid: uuid.UUID, mid: uuid.UUID, body: MessageEditIn, background: BackgroundTasks,
                       user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    g, _ = await _load(db, gid, user)
    m = await db.get(Message, mid)
    if not m or m.group_id != g.id or m.deleted_at is not None:
        raise AppError(404, "not_found")
    await apply_edit(m, user, body)
    await db.commit()
    [out] = await _outs(db, [m.id], user)
    background.add_task(hub.publish, await _active_ids(db, g.id), {
        "type": "group_message_edited", "group_id": str(g.id), "message": out.model_dump(mode="json")})
    if g.pinned_message_id == m.id:
        await _publish_pin(db, background, g, user)
    return out


@router.post("/groups/{gid}/messages/delete", response_model=MessagesDeletedOut,
             dependencies=[rate_limit("message_delete", 60, 60, by="user")])
async def delete_messages(gid: uuid.UUID, body: MessagesDeleteIn, background: BackgroundTasks,
                          user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Kendi mesajlarını herkesten siler (sistem mesajları silinemez)."""
    g, _ = await _load(db, gid, user)
    ids = list(dict.fromkeys(body.ids))
    rows = list(await db.scalars(select(Message).where(Message.id.in_(ids), Message.group_id == g.id)))
    if len(rows) != len(ids):
        raise AppError(404, "not_found")
    if any(m.sender_id != user.id or m.system for m in rows):
        raise AppError(403, "cannot_delete_message")
    unpinned = clear_pin(g, ids)  # soft_delete commit eder
    keys = await soft_delete(db, rows)
    if keys:
        background.add_task(storage.delete_objects, keys)
    background.add_task(hub.publish, await _active_ids(db, g.id),
                        {"type": "group_messages_deleted", "group_id": str(g.id), "ids": [str(i) for i in ids]})
    if unpinned:
        await _publish_pin(db, background, g, user)
    return MessagesDeletedOut(ids=ids)


# ---------------------------------------------------------------- sabitleme
async def _publish_pin(db: AsyncSession, background: BackgroundTasks, g: ChatGroup, actor: User) -> PinnedOut | None:
    """group_pinned olayı aktif üyelere; sabitlenen mesaj bir üyenin katılmasından önceyse o üyeye pinned null gider."""
    members = (await db.execute(select(ChatGroupMember.user_id, ChatGroupMember.joined_at).where(
        ChatGroupMember.group_id == g.id, ChatGroupMember.status == "active"))).all()
    pinned = (await pinned_outs(db, [g], actor)).get(g.id)
    sees, hidden = [], []
    for uid, joined in members:
        ok = pinned is not None and joined is not None and as_aware(joined) <= as_aware(pinned.message.created_at)
        (sees if ok else hidden).append(uid)
    for users, value in ((sees, pinned), (hidden, None)):
        if users:
            background.add_task(hub.publish, users, {"type": "group_pinned", "group_id": str(g.id),
                                                     "pinned": value.model_dump(mode="json") if value else None})
    return pinned


@router.put("/groups/{gid}/pin", response_model=GroupOut, dependencies=[rate_limit("message_pin", 60, 60, by="user")])
async def pin_message(gid: uuid.UUID, body: PinIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                      db: AsyncSession = Depends(get_db)):
    """Mesajı sabitler (grup başına bir tane; öncekinin yerini alır). Yalnız yöneticiler."""
    g, m = await _load(db, gid, user, admin=True)
    msg = await db.get(Message, body.message_id)
    if (not msg or msg.group_id != g.id or msg.deleted_at is not None
            or as_aware(msg.created_at) < as_aware(m.joined_at)):
        raise AppError(404, "not_found")
    if msg.system:
        raise AppError(409, "cannot_pin_message")
    if g.pinned_message_id != msg.id:
        g.pinned_message_id, g.pinned_by_id, g.pinned_at = msg.id, user.id, utcnow()
        sm = _system(db, g, user.id, "pinned", actor_id=user.id, message_id=msg.id)
        await db.commit()
        await _broadcast_messages(db, background, g.id, [sm.id], user)
        await _publish_pin(db, background, g, user)
    return await _group_out(db, g, m, user)


@router.delete("/groups/{gid}/pin", response_model=GroupOut)
async def unpin_message(gid: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                        db: AsyncSession = Depends(get_db)):
    g, m = await _load(db, gid, user, admin=True)
    if g.pinned_message_id is not None:
        old = g.pinned_message_id
        g.pinned_message_id = g.pinned_by_id = g.pinned_at = None
        sm = _system(db, g, user.id, "unpinned", actor_id=user.id, message_id=old)
        await db.commit()
        await _broadcast_messages(db, background, g.id, [sm.id], user)
        await _publish_pin(db, background, g, user)
    return await _group_out(db, g, m, user, pinned=None)
