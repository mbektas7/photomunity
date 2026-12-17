"""Entegrasyon ayarları (API anahtarları) — yalnız panel sahibi (ADMIN_OWNER_USERNAME).

Gizli değerler hiçbir yanıtta açık dönmez; işlem kaydına değer yazılmaz. Ayrıntı: app.services.app_settings.
"""
from typing import Any

from fastapi import APIRouter, Depends
from pydantic import BaseModel
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.api.v1.admin import log_action
from app.api.v1.moderation import require_admin
from app.core.config import get_settings
from app.core.database import get_db
from app.core.errors import AppError
from app.core.security import utcnow
from app.models import AppSetting, User
from app.services import app_settings as registry
from app.services.app_settings_check import run_check

router = APIRouter(prefix="/admin/settings", tags=["admin"])


async def require_owner(user: User = Depends(require_admin)) -> User:
    if user.username.lower() != get_settings().admin_owner_username.lower():
        raise AppError(403, "forbidden")
    return user


def _def(key: str) -> registry.SettingDef:
    d = registry.BY_KEY.get(key)
    if d is None:
        raise AppError(404, "not_found")
    return d


async def _item(db: AsyncSession, d: registry.SettingDef, row: AppSetting | None, usernames: dict | None = None) -> dict:
    source, is_set, value = registry.item_state(d, row is not None)
    updated_by = None
    if row is not None and row.updated_by:
        if usernames is not None:
            updated_by = usernames.get(row.updated_by)
        else:
            updated_by = await db.scalar(select(User.username).where(User.id == row.updated_by))
    return {
        "key": d.key, "group": d.group, "label": {"tr": d.label_tr, "en": d.label_en},
        "help": {"tr": d.help_tr, "en": d.help_en}, "secret": d.secret, "type": d.kind,
        "choices": list(d.choices), "min": d.min, "max": d.max, "max_length": d.max_length,
        "source": source, "is_set": is_set,
        "masked": registry.mask(d, value) if is_set else None,
        "updated_at": row.updated_at if row is not None else None, "updated_by": updated_by,
        "testable": d.testable,
    }


@router.get("")
async def list_settings(_: User = Depends(require_owner), db: AsyncSession = Depends(get_db)):
    await registry.load(db)  # başka süreçte yapılan değişiklik varsa hemen yansısın
    rows = {r.key: r for r in await db.scalars(select(AppSetting))}
    ids = {r.updated_by for r in rows.values() if r.updated_by}
    usernames = dict((await db.execute(select(User.id, User.username).where(User.id.in_(ids)))).all()) if ids else {}
    groups = []
    for g in registry.GROUPS:
        items = [await _item(db, d, rows.get(d.key), usernames) for d in registry.REGISTRY if d.group == g]
        groups.append({"key": g, "items": items})
    return {"groups": groups, "encryption_key_configured": bool(get_settings().settings_encryption_key)}


class SettingIn(BaseModel):
    value: Any


@router.put("/{key}")
async def update_setting(key: str, body: SettingIn, owner: User = Depends(require_owner), db: AsyncSession = Depends(get_db)):
    d = _def(key)
    try:
        text = registry.normalize(d, body.value)
    except registry.SettingError as e:
        raise AppError(422, f"setting_{e.code}")
    row = await db.get(AppSetting, key)
    if row is None:
        row = AppSetting(key=key, value_encrypted="")
        db.add(row)
    row.value_encrypted = registry.encrypt(text)
    row.updated_by = owner.id
    row.updated_at = utcnow()
    await log_action(db, owner, "setting_update", "settings", "setting", key, d.label_en)  # değer kayda yazılmaz
    await db.commit()
    await registry.load(db, force=True)
    return await _item(db, d, row)


@router.delete("/{key}")
async def revert_setting(key: str, owner: User = Depends(require_owner), db: AsyncSession = Depends(get_db)):
    d = _def(key)
    row = await db.get(AppSetting, key)
    if row is not None:
        await db.delete(row)
        await log_action(db, owner, "setting_revert", "settings", "setting", key, d.label_en)
        await db.commit()
        await registry.load(db, force=True)
    return await _item(db, d, None)


@router.post("/{key}/test")
async def test_setting(key: str, owner: User = Depends(require_owner), db: AsyncSession = Depends(get_db)):
    d = _def(key)
    if not d.testable:
        raise AppError(404, "not_found")
    await registry.load(db)
    return await run_check(key, owner.email)

