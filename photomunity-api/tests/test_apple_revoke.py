"""Sign in with Apple: girişte yetkilendirme kodu saklanır, hesap silinince Apple belirteci iptal edilir (5.1.1(v))."""
import jwt
import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

from app.api.v1 import auth as auth_api
from app.core.config import get_settings
from app.services import apple_signin
from app.services.oauth import OAuthProfile


@pytest.fixture
def apple(monkeypatch):
    key = ec.generate_private_key(ec.SECP256R1())
    pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                            serialization.NoEncryption()).decode()
    s = get_settings()
    monkeypatch.setattr(s, "apple_signin_key_id", "ABCDEFGHIJ")
    monkeypatch.setattr(s, "apple_signin_private_key", pem)
    monkeypatch.setattr(s, "apns_team_id", "TEAMID1234")
    monkeypatch.setattr(auth_api, "verify_id_token", lambda provider, token: OAuthProfile(
        sub="apple-sub-1", email="a@privaterelay.appleid.com", email_verified=True, name=None,
        audience="app.photomunity.photomunity"))
    calls = {"exchange": [], "revoke": []}

    def exchange(code, client_id):
        calls["exchange"].append((code, client_id))
        return "rt-123"

    def revoke(token, client_id):
        calls["revoke"].append((token, client_id))
        return True

    monkeypatch.setattr(apple_signin, "exchange_code", exchange)
    monkeypatch.setattr(apple_signin, "revoke", revoke)
    return calls, key


async def test_apple_token_revoked_on_account_delete(client, fake_storage, apple):
    calls, _ = apple
    r = await client.post("/auth/oauth/apple", json={"id_token": "x", "authorization_code": "code-1"})
    assert r.status_code == 200, r.text
    assert calls["exchange"] == [("code-1", "app.photomunity.photomunity")]
    access = r.json()["tokens"]["access_token"]

    r = await client.delete("/auth/account", headers={"Authorization": f"Bearer {access}"})
    assert r.status_code == 204
    assert calls["revoke"] == [("rt-123", "app.photomunity.photomunity")]


async def test_apple_login_without_code_still_works(client, fake_storage, apple):
    calls, _ = apple
    r = await client.post("/auth/oauth/apple", json={"id_token": "x"})
    assert r.status_code == 200
    assert calls["exchange"] == []
    access = r.json()["tokens"]["access_token"]
    r = await client.delete("/auth/account", headers={"Authorization": f"Bearer {access}"})
    assert r.status_code == 204
    assert calls["revoke"] == []


def test_client_secret_is_signed_es256(apple):
    _, key = apple
    secret = apple_signin.client_secret("app.photomunity.photomunity")
    claims = jwt.decode(secret, key.public_key(), algorithms=["ES256"], audience="https://appleid.apple.com")
    assert claims["iss"] == "TEAMID1234" and claims["sub"] == "app.photomunity.photomunity"
    assert jwt.get_unverified_header(secret)["kid"] == "ABCDEFGHIJ"
