"""Yönetim panelindeki "Test et" düğmesi: etkin (panel ya da .env) değerle ucuz bir canlı kontrol.

Yanıt {ok, code, message}. code panelde çevrilir (ok, not_configured, missing_related, auth_failed,
model_not_found, network_error, failed); message kısa, gizli değer içermeyen bir ayrıntıdır.
Hiçbir yanıt ya da log satırı anahtarın kendisini veya ham istisna metnini içermez.
"""
import json
import logging

import httpx
from starlette.concurrency import run_in_threadpool

from app.core.config import get_settings

log = logging.getLogger("photomunity.app_settings")
TIMEOUT = 15


def _res(ok: bool, code: str, message: str = "") -> dict:
    return {"ok": ok, "code": code, "message": message}


def _scrub(text: str, *secrets: str) -> str:
    text = (text or "")[:200]
    for s in secrets:
        if s and len(s) >= 4:
            text = text.replace(s, "••••")
    return text


def _http_fail(status: int) -> dict:
    if status in (401, 403):
        return _res(False, "auth_failed", f"HTTP {status}")
    return _res(False, "failed", f"HTTP {status}")


async def check_anthropic() -> dict:
    import anthropic

    s = get_settings()
    if not s.anthropic_api_key:
        return _res(False, "not_configured")
    client = anthropic.AsyncAnthropic(api_key=s.anthropic_api_key, timeout=TIMEOUT, max_retries=0)
    try:
        model = await client.models.retrieve(s.ai_tag_model)  # jeton harcamaz
        return _res(True, "ok", getattr(model, "display_name", None) or model.id)
    except (anthropic.AuthenticationError, anthropic.PermissionDeniedError) as e:
        return _res(False, "auth_failed", f"HTTP {e.status_code}")
    except anthropic.NotFoundError:
        return _res(False, "model_not_found", s.ai_tag_model)
    except anthropic.APIConnectionError:
        return _res(False, "network_error")
    except anthropic.APIStatusError as e:
        return _res(False, "failed", f"HTTP {e.status_code}")
    finally:
        await client.close()


async def check_giphy() -> dict:
    key = get_settings().giphy_api_key
    if not key:
        return _res(False, "not_configured")
    async with httpx.AsyncClient(timeout=TIMEOUT) as client:
        r = await client.get("https://api.giphy.com/v1/gifs/search", params={"api_key": key, "q": "camera", "limit": 1})
    return _res(True, "ok") if r.status_code == 200 else _http_fail(r.status_code)


async def check_resend(owner_email: str) -> dict:
    s = get_settings()
    if not s.resend_api_key:
        return _res(False, "not_configured")
    payload = {"from": s.email_from, "to": [owner_email], "subject": "Photomunity: e-posta testi / email test",
               "html": "<p>Resend bağlantısı çalışıyor. / The Resend connection works.</p>"}
    async with httpx.AsyncClient(timeout=TIMEOUT) as client:
        r = await client.post("https://api.resend.com/emails", json=payload,
                              headers={"Authorization": f"Bearer {s.resend_api_key}"})
    if r.status_code in (200, 201):
        return _res(True, "ok", owner_email)
    if r.status_code in (401, 403):
        return _http_fail(r.status_code)
    try:
        detail = str(r.json().get("message", ""))
    except ValueError:
        detail = ""
    return _res(False, "failed", _scrub(f"HTTP {r.status_code} {detail}".strip(), s.resend_api_key))


async def check_stripe() -> dict:
    key = get_settings().stripe_secret_key
    if not key:
        return _res(False, "not_configured")
    async with httpx.AsyncClient(timeout=TIMEOUT) as client:
        r = await client.get("https://api.stripe.com/v1/balance", auth=(key, ""))
    if r.status_code != 200:
        return _http_fail(r.status_code)
    return _res(True, "ok", "live" if r.json().get("livemode") else "test")


async def check_fcm() -> dict:
    from app.services.push import FcmClient

    s = get_settings()
    raw = s.fcm_service_account_json
    if not raw and s.fcm_service_account_file:
        try:
            from pathlib import Path

            raw = Path(s.fcm_service_account_file).read_text()
        except OSError:
            return _res(False, "failed", "FCM_SERVICE_ACCOUNT_FILE")
    if not raw:
        return _res(False, "not_configured")
    try:
        sa = json.loads(raw)
        fcm = FcmClient(sa)
        async with httpx.AsyncClient(timeout=TIMEOUT) as client:
            await fcm._access_token(client)  # OAuth erişim token'ı alınabiliyorsa anahtar geçerli
    except httpx.HTTPStatusError as e:
        return _res(False, "auth_failed", f"HTTP {e.response.status_code}")  # Google: invalid_grant vb.
    except httpx.HTTPError:
        return _res(False, "network_error")
    except Exception as e:  # bozuk JSON / anahtar: metni değil yalnız türünü bildir
        return _res(False, "failed", type(e).__name__)
    return _res(True, "ok", str(sa.get("project_id", "")))


async def check_apns() -> dict:
    from app.services.apns import ApnsClient

    s = get_settings()
    if not s.apns_private_key:
        return _res(False, "not_configured")
    if not (s.apns_key_id and s.apns_team_id and s.apns_topic):
        return _res(False, "missing_related", "APNs Key ID / Team ID / bundle id")
    try:
        apns = ApnsClient(s.apns_key_id, s.apns_team_id, s.apns_topic, s.apns_private_key, s.apns_use_sandbox)
        token = apns.provider_token()
    except Exception as e:
        return _res(False, "failed", type(e).__name__)
    # Geçersiz bir cihaz token'ına deneme isteği: anahtar doğruysa Apple BadDeviceToken (400) döner, push gitmez.
    headers = {"authorization": f"bearer {token}", "apns-topic": f"{s.apns_topic}.voip", "apns-push-type": "voip",
               "apns-priority": "10", "apns-expiration": "0"}
    try:
        async with httpx.AsyncClient(http2=True, timeout=TIMEOUT) as client:
            r = await client.post(f"{apns.host}/3/device/{'0' * 64}", json={"aps": {}}, headers=headers)
    except httpx.HTTPError:
        return _res(False, "network_error")
    try:
        reason = r.json().get("reason", "")
    except ValueError:
        reason = ""
    if r.status_code == 400 and reason == "BadDeviceToken":
        return _res(True, "ok", "sandbox" if s.apns_use_sandbox else "production")
    if r.status_code == 403:
        return _res(False, "auth_failed", reason or "HTTP 403")
    return _res(False, "failed", f"HTTP {r.status_code} {reason}".strip())


async def check_turnstile() -> dict:
    secret = get_settings().turnstile_secret
    if not secret:
        return _res(False, "not_configured")
    async with httpx.AsyncClient(timeout=TIMEOUT) as client:
        r = await client.post("https://challenges.cloudflare.com/turnstile/v0/siteverify",
                              data={"secret": secret, "response": "photomunity-settings-check"})
    try:
        body = r.json()
    except ValueError:
        return _http_fail(r.status_code)
    codes = body.get("error-codes") or []
    if "invalid-input-secret" in codes or "missing-input-secret" in codes:
        return _res(False, "auth_failed", "invalid-input-secret")
    if body.get("success") or "invalid-input-response" in codes:
        return _res(True, "ok")  # anahtar kabul edildi; yalnız deneme yanıtı geçersiz
    return _res(False, "failed", _scrub(",".join(map(str, codes)), secret))


def _sts_identity() -> dict:
    import boto3
    from botocore.exceptions import BotoCoreError, ClientError, NoCredentialsError

    s = get_settings()
    kwargs = {}
    if s.rekognition_access_key_id and s.rekognition_secret_access_key:
        kwargs.update(aws_access_key_id=s.rekognition_access_key_id, aws_secret_access_key=s.rekognition_secret_access_key)
    if s.rekognition_region:
        kwargs["region_name"] = s.rekognition_region
    try:
        ident = boto3.client("sts", **kwargs).get_caller_identity()  # ücretsiz; yalnız kimliği doğrular
    except NoCredentialsError:
        return _res(False, "not_configured")
    except ClientError as e:
        return _res(False, "auth_failed", str(e.response.get("Error", {}).get("Code", "ClientError"))[:60])
    except BotoCoreError as e:
        return _res(False, "network_error", type(e).__name__)
    account = str(ident.get("Account", ""))
    return _res(True, "ok", f"AWS …{account[-4:]}" if account else "")


async def check_rekognition() -> dict:
    s = get_settings()
    if bool(s.rekognition_access_key_id) != bool(s.rekognition_secret_access_key):
        return _res(False, "missing_related", "AWS access key id / secret")
    return await run_in_threadpool(_sts_identity)


CHECKS = {
    "anthropic_api_key": check_anthropic,
    "giphy_api_key": check_giphy,
    "resend_api_key": check_resend,
    "stripe_secret_key": check_stripe,
    "fcm_service_account_json": check_fcm,
    "apns_private_key": check_apns,
    "turnstile_secret": check_turnstile,
    "rekognition_secret_access_key": check_rekognition,
}


async def run_check(key: str, owner_email: str) -> dict:
    fn = CHECKS.get(key)
    if fn is None:
        return _res(False, "not_testable")
    try:
        return await (fn(owner_email) if key == "resend_api_key" else fn())
    except httpx.HTTPError:
        return _res(False, "network_error")
    except Exception as e:
        log.warning("Ayar testi başarısız: %s (%s)", key, type(e).__name__)
        return _res(False, "failed", type(e).__name__)
