"""Avatar ve kapak işleme: kare/3:1 kırpma, WebP, EXIF'siz."""
import io

from PIL import Image, ImageOps

from app.core.config import Settings
from app.services.quality import ALLOWED_FORMATS  # noqa: F401  (HEIF açıcısını da kaydeder)

AVATAR_PX = 400
COVER_SIZE = (1800, 600)


def to_rgb(img: Image.Image) -> Image.Image:
    """Saydam (RGBA/LA/saydam paletli) görseli beyaz zemine oturtur; düz convert("RGB") saydam alanları siyaha boyar."""
    if img.mode in ("RGBA", "LA", "PA") or (img.mode == "P" and "transparency" in img.info):
        rgba = img.convert("RGBA")
        bg = Image.new("RGB", rgba.size, (255, 255, 255))
        bg.paste(rgba, mask=rgba.getchannel("A"))
        return bg
    return img.convert("RGB")


class ProfileImageError(Exception):
    def __init__(self, code: str):
        self.code = code


def process_profile_image(data: bytes, kind: str, s: Settings) -> bytes:
    try:
        img = Image.open(io.BytesIO(data))
        img.load()
    except Exception:
        raise ProfileImageError("corrupt_image")
    if (img.format or "").upper() not in ALLOWED_FORMATS:
        raise ProfileImageError("unsupported_format")
    img = to_rgb(ImageOps.exif_transpose(img))
    w, h = img.size
    if kind in ("avatar", "logo"):
        if min(w, h) < s.min_avatar_px:
            raise ProfileImageError("image_too_small")
        out = ImageOps.fit(img, (AVATAR_PX, AVATAR_PX), Image.Resampling.LANCZOS)
    else:
        if w < s.min_cover_width_px:
            raise ProfileImageError("image_too_small")
        out = ImageOps.fit(img, COVER_SIZE, Image.Resampling.LANCZOS)
    buf = io.BytesIO()
    out.save(buf, "WEBP", quality=86, method=4)
    return buf.getvalue()


NEWS_LONG_EDGE = 2048


def process_news_image(data: bytes, long_edge: int = NEWS_LONG_EDGE, min_edge: int = 400) -> tuple[bytes, int, int]:
    """Haber fotoğrafı: kırpılmaz, uzun kenar en fazla 2048 px, WebP, EXIF'siz. (webp, genişlik, yükseklik) döner.
    Grup fotoğrafı da aynı yoldan (daha küçük uzun kenarla) geçer."""
    try:
        img = Image.open(io.BytesIO(data))
        img.load()
    except Exception:
        raise ProfileImageError("corrupt_image")
    if (img.format or "").upper() not in ALLOWED_FORMATS:
        raise ProfileImageError("unsupported_format")
    img = to_rgb(ImageOps.exif_transpose(img))
    if max(img.size) < min_edge:
        raise ProfileImageError("image_too_small")
    img.thumbnail((long_edge, long_edge), Image.Resampling.LANCZOS)
    buf = io.BytesIO()
    img.save(buf, "WEBP", quality=85, method=4)
    return buf.getvalue(), img.width, img.height
