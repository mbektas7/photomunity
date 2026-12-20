"""Herkese açık site bilgileri (yasal unvan, adres, iletişim/destek e-postası).

Değerler yönetim panelindeki "Yasal ve iletişim" grubundan gelir (app.services.app_settings); gizli değildir.
Web'in gizlilik / koşullar / destek sayfaları ve mobil uygulama bunları okur. Yalnız bu dört alan döner.
"""
from fastapi import APIRouter, Response

from app.core.config import get_settings

router = APIRouter(tags=["site"])


def site_info() -> dict:
    s = get_settings()
    return {
        "legal_entity": s.legal_entity_name or None,
        "legal_address": s.legal_address or None,
        "contact_email": s.contact_email or None,
        "support_email": s.effective_support_email or None,
    }


@router.get("/site-info")
async def get_site_info(response: Response):
    # Panelden yapılan değişiklik ~1 dk'da sürece, en geç 5 dk'da önbelleklere yansır
    response.headers["Cache-Control"] = "public, max-age=300, stale-while-revalidate=60"
    return site_info()
