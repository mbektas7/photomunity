"""Sign in with Apple: yetkilendirme kodu → yenileme belirteci, hesap silinince belirteci iptal (App Store 5.1.1(v)).

Apple, Apple ile giriş yapılmış hesap silindiğinde uygulamanın https://appleid.apple.com/auth/revoke ile
kullanıcının belirtecini iptal etmesini ister. Bunun için girişte istemcinin gönderdiği `authorization_code`
/auth/token ile yenileme belirtecine çevrilir ve AuthIdentity.provider_token'da şifreli saklanır.

client_secret: "Sign in with Apple" yetkisi olan bir .p8 anahtarıyla imzalı ES256 JWT (en çok 6 ay geçerli).
Anahtar yönetim panelinden girilir (apple_signin_key_id + apple_signin_private_key). Ayrı anahtar yoksa APNs
anahtarı denenir (Apple'da aynı anahtara hem APNs hem Sign in with Apple yetkisi verilebilir). Team ID: apns_team_id.
Yapılandırma yoksa ya da Apple hata dönerse giriş/silme engellenmez; yalnızca log'a yazılır.
"""
import json
import logging
import time

import httpx
import jwt

from app.core.config import get_settings

log = logging.getLogger("photomunity.apple_signin")

TOKEN_URL = "https://appleid.apple.com/auth/token"
REVOKE_URL = "https://appleid.apple.com/auth/revoke"


def _credentials() -> tuple[str, str, str] | None:
    """(key_id, team_id, private_key) ya da yapılandırılmamışsa None."""
    s = get_settings()
    key_id = s.apple_signin_key_id or s.apns_key_id
    private_key = s.apple_signin_private_key or s.apns_private_key
    team_id = s.apns_team_id
    if not (key_id and private_key and team_id):
        return None
    return key_id, team_id, private_key.replace("\\n", "\n")


def configured() -> bool:
    return _credentials() is not None


def client_secret(client_id: str) -> str | None:
    creds = _credentials()
    if not creds:
        return None
    key_id, team_id, private_key = creds
    now = int(time.time())
    return jwt.encode(
        {"iss": team_id, "iat": now, "exp": now + 300, "aud": "https://appleid.apple.com", "sub": client_id},
        private_key, algorithm="ES256", headers={"kid": key_id},
    )


def exchange_code(code: str, client_id: str) -> str | None:
    """Senkron (ağ çağrısı). Yetkilendirme kodunu yenileme belirtecine çevirir; olmazsa None."""
    secret = client_secret(client_id)
    if not secret:
        return None
    try:
        r = httpx.post(TOKEN_URL, timeout=10, data={
            "client_id": client_id, "client_secret": secret, "code": code, "grant_type": "authorization_code",
        })
    except httpx.HTTPError:
        log.exception("Apple token isteği başarısız")
        return None
    if r.status_code != 200:
        log.warning("Apple token isteği reddedildi: %s %s", r.status_code, r.text[:200])
        return None
    try:
        return r.json().get("refresh_token") or None
    except ValueError:
        return None


def revoke(refresh_token: str, client_id: str) -> bool:
    """Senkron (ağ çağrısı). Apple'daki yetkiyi iptal eder; başarılıysa True."""
    secret = client_secret(client_id)
    if not secret:
        log.warning("Apple belirteci iptal edilemedi: Sign in with Apple anahtarı yapılandırılmamış")
        return False
    try:
        r = httpx.post(REVOKE_URL, timeout=10, data={
            "client_id": client_id, "client_secret": secret, "token": refresh_token,
            "token_type_hint": "refresh_token",
        })
    except httpx.HTTPError:
        log.exception("Apple revoke isteği başarısız")
        return False
    if r.status_code != 200:
        log.warning("Apple revoke reddedildi: %s %s", r.status_code, r.text[:200])
        return False
    return True


# AuthIdentity.provider_token içinde şifreli saklanan biçim
def pack(refresh_token: str, client_id: str) -> str:
    return json.dumps({"c": client_id, "t": refresh_token}, separators=(",", ":"))


def unpack(plain: str) -> tuple[str, str] | None:
    try:
        d = json.loads(plain)
        return d["t"], d["c"]
    except (ValueError, KeyError, TypeError):
        return None


def revoke_all(packed: list[str]) -> None:
    """Hesap silme arka plan görevi: çözülmüş (pack biçiminde) belirteçleri iptal eder."""
    for item in packed:
        parsed = unpack(item)
        if parsed:
            revoke(*parsed)
