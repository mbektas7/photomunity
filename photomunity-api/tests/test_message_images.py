"""Sohbet görselleri: telefon fotoğrafı boyut sınırı, EXIF yönü, saydam PNG, küçük görsel, HEIC, ayrı hız sınırı."""
import io
import subprocess
import sys

import numpy as np
import pytest
from PIL import Image

from app.core.config import get_settings
from app.services.ratelimit import limiter
from tests.conftest import make_jpeg
from tests.test_api import register

pytestmark = pytest.mark.asyncio


def _heic(w: int, h: int) -> bytes:
    """iPhone benzeri HEIC örneği. libheif kodlayıcısı cv2 ile aynı süreçte çöküyor (yalnız kodlama; sunucu yalnız
    çözer), bu yüzden örnek cv2'siz ayrı bir süreçte üretilir."""
    code = ("import io,sys,pillow_heif;from PIL import Image;pillow_heif.register_heif_opener();b=io.BytesIO();"
            f"Image.new('RGB',({w},{h}),(120,130,140)).save(b,'HEIF',quality=70);sys.stdout.buffer.write(b.getvalue())")
    return subprocess.run([sys.executable, "-c", code], capture_output=True, check=True).stdout


HEIC_SAMPLE = _heic(2000, 1500)


def _png(arr: np.ndarray, mode: str) -> bytes:
    buf = io.BytesIO()
    Image.fromarray(arr, mode).save(buf, "PNG")
    return buf.getvalue()


async def _setup(client):
    a, ra = await register(client, "fotocu")
    b, _ = await register(client, "alici")
    cid = (await client.post("/conversations", headers=a, json={"username": "alici", "body": "selam"})).json()["id"]
    await client.post(f"/conversations/{cid}/accept", headers=b)
    gid = (await client.post("/groups", headers=a, json={"name": "Foto", "member_usernames": ["alici"]})).json()["id"]
    await client.post(f"/groups/{gid}/accept", headers=b)
    return a, ra["user"]["id"], cid, gid


async def _send(client, headers, url, fake_storage, uid, name, data):
    key = f"uploads/{uid}/{name}"
    fake_storage[key] = data
    return await client.post(url, headers=headers, json={"image_key": key})


async def test_message_image_variants(client, fake_storage):
    a, uid, cid, gid = await _setup(client)
    for url in (f"/conversations/{cid}/messages", f"/groups/{gid}/messages"):
        # EXIF yönü 6 (telefon dikey çekim): genişlik/yükseklik döndürülmüş hâliyle döner
        exif = Image.Exif()
        exif[0x0112] = 6
        r = await _send(client, a, url, fake_storage, uid, "o6.jpg", make_jpeg(4032, 3024, exif=exif))
        assert r.status_code == 201, r.text
        img = r.json()["image"]
        assert (img["width"], img["height"]) == (1536, 2048)

        # Saydam PNG (çıkartma/logo): saydam alan siyah değil beyaz olur
        arr = np.zeros((512, 512, 4), dtype=np.uint8)
        arr[200:300, 200:300] = [20, 20, 20, 255]
        r = await _send(client, a, url, fake_storage, uid, "alpha.png", _png(arr, "RGBA"))
        assert r.status_code == 201, r.text
        key = next(k for k in fake_storage if k.endswith(".webp") and r.json()["image"]["url"].endswith(k))
        out = Image.open(io.BytesIO(fake_storage[key])).convert("RGB")
        assert min(out.getpixel((5, 5))) > 240 and max(out.getpixel((250, 250))) < 60

        # Küçük görsel (ekran görüntüsü parçası, çıkartma) reddedilmez
        r = await _send(client, a, url, fake_storage, uid, "small.png", _png(np.full((120, 160, 3), 90, np.uint8), "RGB"))
        assert r.status_code == 201, r.text
        assert (r.json()["image"]["width"], r.json()["image"]["height"]) == (160, 120)

        # HEIC (iPhone)
        r = await _send(client, a, url, fake_storage, uid, "photo.heic", HEIC_SAMPLE)
        assert r.status_code == 201, r.text
        assert (r.json()["image"]["width"], r.json()["image"]["height"]) == (2000, 1500)


async def test_message_upload_url_limits(client, monkeypatch):
    a, _ = await register(client, "yukleyen")
    s = get_settings()

    def slot(kind, size, ct="image/jpeg"):
        return client.post("/me/images/upload-url", headers=a, json={"kind": kind, "content_type": ct, "size_bytes": size})

    # Telefon fotoğrafı (ör. 48 MP JPEG ~20–25 MB) sohbet görseli olarak kabul edilir; profil görselinde sınır aynı kalır
    assert (await slot("message", 25_000_000)).status_code == 201
    assert (await slot("message", 25_000_000, "image/heic")).status_code == 201
    assert (await slot("message", s.max_file_bytes + 1)).json()["error"]["code"] == "file_too_large"
    assert (await slot("avatar", s.max_profile_image_bytes + 1)).json()["error"]["code"] == "file_too_large"

    # Sohbet görselleri profil görsellerinin saatte 30 sınırına takılmaz
    monkeypatch.setattr(s, "rate_limit_enabled", True)
    limiter.reset()
    try:
        for _ in range(40):
            assert (await slot("message", 2_000_000)).status_code == 201
        for _ in range(30):
            assert (await slot("avatar", 2_000_000)).status_code == 201
        r = await slot("avatar", 2_000_000)
        assert r.status_code == 429 and r.json()["error"]["code"] == "too_many_requests"
        assert (await slot("message", 2_000_000)).status_code == 201
    finally:
        limiter.reset()
