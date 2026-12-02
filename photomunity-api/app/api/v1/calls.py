"""Birebir görüntülü/sesli arama uç noktaları (LiveKit). Oda adı = arama id'si; en fazla iki katılımcı."""
import uuid

from fastapi import APIRouter, BackgroundTasks, Depends
from sqlalchemy import or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.api.v1.messaging import _blocked, _conversation
from app.core.config import get_settings
from app.core.database import get_db
from app.core.errors import AppError
from app.core.security import utcnow
from app.models import Call, Follow, User
from app.schemas import CallConfigOut, CallOut, CallStartIn
from app.services import calls as svc
from app.services.ratelimit import rate_limit

router = APIRouter(tags=["calls"])


async def _settle(db: AsyncSession, background: BackgroundTasks, changes: list[svc.Change]) -> None:
    """Commit eder ve yan etkileri arka plana ekler."""
    await db.commit()
    if changes:
        (await svc.effects_for(db, changes)).schedule(background)


async def _active_call(db: AsyncSession, user_id: uuid.UUID) -> Call | None:
    return await db.scalar(select(Call).where(Call.status.in_(svc.ACTIVE),
                                              or_(Call.caller_id == user_id, Call.callee_id == user_id))
                           .order_by(Call.created_at.desc()).limit(1))


async def _participant_call(db: AsyncSession, background: BackgroundTasks, call_id: uuid.UUID, user: User) -> Call:
    """Aramayı (katılımcı değilse 404) süresi dolmuşsa cevapsıza çevirerek döner."""
    call = await db.get(Call, call_id)
    if not call or user.id not in (call.caller_id, call.callee_id):
        raise AppError(404, "not_found")
    changes = await svc.expire_stale(db, [call.caller_id, call.callee_id])
    await _settle(db, background, changes)
    await db.refresh(call)
    return call


@router.get("/calls/config", response_model=CallConfigOut)
async def calls_config(_: User = Depends(get_current_user)):
    s = get_settings()
    return CallConfigOut(enabled=s.calls_enabled, url=s.livekit_url if s.calls_enabled else None)


@router.post("/calls", response_model=CallOut, status_code=201, dependencies=[rate_limit("call_start", 20, 3600, by="user")])
async def start_call(body: CallStartIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                     db: AsyncSession = Depends(get_db)):
    if not get_settings().calls_enabled:
        raise AppError(503, "calls_unavailable")
    c = await _conversation(db, body.conversation_id, user)
    callee = await db.get(User, c.other(user.id))
    if c.status != "accepted" or not callee or not callee.is_active or await _blocked(db, user.id, callee.id):
        raise AppError(403, "cannot_message")
    permission = callee.call_permission or "everyone"
    if permission == "nobody" or (permission == "following" and not await db.get(Follow, (callee.id, user.id))):
        raise AppError(403, "calls_not_allowed")

    changes = await svc.expire_stale(db, [user.id, callee.id])
    if await _active_call(db, user.id):
        await _settle(db, background, changes)
        raise AppError(409, "caller_busy")
    if await _active_call(db, callee.id):
        await _settle(db, background, changes)
        raise AppError(409, "callee_busy")

    call = Call(id=uuid.uuid4(), conversation_id=c.id, caller_id=user.id, callee_id=callee.id, kind=body.kind,
                status="ringing", created_at=utcnow())
    db.add(call)
    await _settle(db, background, [*changes, svc.Change(call)])
    return await svc.call_out(db, call, user)


@router.get("/calls/active", response_model=CallOut | None)
async def active_call(background: BackgroundTasks, user: User = Depends(get_current_user), db: AsyncSession = Depends(get_db)):
    """Süren ya da çalan aramam (uygulama açılışı / push'tan soğuk başlangıç için)."""
    await _settle(db, background, await svc.expire_stale(db, [user.id]))
    call = await _active_call(db, user.id)
    return await svc.call_out(db, call, user) if call else None


@router.get("/calls/{call_id}", response_model=CallOut)
async def get_call(call_id: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                   db: AsyncSession = Depends(get_db)):
    return await svc.call_out(db, await _participant_call(db, background, call_id, user), user)


@router.post("/calls/{call_id}/accept", response_model=CallOut)
async def accept_call(call_id: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                      db: AsyncSession = Depends(get_db)):
    call = await _participant_call(db, background, call_id, user)
    if user.id != call.callee_id:
        raise AppError(403, "forbidden")
    if not get_settings().calls_enabled:
        raise AppError(503, "calls_unavailable")
    if call.status != "ringing":
        raise AppError(409, "call_not_ringing")
    change = await svc.transition(db, call, "ongoing")
    if change is None:
        raise AppError(409, "call_not_ringing")
    await _settle(db, background, [change])
    return await svc.call_out(db, call, user)


@router.post("/calls/{call_id}/decline", response_model=CallOut)
async def decline_call(call_id: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                       db: AsyncSession = Depends(get_db)):
    call = await _participant_call(db, background, call_id, user)
    if user.id != call.callee_id:
        raise AppError(403, "forbidden")
    if call.status != "ringing":
        raise AppError(409, "call_not_ringing")
    change = await svc.transition(db, call, "declined")
    if change is None:
        raise AppError(409, "call_not_ringing")
    await _settle(db, background, [change])
    return await svc.call_out(db, call, user)


@router.post("/calls/{call_id}/end", response_model=CallOut)
async def end_call(call_id: uuid.UUID, background: BackgroundTasks, user: User = Depends(get_current_user),
                   db: AsyncSession = Depends(get_db)):
    """Çalarken arayan kapatırsa cancelled, aranan kapatırsa declined; görüşme sürerken ended. Bitmiş aramada etkisizdir."""
    call = await _participant_call(db, background, call_id, user)
    for _ in range(2):  # eşzamanlı bir geçiş olduysa yeni duruma göre bir kez daha dene
        if call.status == "ringing":
            target = "cancelled" if user.id == call.caller_id else "declined"
        elif call.status == "ongoing":
            target = "ended"
        else:
            break
        change = await svc.transition(db, call, target)
        if change:
            await _settle(db, background, [change])
            break
    return await svc.call_out(db, call, user)
