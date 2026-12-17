"""APNs istemcisi (yalnız iOS VoIP / PushKit push'ları; normal bildirimler FCM üzerinden gider).

Sağlayıcı token'ı (ES256, .p8 anahtarı) ~50 dakika önbellekte tutulur. HTTP/2 gerekir (h2 paketi).
"""
import logging
import time

import httpx
import jwt

from app.core.config import get_settings

log = logging.getLogger("photomunity.apns")

PRODUCTION_HOST = "https://api.push.apple.com"
SANDBOX_HOST = "https://api.sandbox.push.apple.com"
TOKEN_TTL = 50 * 60  # Apple: en az 20 dk, en çok 60 dk'da bir yenilenmeli


class ApnsClient:
    def __init__(self, key_id: str, team_id: str, topic: str, private_key: str, sandbox: bool = False):
        self.key_id = key_id
        self.team_id = team_id
        self.topic = topic
        self.private_key = private_key.replace("\\n", "\n")
        self.host = SANDBOX_HOST if sandbox else PRODUCTION_HOST
        self._token: str | None = None
        self._issued = 0.0

    def provider_token(self) -> str:
        if self._token and time.time() - self._issued < TOKEN_TTL:
            return self._token
        now = int(time.time())
        self._token = jwt.encode({"iss": self.team_id, "iat": now}, self.private_key, algorithm="ES256",
                                 headers={"kid": self.key_id})
        self._issued = now
        return self._token

    async def send_voip(self, device_token: str, payload: dict, expires_in: int = 30) -> bool:
        """Gönderildiyse (ya da geçici bir hata olduysa) True; token artık geçersizse False döner (çağıran siler)."""
        headers = {
            "authorization": f"bearer {self.provider_token()}",
            "apns-topic": f"{self.topic}.voip",
            "apns-push-type": "voip",
            "apns-priority": "10",
            "apns-expiration": str(int(time.time()) + expires_in),
        }
        try:
            async with httpx.AsyncClient(http2=True, timeout=10) as client:
                r = await client.post(f"{self.host}/3/device/{device_token}", json=payload, headers=headers)
        except httpx.HTTPError:
            log.exception("APNs isteği başarısız")
            return True
        if r.status_code == 200:
            return True
        reason = ""
        try:
            reason = r.json().get("reason", "")
        except ValueError:
            pass
        if r.status_code == 410 or reason in ("BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"):
            return False
        if reason in ("ExpiredProviderToken", "InvalidProviderToken"):
            self._token = None
        log.warning("APNs %s: %s", r.status_code, reason or r.text[:300])
        return True


_client: ApnsClient | None = None
_client_key: tuple | None = None


def reset() -> None:
    """APNs ayarları panelden değişince: istemci ve sağlayıcı token'ı önbelleği temizlenir."""
    global _client, _client_key
    _client, _client_key = None, None


def get_apns() -> ApnsClient | None:
    """APNs yapılandırılmamışsa None (gelen arama push'u log'a yazılır)."""
    global _client, _client_key
    s = get_settings()
    key = (s.apns_key_id, s.apns_team_id, s.apns_topic, s.apns_private_key, s.apns_use_sandbox)
    if not all(key[:4]):
        return None
    if key != _client_key:
        _client, _client_key = ApnsClient(*key), key
    return _client
