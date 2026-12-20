"""İşlemsel e-postalar (TR/EN). RESEND_API_KEY yoksa e-posta log'a yazılır."""
import html
import logging
from datetime import datetime, timezone

import httpx

from app.core.config import get_settings

log = logging.getLogger("photomunity.email")

TEMPLATES = {
    "verify_email": {
        "tr": ("E-posta adresini doğrula", "Photomunity'ye hoş geldin! Hesabını doğrulamak için butona dokun.", "E-postamı doğrula"),
        "en": ("Verify your email", "Welcome to Photomunity! Tap the button to verify your account.", "Verify my email"),
    },
    "reset_password": {
        "tr": ("Şifreni sıfırla", "Şifre sıfırlama talebi aldık. Bu sen değilsen e-postayı yok sayabilirsin.", "Yeni şifre belirle"),
        "en": ("Reset your password", "We received a password reset request. If it wasn't you, ignore this email.", "Set a new password"),
    },
    "community_invite": {
        "tr": ("Topluluk yöneticiliğine davet edildin", "Bir Photomunity topluluğunda yönetici olarak davet edildin. Kabul etmek için bu e-posta adresiyle hesap oluştur ya da giriş yap.", "Daveti kabul et"),
        "en": ("You're invited to help run a community", "You've been invited as an admin of a Photomunity community. Sign up or log in with this email address to accept.", "Accept invitation"),
    },
    "judge_invite": {
        "tr": ("Jüri daveti", "Bir Photomunity fotoğraf yarışmasında jüri üyesi olarak davet edildin. Kabul etmek için bu e-posta adresiyle hesap oluştur ya da giriş yap.", "Daveti kabul et"),
        "en": ("Invitation to judge", "You've been invited to judge a Photomunity photo contest. Sign up or log in with this email address to accept.", "Accept invitation"),
    },
    "vote_code": {
        "tr": ("Oy verme kodun: {code}", "Fotoğraf yarışmasında oy vermek için bu kodu gir: <strong style=\"font-size:28px;letter-spacing:4px\">{code}</strong><br>Kod 10 dakika geçerlidir. Bu isteği sen yapmadıysan e-postayı yok sayabilirsin.", None),
        "en": ("Your voting code: {code}", "Enter this code to vote in the photo contest: <strong style=\"font-size:28px;letter-spacing:4px\">{code}</strong><br>The code is valid for 10 minutes. If you didn't request it, ignore this email.", None),
    },
    "contest_updated": {
        "tr": ("{contest} yarışmasında değişiklik", "Katıldığın ya da jürisinde olduğun <strong>{contest}</strong> yarışmasında organizatör şu değişiklikleri yaptı:{details}", "Yarışmayı görüntüle"),
        "en": ("Changes to {contest}", "The organizer of <strong>{contest}</strong>, a contest you entered or are judging, made these changes:{details}", "View contest"),
    },
    "password_changed": {
        "tr": ("Şifren değişti", "Hesabının şifresi değiştirildi. Bu sen değilsen hemen bizimle iletişime geç.", None),
        "en": ("Your password was changed", "Your account password was changed. If this wasn't you, contact us right away.", None),
    },
}


# Yarışma değişikliği e-postasında alan adları ve tarih biçimi (UTC)
FIELD_LABELS = {
    "title": {"tr": "Başlık", "en": "Title"},
    "description": {"tr": "Açıklama", "en": "Description"},
    "rules": {"tr": "Kurallar", "en": "Rules"},
    "prizes": {"tr": "Ödüller", "en": "Prizes"},
    "submission_deadline": {"tr": "Son gönderim", "en": "Submission deadline"},
    "voting_end": {"tr": "Oylama bitişi", "en": "Voting ends"},
    "results_at": {"tr": "Sonuç ilanı", "en": "Results"},
}
_UPDATED = {"tr": "güncellendi", "en": "updated"}
_MONTHS_EN = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


def format_dt(value: str | datetime, locale: str) -> str:
    dt = datetime.fromisoformat(value) if isinstance(value, str) else value
    dt = (dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)).astimezone(timezone.utc)
    if locale == "tr":
        return dt.strftime("%d.%m.%Y %H:%M") + " UTC"
    return f"{_MONTHS_EN[dt.month - 1]} {dt.day}, {dt.year} {dt:%H:%M} UTC"


def changes_html(changes: list[dict], locale: str) -> str:
    """changes: [{"field", "old"?, "new"?}] — tarih alanlarında old/new ISO metindir, başlıkta düz metindir."""
    lang = "tr" if locale == "tr" else "en"
    items = []
    for ch in changes:
        label = FIELD_LABELS.get(ch["field"], {}).get(lang, ch["field"])
        if ch["field"] in ("submission_deadline", "voting_end", "results_at") and ch.get("old") and ch.get("new"):
            line = f"<strong>{label}:</strong> {format_dt(ch['old'], lang)} → {format_dt(ch['new'], lang)}"
        elif ch["field"] == "title" and ch.get("old") and ch.get("new"):
            line = f"<strong>{label}:</strong> {html.escape(ch['old'])} → {html.escape(ch['new'])}"
        else:
            line = f"<strong>{label}</strong> {_UPDATED[lang]}"
        items.append(f"<li>{line}</li>")
    return f'<ul style="padding-left:20px">{"".join(items)}</ul>' if items else ""


DIGEST_TEXT = {
    "tr": {
        "subject": "Photomunity'de haftan", "intro": "Merhaba {name}, geçen 7 günün özeti:",
        "likes": "beğeni", "comments": "yorum", "followers": "yeni takipçi",
        "top": "Haftanın en çok beğenilen karen", "top_likes": "{n} beğeni",
        "theme": "Bu haftanın teması", "theme_cta": "Temaya katıl",
        "events": "Topluluklarında yaklaşan etkinlikler", "contests": "Son günü yaklaşan yarışmalar",
        "deadline": "Son gönderim: {date}", "popular": "Takip ettiklerinden öne çıkanlar",
        "open": "Photomunity'yi aç", "empty": "(Bu hafta gösterilecek bir şey yok; bu kullanıcıya e-posta gönderilmez.)",
        "footer": "Bu e-postayı haftalık özet açık olduğu için aldın.", "unsubscribe": "Haftalık özetten çık",
    },
    "en": {
        "subject": "Your week on Photomunity", "intro": "Hi {name}, here's your last 7 days:",
        "likes": "likes", "comments": "comments", "followers": "new followers",
        "top": "Your most liked photo this week", "top_likes": "{n} likes",
        "theme": "This week's theme", "theme_cta": "Join the theme",
        "events": "Upcoming events in your communities", "contests": "Contests closing soon",
        "deadline": "Deadline: {date}", "popular": "Popular from people you follow",
        "open": "Open Photomunity", "empty": "(Nothing to show this week; this user won't get an email.)",
        "footer": "You're receiving this because the weekly digest is on.", "unsubscribe": "Unsubscribe from the weekly digest",
    },
}


SUPPORT_LINE = {"tr": "Yardım mı lazım? Bize yaz: {email}", "en": "Need help? Write to us: {email}"}


def support_footer(locale: str) -> str:
    """Panelde destek (ya da iletişim) e-postası girilmişse e-postanın altına eklenen satır; yoksa boş."""
    address = get_settings().effective_support_email
    if not address:
        return ""
    lang = "tr" if locale == "tr" else "en"
    e = html.escape(address)
    link = f'<a href="mailto:{e}" style="color:#888">{e}</a>'
    return (f'<p style="font-size:12px;color:#888;margin-top:32px;border-top:1px solid #eee;padding-top:16px">'
            f'{SUPPORT_LINE[lang].format(email=link)}</p>')


def render_weekly_digest(locale: str, p: dict, unsubscribe_link: str | None) -> tuple[str, str]:
    """p: services.digest.build_digest çıktısı (URL'ler ve metinler hazır)."""
    lang = "tr" if locale == "tr" else "en"
    t = DIGEST_TEXT[lang]
    e = html.escape
    h2 = 'style="font-size:17px;letter-spacing:-0.01em;margin:28px 0 10px"'
    muted = "color:#666;font-size:14px"
    parts = [f'<p style="font-size:16px;line-height:1.5;color:#444">{e(t["intro"].format(name=p.get("name") or ""))}</p>']
    stats = p.get("stats") or {}
    cells = "".join(
        f'<td style="padding:14px 8px;text-align:center;background:#f5f5f5;border-radius:12px">'
        f'<div style="font-size:24px;font-weight:700">{int(stats.get(k, 0))}</div><div style="{muted}">{t[k]}</div></td>'
        for k in ("likes", "comments", "followers"))
    parts.append(f'<table role="presentation" width="100%" cellspacing="6" style="border-collapse:separate"><tr>{cells}</tr></table>')
    if top := p.get("top_photo"):
        parts.append(f'<h2 {h2}>{t["top"]}</h2><a href="{e(top["url"])}"><img src="{e(top["thumb"])}" alt="" width="456" '
                     f'style="width:100%;max-width:456px;border-radius:12px;display:block"></a>'
                     f'<p style="{muted}">{e(top.get("title") or "")} · {t["top_likes"].format(n=int(top["likes"]))}</p>')
    if theme := p.get("theme"):
        parts.append(f'<h2 {h2}>{t["theme"]}</h2><p style="font-size:15px;margin:0"><a href="{e(theme["url"])}" '
                     f'style="color:#111;font-weight:600">{e(theme["title"])}</a></p>')
    if events := p.get("events"):
        items = "".join(f'<li style="margin:6px 0"><a href="{e(ev["url"])}" style="color:#111;font-weight:600">{e(ev["title"])}</a>'
                        f'<br><span style="{muted}">{e(ev["community"])} · {e(ev["when"])} · {e(ev.get("place") or "")}</span></li>'
                        for ev in events)
        parts.append(f'<h2 {h2}>{t["events"]}</h2><ul style="padding-left:18px;margin:0">{items}</ul>')
    if contests := p.get("contests"):
        items = "".join(f'<li style="margin:6px 0"><a href="{e(c["url"])}" style="color:#111;font-weight:600">{e(c["title"])}</a>'
                        f'<br><span style="{muted}">{e(c["community"])} · {t["deadline"].format(date=e(c["deadline"]))}</span></li>'
                        for c in contests)
        parts.append(f'<h2 {h2}>{t["contests"]}</h2><ul style="padding-left:18px;margin:0">{items}</ul>')
    if popular := p.get("popular"):
        cells = "".join(f'<td width="33%" style="padding:3px;vertical-align:top"><a href="{e(ph["url"])}">'
                        f'<img src="{e(ph["thumb"])}" alt="" width="148" style="width:100%;border-radius:10px;display:block"></a>'
                        f'<div style="{muted};margin-top:4px">@{e(ph["username"])}</div></td>' for ph in popular)
        parts.append(f'<h2 {h2}>{t["popular"]}</h2><table role="presentation" width="100%"><tr>{cells}</tr></table>')
    if not p.get("meaningful", True):
        parts.append(f'<p style="{muted}">{t["empty"]}</p>')
    if p.get("home_url"):
        parts.append(f'<p style="margin:32px 0"><a href="{e(p["home_url"])}" style="background:#111;color:#fff;'
                     f'padding:14px 22px;border-radius:999px;text-decoration:none;font-weight:600">{t["open"]}</a></p>')
    footer = e(t["footer"])
    if unsubscribe_link:
        footer += f' <a href="{e(unsubscribe_link)}" style="color:#888">{t["unsubscribe"]}</a>'
    if address := get_settings().effective_support_email:
        footer += "<br>" + SUPPORT_LINE[lang].format(email=f'<a href="mailto:{e(address)}" style="color:#888">{e(address)}</a>')
    parts.append(f'<p style="font-size:12px;color:#888;margin-top:32px;border-top:1px solid #eee;padding-top:16px">{footer}</p>')
    subject = t["subject"]
    page = (
        '<div style="font-family:-apple-system,Segoe UI,Roboto,sans-serif;max-width:520px;margin:auto;'
        'padding:32px;color:#111">'
        '<p style="font-size:20px;font-weight:700;letter-spacing:-0.02em">Photomunity</p>'
        f'<h1 style="font-size:24px;letter-spacing:-0.02em">{e(subject)}</h1>{"".join(parts)}</div>'
    )
    return subject, page


def render(template: str, locale: str, link: str | None = None, code: str | None = None,
           params: dict | None = None) -> tuple[str, str]:
    if template == "weekly_digest":
        return render_weekly_digest(locale, params or {}, link)
    if template == "report_alert":
        from app.services.report_alerts import render_report_alert

        return render_report_alert(locale, (params or {}).get("reports") or [], link or "")
    subject, body, cta = TEMPLATES[template].get(locale, TEMPLATES[template]["en"])
    if code is not None:
        subject, body = subject.format(code=html.escape(code)), body.format(code=html.escape(code))
    if params is not None:
        values = {k: html.escape(str(v)) for k, v in params.items() if k != "changes"}
        values["details"] = changes_html(params.get("changes") or [], locale)
        # Konu satırı düz metindir (HTML kaçışı yalnız gövdeye)
        subject = subject.format(**{k: str(v) for k, v in params.items() if k != "changes"}, details="")
        body = body.format(**values)
    button = (
        f'<p style="margin:32px 0"><a href="{html.escape(link)}" style="background:#111;color:#fff;'
        f'padding:14px 22px;border-radius:999px;text-decoration:none;font-weight:600">{cta}</a></p>'
        if link and cta else ""
    )
    page = (
        '<div style="font-family:-apple-system,Segoe UI,Roboto,sans-serif;max-width:520px;margin:auto;'
        'padding:32px;color:#111">'
        '<p style="font-size:20px;font-weight:700;letter-spacing:-0.02em">Photomunity</p>'
        f'<h1 style="font-size:24px;letter-spacing:-0.02em">{html.escape(subject)}</h1>'
        f'<p style="font-size:16px;line-height:1.5;color:#444">{body}</p>{button}{support_footer(locale)}</div>'
    )
    return subject, page


async def send_template(to: str, template: str, locale: str, link: str | None = None, code: str | None = None,
                        params: dict | None = None, headers: dict[str, str] | None = None) -> None:
    """headers: e-postaya eklenecek ek başlıklar (ör. List-Unsubscribe). weekly_digest'te link abonelikten çıkma adresidir."""
    s = get_settings()
    subject, page = render(template, locale, link, code, params)
    if not s.resend_api_key:
        log.info("E-posta (dev) -> %s | %s | %s", to, subject, link or code or "")
        return
    payload = {"from": s.email_from, "to": [to], "subject": subject, "html": page}
    if headers:
        payload["headers"] = headers
    try:
        async with httpx.AsyncClient(timeout=10) as client:
            r = await client.post(
                "https://api.resend.com/emails",
                headers={"Authorization": f"Bearer {s.resend_api_key}"},
                json=payload,
            )
            r.raise_for_status()
    except httpx.HTTPError:
        log.exception("E-posta gönderilemedi: %s", to)
