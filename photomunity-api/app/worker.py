"""ARQ worker: `arq app.worker.WorkerSettings`"""
import uuid
from datetime import timedelta

from arq import cron
from arq.connections import RedisSettings
from sqlalchemy import select
from sqlalchemy.orm import selectinload

from app.core import database
from app.core.config import get_settings
from app.core.security import utcnow
from app.models import Contest, PhotoStatus, Subscription, User
from app.services.contests import finalize_if_due, notify_members
from app.services.notifications import deliver
from app.services.photo_pipeline import process_photo


async def process_photo_job(ctx, photo_id: str):
    status = await process_photo(uuid.UUID(photo_id))
    if status == PhotoStatus.published:
        from app.services.ai_tags import configured

        if configured():
            await ctx["redis"].enqueue_job("ai_tag_job", photo_id, _job_id=f"ai_tag:{photo_id}")
    return status


async def ai_tag_job(ctx, photo_id: str):
    """Yayınlanan kare için Claude ile arama etiketleri (anahtar yoksa sessizce atlanır)."""
    from app.services.ai_tags import tag_photo

    return await tag_photo(uuid.UUID(photo_id))


async def ai_tag_backfill_tick(ctx):
    """10 dakikada bir: etiketsiz yayındaki karelerden küçük bir grubu kuyruğa alır (günlük sınır gözetilir)."""
    from app.services.ai_tags import backfill_batch

    async with database.SessionLocal() as db:
        ids = await backfill_batch(db, utcnow())
    for pid in ids:
        await ctx["redis"].enqueue_job("ai_tag_job", str(pid), _job_id=f"ai_tag:{pid}")
    return len(ids)


async def weekly_digest_tick(ctx):
    """Pazartesi 06:00 UTC (09:00 İstanbul): haftalık e-posta özeti. Hafta başına kullanıcı başına bir kez."""
    from app.services.digest import run_weekly_digest

    return await run_weekly_digest(utcnow())


async def report_alert_tick(ctx):
    """Her dakika: yeni şikâyetler için destek adresine özet e-posta (en fazla 10 dakikada bir)."""
    from app.services.report_alerts import send_report_alerts

    return await send_report_alerts(utcnow())


async def contest_tick(ctx):
    """Her 5 dakikada: sonuç tarihi gelen yarışmaları sonuçlandırır, son günü yaklaşanlar için hatırlatır."""
    now = utcnow()
    async with database.SessionLocal() as db:
        created = []
        due = await db.scalars(select(Contest).where(Contest.published_at.is_not(None), Contest.finalized_at.is_(None), Contest.cancelled_at.is_(None),
                                                     Contest.results_at <= now))
        for c in due:
            created += await finalize_if_due(db, c)
        soon = await db.scalars(select(Contest).options(selectinload(Contest.community)).where(
            Contest.published_at.is_not(None), Contest.hidden.is_(False), Contest.deadline_reminder_sent.is_(False),
            Contest.submission_deadline > now, Contest.submission_deadline <= now + timedelta(hours=24)))
        for c in soon:
            created += await notify_members(db, c, c.community.name, "contest_deadline", exclude_entrants=True)
            c.deadline_reminder_sent = True
        await db.commit()
    await deliver([n.id for n in created])


async def theme_tick(ctx):
    """Her 5 dakikada: bitiş zamanı geçen haftalık temaların kazananını belirler."""
    from app.models import WeeklyTheme
    from app.services.themes import finalize_theme

    now = utcnow()
    async with database.SessionLocal() as db:
        created = []
        for t in await db.scalars(select(WeeklyTheme).where(WeeklyTheme.finalized_at.is_(None), WeeklyTheme.ends_at <= now)):
            created += await finalize_theme(db, t)
        await db.commit()
    await deliver([n.id for n in created])


async def reminder_tick(ctx):
    """Her 5 dakikada: etkinlik (24 sa önce) ve çekim planı (24 sa ve 2 sa önce) hatırlatmaları. Bayraklarla tek sefer."""
    from app.api.v1.events import send_event_reminders
    from app.services.plans import send_plan_reminders

    async with database.SessionLocal() as db:
        created = await send_event_reminders(db) + await send_plan_reminders(db)
        await db.commit()
    await deliver([n.id for n in created])


async def plan_weather_tick(ctx):
    """Saatte bir: 48 saat içindeki, hava uyarısı açık planlar için Open-Meteo bulut kontrolü."""
    from app.services.plans import check_plan_weather

    async with database.SessionLocal() as db:
        created = await check_plan_weather(db)
        await db.commit()
    await deliver([n.id for n in created])


async def subscription_tick(ctx):
    """Saatte bir: dönemi bitmiş ama webhook'u gelmemiş abonelikleri kapatır, Pro durumunu yeniden hesaplar."""
    from app.services.billing import recompute_pro

    now = utcnow()
    async with database.SessionLocal() as db:
        stale = await db.scalars(select(Subscription.user_id).where(
            Subscription.status.in_(("active", "grace", "cancelled")), Subscription.period_end <= now).distinct())
        pros_without = await db.scalars(select(User.id).where(User.is_pro.is_(True), User.id.not_in(select(Subscription.user_id))))
        for user_id in {*stale, *pros_without}:
            await recompute_pro(db, user_id)
        await db.commit()


async def call_tick(ctx):
    """20 saniyede bir: 40 sn'dir cevaplanmayan aramaları cevapsız yapar (bildirim, sistem mesajı, oda silme)."""
    from app.services.calls import expire_tick

    await expire_tick()


async def stuck_photo_tick(ctx):
    """10 dakikada bir: 15 dakikadan uzun süredir "processing"te kalan kareleri "işlenemedi" olarak reddeder ve
    sahibine bildirir (worker çöktüyse ya da kuyruğa alınamadıysa kare sonsuza dek beklemesin)."""
    from app.services.photo_pipeline import fail_stuck_photos

    return await fail_stuck_photos()


async def startup(ctx):
    """Worker'ın ürettiği gerçek zamanlı olaylar (ör. cevapsız arama) Redis üzerinden API süreçlerine dağıtılır."""
    from redis.asyncio import from_url

    from app.services.realtime import hub

    try:
        hub.redis = from_url(get_settings().redis_url)
    except Exception:
        hub.redis = None
    # Panelden girilen entegrasyon ayarları; API ile aynı şekilde 60 sn'de bir yenilenir
    from app.services import app_settings

    await app_settings.start()


async def shutdown(ctx):
    from app.services import app_settings

    await app_settings.stop()


class WorkerSettings:
    functions = [process_photo_job, ai_tag_job]
    on_startup = startup
    on_shutdown = shutdown
    cron_jobs = [
        cron(call_tick, second={0, 20, 40}),
        cron(contest_tick, minute=set(range(0, 60, 5)), run_at_startup=True),
        cron(subscription_tick, minute={17}),
        cron(theme_tick, minute=set(range(1, 60, 5))),
        cron(reminder_tick, minute=set(range(2, 60, 5))),
        cron(plan_weather_tick, minute={23}),
        cron(ai_tag_backfill_tick, minute=set(range(4, 60, 10))),
        cron(stuck_photo_tick, minute=set(range(7, 60, 10)), unique=True),
        cron(report_alert_tick, second={30}, unique=True),
        # Uzun sürebilir: büyük kullanıcı sayısında job_timeout'u aşmaması için kendi süresi
        cron(weekly_digest_tick, weekday=0, hour=6, minute=0, timeout=3 * 3600, unique=True),
    ]
    redis_settings = RedisSettings.from_dsn(get_settings().redis_url)
    max_jobs = 4
    job_timeout = 300
