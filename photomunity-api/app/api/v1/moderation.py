import uuid

from fastapi import APIRouter, BackgroundTasks, Depends, Query, Response
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.deps import get_current_user
from app.core.config import get_settings
from app.core.database import get_db, insert_ignore
from app.core.errors import AppError
from app.models import Comment, Message, Photo, Report, ReportReason, User
from app.schemas import ReportIn, ReportOut, ResolveReportIn
from app.services.notifications import deliver, notify
from app.services.ratelimit import rate_limit

router = APIRouter(tags=["moderation"])


async def require_admin(user: User = Depends(get_current_user)) -> User:
    if not user.is_admin:
        raise AppError(403, "forbidden")
    return user


async def _check_target(db: AsyncSession, user: User, target_type: str, target_id: uuid.UUID):
    """Şikâyet edilen hedef var mı ve kişi onu görebiliyor mu; değilse 404 (varlığı sızdırılmaz)."""
    from app.models import ChatGroup, ChatGroupMember, Community, CommunityEvent, Conversation, Critique

    model = {"photo": Photo, "user": User, "comment": Comment, "message": Message, "community": Community,
             "group": ChatGroup, "critique": Critique, "event": CommunityEvent}[target_type]
    target = await db.get(model, target_id)
    if not target:
        raise AppError(404, "not_found")
    if target_type == "message":  # yalnız sohbetin tarafları / grubun aktif üyeleri ve başkasının mesajı
        if target.group_id is not None:
            from app.core.security import as_aware

            member = await db.get(ChatGroupMember, (target.group_id, user.id))
            if (not member or member.status != "active" or target.sender_id == user.id or target.system
                    or not member.joined_at or as_aware(target.created_at) < as_aware(member.joined_at)):
                raise AppError(404, "not_found")
        else:
            conv = await db.get(Conversation, target.conversation_id)
            if user.id not in (conv.user_low_id, conv.user_high_id) or target.sender_id == user.id:
                raise AppError(404, "not_found")
    elif target_type == "community":  # site yönetiminin gizlediği topluluk görünmez
        if target.hidden:
            raise AppError(404, "not_found")
    elif target_type == "event":
        community = await db.get(Community, target.community_id)
        if not community or community.hidden:
            raise AppError(404, "not_found")
    elif target_type == "group":  # yalnız grubun üyeleri ve davetlileri grubu görür
        member = await db.get(ChatGroupMember, (target.id, user.id))
        if not member or member.status not in ("active", "invited"):
            raise AppError(404, "not_found")
    elif target_type == "critique":  # fotoğrafı görebilen, başkasının eleştirisini şikâyet eder
        from app.api.v1.critiques import _photo

        if target.user_id == user.id:
            raise AppError(404, "not_found")
        await _photo(db, target.photo_id, user)
    return target


@router.post("/reports", status_code=201, dependencies=[rate_limit("report", 20, 3600, by="user")])
async def create_report(body: ReportIn, background: BackgroundTasks, user: User = Depends(get_current_user),
                        db: AsyncSession = Depends(get_db)):
    target = await _check_target(db, user, body.target_type, body.target_id)
    if await db.scalar(select(Report.id).where(Report.reporter_id == user.id, Report.target_type == body.target_type,
                                               Report.target_id == body.target_id)):
        raise AppError(409, "already_reported")
    report_id = uuid.uuid4()
    # Çift gönderimde ikinci istek benzersizlik hatasına (500) düşmez, "zaten bildirdin" alır
    if not await insert_ignore(db, Report, id=report_id, reporter_id=user.id, target_type=body.target_type,
                               target_id=body.target_id, reason=ReportReason(body.reason), note=body.note, status="open"):
        raise AppError(409, "already_reported")
    report = await db.get(Report, report_id)

    # Yeterince farklı kişi şikayet ettiyse fotoğraf yönetici incelemesine kadar gizlenir. Yalnız e-postası
    # doğrulanmış, etkin hesapların şikâyetleri sayılır (sahte hesaplarla toplu gizletmeyi zorlaştırır).
    if body.target_type == "photo":
        count = await db.scalar(select(func.count(func.distinct(Report.reporter_id))).join(User, User.id == Report.reporter_id).where(
            Report.target_type == "photo", Report.target_id == body.target_id, Report.status == "open",
            User.email_verified.is_(True), User.is_active.is_(True)))
        if count >= get_settings().report_auto_hide_threshold:
            target.hidden = True
    # Site yöneticilerine uygulama içi bildirim + push (e-posta özeti worker'da, en fazla 10 dakikada bir)
    created = await notify_admins_new_report(db, report)
    await db.commit()
    if created:
        background.add_task(deliver, created)
    return {"status": "received"}


async def notify_admins_new_report(db: AsyncSession, report: Report) -> list[uuid.UUID]:
    admin_ids = list(await db.scalars(select(User.id).where(User.is_admin.is_(True), User.is_active.is_(True),
                                                            User.id != report.reporter_id)))
    ids = []
    for admin_id in admin_ids:
        n = await notify(db, user_id=admin_id, type="report_new",
                         data={"report_id": str(report.id), "target_type": report.target_type})
        if n is not None:
            ids.append(n.id)
    return ids


@router.get("/admin/reports", response_model=list[ReportOut])
async def list_reports(status: str = Query("open"), limit: int = Query(100, le=500),
                       _: User = Depends(require_admin), db: AsyncSession = Depends(get_db)):
    rows = await db.scalars(select(Report).where(Report.status == status).order_by(Report.created_at.desc()).limit(limit))
    return [ReportOut.model_validate(r) for r in rows]


async def _responsible_user(db: AsyncSession, target_type: str, target_id: uuid.UUID) -> uuid.UUID | None:
    """Şikâyet hedefinden sorumlu kişi: kullanıcının kendisi ya da içeriğin yazarı / sahibi / kurucusu."""
    from app.models import ChatGroup, Community, CommunityEvent, Critique

    if target_type == "user":
        return target_id
    model, attr = {"photo": (Photo, "user_id"), "comment": (Comment, "user_id"), "message": (Message, "sender_id"),
                   "critique": (Critique, "user_id"), "community": (Community, "owner_id"),
                   "group": (ChatGroup, "created_by"), "event": (CommunityEvent, "created_by")}.get(target_type, (None, None))
    target = await db.get(model, target_id) if model else None
    return getattr(target, attr) if target else None


@router.post("/admin/reports/{report_id}/resolve", status_code=204)
async def resolve_report(report_id: uuid.UUID, body: ResolveReportIn, _: User = Depends(require_admin),
                         db: AsyncSession = Depends(get_db)):
    report = await db.get(Report, report_id)
    if not report:
        raise AppError(404, "not_found")
    if body.action == "hide_photo" and report.target_type == "photo":
        photo = await db.get(Photo, report.target_id)
        if photo:
            photo.hidden = True
    elif body.action == "disable_user":
        user_id = await _responsible_user(db, report.target_type, report.target_id)
        target = await db.get(User, user_id) if user_id else None
        if not target:
            raise AppError(422, "no_author")
        target.is_active = False
    elif body.action == "dismiss" and report.target_type == "photo":
        # Otomatik gizlenmiş fotoğraf şikayetler reddedilince geri açılır
        photo = await db.get(Photo, report.target_id)
        if photo:
            photo.hidden = False
    # Aynı hedefe ait tüm açık şikayetler birlikte kapanır
    others = await db.scalars(select(Report).where(Report.target_type == report.target_type,
                                                   Report.target_id == report.target_id, Report.status == "open"))
    for r in others:
        r.status, r.resolution = "resolved", body.action
    await db.commit()
    return Response(status_code=204)
