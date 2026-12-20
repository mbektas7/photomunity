"""Yeni şikâyet e-posta uyarısı (App Review 1.2: şikâyetlere zamanında müdahale).

Uygulama içi bildirim ve push şikâyet anında gider (api.v1.moderation). Bu modül, panelde girilmiş destek
adresine (support_email, boşsa contact_email) özet e-posta gönderir: worker her dakika çağırır; son e-postadan
bu yana en az THROTTLE geçtiyse, henüz e-postaya girmemiş açık şikâyetlerin hepsini tek e-postada toplar.
Adres yoksa hiçbir şey işaretlenmez; adres girildiğinde bekleyenler ilk özette gelir.
"""
import html
import logging
from collections import Counter
from datetime import datetime, timedelta

from sqlalchemy import func, select, update

from app.core import database
from app.core.config import get_settings
from app.core.security import as_aware
from app.models import Report, User
from app.services.email import send_template
from app.services.notifications import REPORT_TARGET_TEXT

log = logging.getLogger("photomunity.report_alerts")

THROTTLE = timedelta(minutes=10)
LIST_LIMIT = 20

REASON_TEXT = {
    "tr": {"spam": "spam", "nudity": "çıplaklık", "violence": "şiddet", "harassment": "taciz", "copyright": "telif",
           "other": "diğer"},
    "en": {"spam": "spam", "nudity": "nudity", "violence": "violence", "harassment": "harassment",
           "copyright": "copyright", "other": "other"},
}
ALERT_TEXT = {
    "tr": {"subject": "{n} yeni şikâyet incelenmeyi bekliyor",
           "intro": "Photomunity'de yeni şikâyetler var. Apple ve Google, şikâyetlere kısa sürede müdahale edilmesini bekler.",
           "more": "…ve {n} şikâyet daha.", "cta": "Şikâyetleri incele"},
    "en": {"subject": "{n} new report(s) awaiting review",
           "intro": "There are new reports on Photomunity. Apple and Google expect reports to be handled promptly.",
           "more": "…and {n} more.", "cta": "Review reports"},
}


def render_report_alert(locale: str, reports: list[Report], link: str) -> tuple[str, str]:
    lang = "tr" if locale == "tr" else "en"
    t = ALERT_TEXT[lang]
    e = html.escape
    counts = Counter(r.target_type for r in reports)
    summary = ", ".join(f"{n} {REPORT_TARGET_TEXT[lang].get(k, k)}" for k, n in counts.most_common())
    items = "".join(
        f'<li style="margin:4px 0">{e(REPORT_TARGET_TEXT[lang].get(r.target_type, r.target_type))} · '
        f'{e(REASON_TEXT[lang].get(r.reason.value, r.reason.value))}'
        + (f' — <span style="color:#666">“{e((r.note or "")[:140])}”</span>' if r.note else "")
        + "</li>" for r in reports[:LIST_LIMIT])
    more = f'<p style="color:#666;font-size:14px">{t["more"].format(n=len(reports) - LIST_LIMIT)}</p>' if len(reports) > LIST_LIMIT else ""
    subject = t["subject"].format(n=len(reports))
    page = (
        '<div style="font-family:-apple-system,Segoe UI,Roboto,sans-serif;max-width:520px;margin:auto;padding:32px;color:#111">'
        '<p style="font-size:20px;font-weight:700;letter-spacing:-0.02em">Photomunity</p>'
        f'<h1 style="font-size:24px;letter-spacing:-0.02em">{e(subject)}</h1>'
        f'<p style="font-size:16px;line-height:1.5;color:#444">{e(t["intro"])}</p>'
        f'<p style="font-size:15px;font-weight:600">{e(summary)}</p>'
        f'<ul style="padding-left:18px;font-size:14px">{items}</ul>{more}'
        f'<p style="margin:32px 0"><a href="{e(link)}" style="background:#111;color:#fff;padding:14px 22px;'
        f'border-radius:999px;text-decoration:none;font-weight:600">{t["cta"]}</a></p></div>'
    )
    return subject, page


async def send_report_alerts(now: datetime) -> int:
    """Bekleyen şikâyetler için en fazla 10 dakikada bir özet e-posta. Gönderilen e-postadaki şikâyet sayısı döner."""
    s = get_settings()
    to = s.effective_support_email
    if not to:
        return 0
    async with database.SessionLocal() as db:
        last = await db.scalar(select(func.max(Report.alert_emailed_at)))
        if last is not None and as_aware(now) - as_aware(last) < THROTTLE:
            return 0
        pending = list(await db.scalars(select(Report).where(Report.alert_emailed_at.is_(None), Report.status == "open")
                                        .order_by(Report.created_at.desc())))
        if not pending:
            return 0
        owner_locale = await db.scalar(select(User.locale).where(
            func.lower(User.username) == s.admin_owner_username.lower()))
        locale = "en" if owner_locale == "en" else "tr"
        link = f"{s.frontend_url.rstrip('/')}/{locale}/admin/reports"
        await send_template(to, "report_alert", locale, link=link, params={"reports": pending})
        await db.execute(update(Report).where(Report.id.in_([r.id for r in pending])).values(alert_emailed_at=now))
        await db.commit()
        log.info("Şikâyet uyarısı gönderildi: %s şikâyet -> destek adresi", len(pending))
        return len(pending)
