"""Yönetim panelinden girilen entegrasyon ayarları (API anahtarları, model adı, sınırlar...).

- Değerler `app_settings` tablosunda Fernet ile şifreli durur. Şifreleme anahtarı SETTINGS_ENCRYPTION_KEY'den,
  o yoksa JWT_SECRET'tan HKDF-SHA256 ile türetilir. SETTINGS_ENCRYPTION_KEY tanımlı değilken JWT_SECRET
  değişirse kayıtlı değerler çözülemez: uygulama .env değerine döner, panel "Okunamıyor" gösterir.
- Veritabanındaki değer .env'in önüne geçer; satır silinince süreç başlarken alınan .env değeri geri gelir.
- Değerler önbellekteki Settings nesnesine (get_settings()) yazılır; servisler her çağrıda oradan okur.
  API ve worker başlarken yükler, 60 sn'de bir değişiklik var mı diye bakar (count + max(updated_at));
  değişikliği yapan API süreci hemen uygular. İlgili istemci önbellekleri (FCM, APNs, Claude, Rekognition) sıfırlanır.
- Yalnız çalışırken değiştirilmesi güvenli alanlar yönetilir. DATABASE_URL, REDIS_URL, S3, JWT_SECRET,
  SETTINGS_ENCRYPTION_KEY, alan adı/CORS, LIVEKIT_* ve NEXT_PUBLIC_* .env'de kalır.
"""
import asyncio
import base64
import importlib
import json
import logging
import re
from dataclasses import dataclass
from functools import lru_cache
from typing import Any, Literal

from cryptography.fernet import Fernet, InvalidToken
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.config import get_settings

log = logging.getLogger("photomunity.app_settings")

Group = Literal["legal", "ai", "media", "email", "push", "payments", "security", "moderation"]
Kind = Literal["string", "int", "float", "bool", "multiline", "choice"]
GROUPS: tuple[str, ...] = ("legal", "ai", "media", "email", "push", "payments", "security", "moderation")
REFRESH_SECONDS = 60
# Basit ama sıkı e-posta biçimi (tek adres, boşluk/köşeli parantez yok)
EMAIL_PATTERN = r"^[A-Za-z0-9._%+\-]+@[A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9\-]*[A-Za-z0-9])?)*\.[A-Za-z]{2,}$"
_HKDF_INFO = b"photomunity app_settings v1"


@dataclass(frozen=True)
class SettingDef:
    key: str
    group: Group
    label_tr: str
    label_en: str
    help_tr: str
    help_en: str
    secret: bool = False
    kind: Kind = "string"
    testable: bool = False
    min: float | None = None
    max: float | None = None
    max_length: int = 500
    choices: tuple[str, ...] = ()
    prefixes: tuple[str, ...] = ()
    pattern: str | None = None


def _d(*args, **kw) -> SettingDef:
    return SettingDef(*args, **kw)


REGISTRY: tuple[SettingDef, ...] = (
    # ---- Yasal ve iletişim (gizli değil; GET /site-info ile herkese açık)
    _d("legal_entity_name", "legal", "Şirket unvanı / ad soyad", "Company name / full name",
       "Hizmeti sunan gerçek ya da tüzel kişi (KVKK'da veri sorumlusu). Gizlilik politikası ve kullanım koşullarında görünür.",
       "The person or company operating the service (data controller). Shown in the privacy policy and terms.",
       max_length=200),
    _d("legal_address", "legal", "Açık adres", "Postal address",
       "Yasal metinlerde görünen posta adresi. Birden çok satır yazılabilir.",
       "Postal address shown in the legal texts. Multiple lines are allowed.",
       kind="multiline", max_length=500),
    _d("contact_email", "legal", "İletişim e-postası", "Contact email",
       "Genel ve yasal talepler (KVKK/GDPR başvuruları) için. Gizlilik politikası ve koşullarda görünür.",
       "For general and legal requests (privacy requests). Shown in the privacy policy and terms.",
       max_length=254, pattern=EMAIL_PATTERN),
    _d("support_email", "legal", "Destek e-postası", "Support email",
       "Destek sayfasında ve e-postaların altında görünür; yeni şikâyet uyarıları da buraya gider. Boşsa iletişim e-postası kullanılır.",
       "Shown on the support page and in email footers; new-report alerts go here too. Falls back to the contact email when empty.",
       max_length=254, pattern=EMAIL_PATTERN),
    # ---- Yapay zekâ
    _d("anthropic_api_key", "ai", "Claude API anahtarı", "Claude API key",
       "platform.claude.com → API Keys. Fotoğraf etiketleri için; boşsa etiketleme kapalı.",
       "platform.claude.com → API Keys. Used for photo tags; tagging is off when empty.",
       secret=True, testable=True, prefixes=("sk-ant-",)),
    _d("ai_tag_model", "ai", "Etiket modeli", "Tagging model",
       "Claude model kimliği (ör. claude-opus-5-5). Test, anahtarla bu modelin erişilebilir olduğunu doğrular.",
       "Claude model id (e.g. claude-opus-5-5). The key test checks this model is reachable.",
       max_length=100, pattern=r"^[a-z0-9][a-z0-9.\-]*$"),
    _d("ai_tag_daily_limit", "ai", "Günlük etiket sınırı", "Daily tagging limit",
       "UTC günü başına en fazla bu kadar etiketleme denemesi (maliyet sınırı). 0 = kapalı.",
       "Maximum tagging attempts per UTC day (cost cap). 0 = off.", kind="int", min=0, max=1_000_000),
    _d("ai_tag_backfill_batch", "ai", "Geriye dönük etiket grubu", "Backfill batch size",
       "10 dakikada bir etiketsiz eski karelerden kuyruğa alınan sayı.",
       "Untagged older photos queued every 10 minutes.", kind="int", min=0, max=500),
    # ---- Medya
    _d("giphy_api_key", "media", "GIPHY API anahtarı", "GIPHY API key",
       "developers.giphy.com → Create an App → API. Mesajlarda GIF ve çıkartma; boşsa kapalı.",
       "developers.giphy.com → Create an App → API. GIFs and stickers in messages; off when empty.",
       secret=True, testable=True),
    # ---- E-posta
    _d("resend_api_key", "email", "Resend API anahtarı", "Resend API key",
       "resend.com → API Keys (Sending access). Boşsa e-postalar yalnız log'a yazılır. Test, size bir e-posta gönderir.",
       "resend.com → API Keys (Sending access). Emails are only logged when empty. The test sends you an email.",
       secret=True, testable=True, prefixes=("re_",)),
    _d("email_from", "email", "Gönderen adresi", "From address",
       "Resend'de doğrulanmış alan adından, ör. Photomunity <no-reply@photomunity.com>.",
       "From a domain verified in Resend, e.g. Photomunity <no-reply@photomunity.com>.",
       max_length=200, pattern=r"^([^<>@\r\n]*<[^<>@\s]+@[^<>@\s]+\.[^<>@\s]+>|[^<>@\s]+@[^<>@\s]+\.[^<>@\s]+)$"),
    # ---- Bildirimler
    _d("fcm_service_account_json", "push", "Firebase servis hesabı (JSON)", "Firebase service account (JSON)",
       "Firebase Console → Proje ayarları → Hizmet hesapları → Yeni özel anahtar oluştur. Dosyanın tüm içeriğini yapıştırın.",
       "Firebase Console → Project settings → Service accounts → Generate new private key. Paste the whole file.",
       secret=True, kind="multiline", testable=True, max_length=20_000),
    _d("apns_private_key", "push", "APNs anahtarı (.p8)", "APNs key (.p8)",
       "developer.apple.com → Certificates, IDs & Profiles → Keys → APNs. .p8 dosyasının içeriği (iOS gelen arama push'u).",
       "developer.apple.com → Certificates, IDs & Profiles → Keys → APNs. Contents of the .p8 file (iOS incoming-call push).",
       secret=True, kind="multiline", testable=True, max_length=5_000),
    _d("apns_key_id", "push", "APNs Key ID", "APNs Key ID",
       "Anahtarın 10 karakterlik kimliği (Keys listesinde).", "The key's 10-character id (in the Keys list).",
       max_length=10, pattern=r"^[A-Z0-9]{10}$"),
    _d("apns_team_id", "push", "Apple Team ID", "Apple Team ID",
       "developer.apple.com → Membership → Team ID.", "developer.apple.com → Membership → Team ID.",
       max_length=10, pattern=r"^[A-Z0-9]{10}$"),
    _d("apns_topic", "push", "iOS paket kimliği", "iOS bundle id",
       "Uygulamanın bundle id'si; VoIP konusu <bundle id>.voip olur.", "The app's bundle id; the VoIP topic is <bundle id>.voip.",
       max_length=155, pattern=r"^[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)+$"),
    _d("apns_use_sandbox", "push", "APNs sandbox", "APNs sandbox",
       "Yalnız Xcode'dan yüklenen geliştirme sürümleri için açın; TestFlight/App Store için kapalı.",
       "Only for development builds installed from Xcode; off for TestFlight/App Store.", kind="bool"),
    # ---- Ödemeler
    _d("stripe_secret_key", "payments", "Stripe gizli anahtarı", "Stripe secret key",
       "dashboard.stripe.com → Developers → API keys → Secret key (sk_live_… / sk_test_…) ya da kısıtlı anahtar (rk_…).",
       "dashboard.stripe.com → Developers → API keys → Secret key (sk_live_… / sk_test_…) or a restricted key (rk_…).",
       secret=True, testable=True, prefixes=("sk_", "rk_")),
    _d("stripe_webhook_secret", "payments", "Stripe webhook imza anahtarı", "Stripe webhook signing secret",
       "dashboard.stripe.com → Developers → Webhooks → uç nokta → Signing secret (whsec_…).",
       "dashboard.stripe.com → Developers → Webhooks → endpoint → Signing secret (whsec_…).",
       secret=True, prefixes=("whsec_",)),
    _d("stripe_price_monthly", "payments", "Stripe aylık fiyat kimliği", "Stripe monthly price id",
       "Stripe → Product catalog → Pro → aylık fiyat (price_…).", "Stripe → Product catalog → Pro → monthly price (price_…).",
       max_length=100, prefixes=("price_",)),
    _d("stripe_price_yearly", "payments", "Stripe yıllık fiyat kimliği", "Stripe yearly price id",
       "Stripe → Product catalog → Pro → yıllık fiyat (price_…).", "Stripe → Product catalog → Pro → yearly price (price_…).",
       max_length=100, prefixes=("price_",)),
    _d("revenuecat_secret_key", "payments", "RevenueCat gizli API anahtarı", "RevenueCat secret API key",
       "app.revenuecat.com → Project settings → API keys → Secret key (sk_…). Satın alma sonrası anında senkron.",
       "app.revenuecat.com → Project settings → API keys → Secret key (sk_…). Instant sync after purchase.",
       secret=True, prefixes=("sk_",)),
    _d("revenuecat_webhook_auth", "payments", "RevenueCat webhook yetkisi", "RevenueCat webhook authorization",
       "RevenueCat → Integrations → Webhooks → Authorization header değeri; aynısını burada girin.",
       "RevenueCat → Integrations → Webhooks → Authorization header value; enter the same here.", secret=True),
    _d("revenuecat_entitlement", "payments", "RevenueCat yetki kimliği", "RevenueCat entitlement id",
       "RevenueCat → Entitlements altındaki Pro yetkisinin kimliği (varsayılan: pro).",
       "Identifier of the Pro entitlement under RevenueCat → Entitlements (default: pro).", max_length=100),
    # ---- Güvenlik
    _d("turnstile_secret", "security", "Cloudflare Turnstile gizli anahtarı", "Cloudflare Turnstile secret key",
       "dash.cloudflare.com → Turnstile → site → Secret key. Halk oylamasında bot doğrulaması; boşsa atlanır.",
       "dash.cloudflare.com → Turnstile → site → Secret key. Bot check for public voting; skipped when empty.",
       secret=True, testable=True, max_length=200),
    _d("apple_signin_key_id", "security", "Apple ile giriş Key ID", "Sign in with Apple Key ID",
       "developer.apple.com → Keys → Sign in with Apple yetkili anahtarın 10 karakterlik kimliği. Hesap silinince "
       "Apple erişimini iptal etmek için (App Store zorunluluğu). Boşsa APNs anahtarı kullanılır (o anahtarda "
       "Sign in with Apple yetkisi açık olmalı). Team ID: Bildirimler → Apple Team ID.",
       "developer.apple.com → Keys → the 10-character id of a key with Sign in with Apple enabled. Used to revoke "
       "Apple access when an account is deleted (App Store requirement). When empty the APNs key is used (it must "
       "have Sign in with Apple enabled). Team ID: Push → Apple Team ID.",
       max_length=10, pattern=r"^[A-Z0-9]{10}$"),
    _d("apple_signin_private_key", "security", "Apple ile giriş anahtarı (.p8)", "Sign in with Apple key (.p8)",
       "Sign in with Apple yetkili .p8 dosyasının içeriği.", "Contents of the .p8 file with Sign in with Apple enabled.",
       secret=True, kind="multiline", max_length=5_000),
    # ---- Moderasyon
    _d("moderation_provider", "moderation", "Otomatik denetim", "Automatic moderation",
       "none: kapalı. rekognition: yüklenen kareler AWS Rekognition ile denetlenir.",
       "none: off. rekognition: uploads are checked with AWS Rekognition.", kind="choice", choices=("none", "rekognition")),
    _d("moderation_min_confidence", "moderation", "En düşük güven (%)", "Minimum confidence (%)",
       "Rekognition etiketinin dikkate alınacağı en düşük güven yüzdesi.", "Lowest Rekognition label confidence that counts.",
       kind="float", min=50, max=100),
    _d("rekognition_access_key_id", "moderation", "AWS erişim anahtarı (Rekognition)", "AWS access key id (Rekognition)",
       "AWS Console → IAM → Users → Security credentials. Yalnız rekognition:DetectModerationLabels yetkisi verin. "
       "Boşsa sunucunun AWS kimliği (ortam değişkenleri / IAM rolü) kullanılır.",
       "AWS Console → IAM → Users → Security credentials. Grant only rekognition:DetectModerationLabels. "
       "When empty the server's AWS identity (env vars / IAM role) is used.",
       secret=True, max_length=128, pattern=r"^[A-Z0-9]{16,128}$"),
    _d("rekognition_secret_access_key", "moderation", "AWS gizli erişim anahtarı (Rekognition)", "AWS secret access key (Rekognition)",
       "Erişim anahtarıyla birlikte verilen gizli anahtar. Test, AWS kimliğini doğrular (ücretsiz).",
       "The secret issued with the access key. The test verifies the AWS identity (free).",
       secret=True, testable=True, max_length=128),
    _d("rekognition_region", "moderation", "AWS bölgesi", "AWS region",
       "Rekognition bölgesi, ör. eu-central-1.", "Rekognition region, e.g. eu-central-1.",
       max_length=30, pattern=r"^[a-z]{2}(-gov)?-[a-z]+-\d$"),
)
BY_KEY: dict[str, SettingDef] = {d.key: d for d in REGISTRY}

# Değişince sıfırlanacak önbellekler. GIPHY, Resend, Stripe, RevenueCat ve Turnstile her istekte
# ayarı yeniden okur; önbellekleri yoktur.
_RESET_HOOKS: dict[str, tuple[str, ...]] = {
    "anthropic_api_key": ("app.services.ai_tags:reset_client",),
    "fcm_service_account_json": ("app.services.push:reset",),
    "apns_private_key": ("app.services.apns:reset",),
    "apns_key_id": ("app.services.apns:reset",),
    "apns_team_id": ("app.services.apns:reset",),
    "apns_topic": ("app.services.apns:reset",),
    "apns_use_sandbox": ("app.services.apns:reset",),
    "moderation_provider": ("app.services.moderation:reset",),
    "rekognition_access_key_id": ("app.services.moderation:reset",),
    "rekognition_secret_access_key": ("app.services.moderation:reset",),
    "rekognition_region": ("app.services.moderation:reset",),
}


# ---------------------------------------------------------------- şifreleme
@lru_cache(maxsize=4)
def _fernet_for(material: str) -> Fernet:
    try:
        raw = base64.urlsafe_b64decode(material.encode())
        if len(raw) == 32:  # Fernet.generate_key() çıktısı doğrudan kullanılır
            return Fernet(material.encode())
    except (ValueError, TypeError):
        pass
    key = HKDF(algorithm=hashes.SHA256(), length=32, salt=None, info=_HKDF_INFO).derive(material.encode())
    return Fernet(base64.urlsafe_b64encode(key))


def _fernet() -> Fernet:
    s = get_settings()
    return _fernet_for(s.settings_encryption_key or s.jwt_secret)


def encrypt(value: str) -> str:
    return _fernet().encrypt(value.encode()).decode()


def decrypt(token: str) -> str | None:
    """Çözülemezse (anahtar değişti / bozuk) None."""
    try:
        return _fernet().decrypt(token.encode()).decode()
    except (InvalidToken, ValueError, TypeError):
        return None


# ---------------------------------------------------------------- tür dönüşümü ve doğrulama
class SettingError(ValueError):
    def __init__(self, code: str):
        super().__init__(code)
        self.code = code


def _coerce(d: SettingDef, raw: str) -> Any:
    """Saklanan metni Settings alanının türüne çevirir (doğrulanmış değer varsayılır)."""
    if d.kind == "int":
        return int(raw)
    if d.kind == "float":
        return float(raw)
    if d.kind == "bool":
        return raw == "true"
    return raw


def normalize(d: SettingDef, value: Any) -> str:
    """Panelden gelen değeri doğrular ve saklanacak metne çevirir. Hata kodları: empty, too_long, invalid_type,
    out_of_range, invalid_choice, invalid_format, invalid_json, invalid_service_account, invalid_pem."""
    if value is None:
        raise SettingError("empty")
    if d.kind == "bool":
        if isinstance(value, bool):
            return "true" if value else "false"
        v = str(value).strip().lower()
        if v in ("true", "1", "yes", "on"):
            return "true"
        if v in ("false", "0", "no", "off"):
            return "false"
        raise SettingError("invalid_type")
    if isinstance(value, bool):
        raise SettingError("invalid_type")
    text = str(value).strip()
    if not text:
        raise SettingError("empty")
    if len(text) > d.max_length:
        raise SettingError("too_long")
    if d.kind in ("int", "float"):
        try:
            num = int(text) if d.kind == "int" else float(text)
        except ValueError:
            raise SettingError("invalid_type")
        if d.kind == "float" and num != num:  # NaN
            raise SettingError("invalid_type")
        if (d.min is not None and num < d.min) or (d.max is not None and num > d.max):
            raise SettingError("out_of_range")
        return str(num)
    if d.kind == "choice":
        if text not in d.choices:
            raise SettingError("invalid_choice")
        return text
    if d.kind == "string":
        if any(c in text for c in "\r\n\t"):
            raise SettingError("invalid_format")
        if d.prefixes and not text.startswith(d.prefixes):
            raise SettingError("invalid_format")
        if d.pattern and not re.fullmatch(d.pattern, text):
            raise SettingError("invalid_format")
        return text
    # multiline
    if d.key == "fcm_service_account_json":
        try:
            sa = json.loads(text)
        except ValueError:
            raise SettingError("invalid_json")
        need = ("project_id", "client_email", "private_key", "token_uri")
        if not isinstance(sa, dict) or sa.get("type") != "service_account" or not all(isinstance(sa.get(k), str) and sa[k] for k in need):
            raise SettingError("invalid_service_account")
        return json.dumps(sa, separators=(",", ":"))
    if d.key in ("apns_private_key", "apple_signin_private_key"):
        pem = text.replace("\\n", "\n").replace("\r\n", "\n")
        if not (pem.startswith("-----BEGIN PRIVATE KEY-----") and pem.rstrip().endswith("-----END PRIVATE KEY-----")):
            raise SettingError("invalid_pem")
        from cryptography.hazmat.primitives.asymmetric import ec
        from cryptography.hazmat.primitives.serialization import load_pem_private_key

        try:
            key = load_pem_private_key(pem.encode(), password=None)
        except (ValueError, TypeError):
            raise SettingError("invalid_pem")
        if not isinstance(key, ec.EllipticCurvePrivateKey):
            raise SettingError("invalid_pem")
        return pem.rstrip() + "\n"
    if d.key == "legal_address":
        return "\n".join(line.strip() for line in text.replace("\r\n", "\n").split("\n") if line.strip())
    return text


def mask(d: SettingDef, value: Any) -> str | None:
    """Gizli değerler hiçbir zaman açık dönmez: son 4 karakter (uzunsa) ya da yalnız noktalar."""
    if value is None or value == "":
        return None
    if not d.secret:
        if d.kind == "bool":
            return "true" if value else "false"
        return str(value)
    text = str(value)
    if d.key == "fcm_service_account_json":
        try:
            project = json.loads(text).get("project_id")
        except (ValueError, AttributeError):
            project = None
        return f"{project} ••••" if isinstance(project, str) and project else "••••••••"
    if d.kind == "multiline" or len(text) < 16:
        return "••••••••"
    return "••••" + text[-4:]


# ---------------------------------------------------------------- uygulama (süreç içi)
# Süreç başında .env'den (ya da varsayılandan) gelen değerler: DB satırı silinince bunlara dönülür
_env_snapshot: dict[str, Any] = {}
_applied: dict[str, str] = {}      # şu an DB'den uygulanmış (saklanan metin) değerler
_unreadable: set[str] = set()
_fingerprint: tuple | None = None
_task: asyncio.Task | None = None


def _snapshot() -> dict[str, Any]:
    if not _env_snapshot:
        s = get_settings()
        _env_snapshot.update({d.key: getattr(s, d.key) for d in REGISTRY})
    return _env_snapshot


_snapshot()


def env_value(key: str) -> Any:
    return _snapshot()[key]


def is_unreadable(key: str) -> bool:
    return key in _unreadable


def _run_hooks(keys: set[str]) -> None:
    done: set[str] = set()
    for key in keys:
        for path in _RESET_HOOKS.get(key, ()):
            if path in done:
                continue
            done.add(path)
            mod, fn = path.split(":")
            try:
                getattr(importlib.import_module(mod), fn)()
            except Exception:
                log.exception("Önbellek sıfırlanamadı: %s", path)


def apply_rows(rows: dict[str, str]) -> set[str]:
    """rows: key → şifreli değer. Settings nesnesini günceller, değişen anahtarları döndürür.
    DB'de hiç olmamış alanlara dokunmaz (testlerin/ortamın atadığı değerler korunur)."""
    s = get_settings()
    snap = _snapshot()
    readable: dict[str, str] = {}
    unreadable: set[str] = set()
    for key, token in rows.items():
        d = BY_KEY.get(key)
        if d is None:
            continue
        plain = decrypt(token)
        if plain is None:
            unreadable.add(key)
            continue
        try:
            _coerce(d, plain)
        except ValueError:
            unreadable.add(key)
            continue
        readable[key] = plain
    for key in unreadable - _unreadable:
        log.warning("Ayar çözülemedi (şifreleme anahtarı değişmiş olabilir), .env değeri kullanılıyor: %s", key)
    changed: set[str] = set()
    for key in set(readable) | set(_applied) | unreadable:
        d = BY_KEY[key]
        desired = _coerce(d, readable[key]) if key in readable else snap[key]
        if getattr(s, key) != desired:
            setattr(s, key, desired)
            changed.add(key)
    _applied.clear()
    _applied.update(readable)
    _unreadable.clear()
    _unreadable.update(unreadable)
    if changed:
        log.info("Panel ayarları uygulandı: %s", ", ".join(sorted(changed)))
        _run_hooks(changed)
    return changed


async def load(db: AsyncSession | None = None, force: bool = False) -> set[str]:
    """Değişiklik varsa (ya da force) tüm satırları okuyup uygular. Hafif kontrol: count + max(updated_at)."""
    global _fingerprint
    from app.models import AppSetting

    async def run(session: AsyncSession) -> set[str]:
        global _fingerprint
        fp = tuple((await session.execute(select(func.count(), func.max(AppSetting.updated_at)))).one())
        if not force and fp == _fingerprint:
            return set()
        rows = dict((await session.execute(select(AppSetting.key, AppSetting.value_encrypted))).all())
        _fingerprint = fp
        return apply_rows(rows)

    if db is not None:
        return await run(db)
    from app.core import database

    async with database.SessionLocal() as session:
        return await run(session)


def reset_local_state() -> None:
    """Testler için: uygulanmış tüm DB değerlerini geri alır, .env değerlerine döner."""
    global _fingerprint
    apply_rows({})
    _fingerprint = None


async def _loop() -> None:
    while True:
        await asyncio.sleep(REFRESH_SECONDS)
        try:
            await load()
        except asyncio.CancelledError:
            raise
        except Exception:
            log.warning("Panel ayarları yenilenemedi", exc_info=True)


async def start() -> None:
    """API ve worker başlarken: ilk yükleme + 60 sn'lik yenileme döngüsü. Tablo yoksa (göç yapılmadı) .env ile devam."""
    global _task
    try:
        await load(force=True)
    except Exception:
        log.warning("Panel ayarları yüklenemedi; .env değerleri kullanılıyor", exc_info=True)
    if _task is None or _task.done():
        _task = asyncio.create_task(_loop())


async def stop() -> None:
    global _task
    if _task is not None:
        _task.cancel()
        try:
            await _task
        except (asyncio.CancelledError, Exception):
            pass
        _task = None


def item_state(d: SettingDef, row_present: bool) -> tuple[str, bool, Any]:
    """(source, is_set, etkin değer)."""
    value = getattr(get_settings(), d.key)
    if d.key in _unreadable:
        source = "unreadable"
    elif row_present and d.key in _applied:
        source = "db"
    elif d.kind in ("int", "float", "bool", "choice") or value not in ("", None):
        source = "env"
    else:
        source = "none"
    is_set = value not in ("", None) if d.kind not in ("int", "float", "bool") else True
    return source, is_set, value
