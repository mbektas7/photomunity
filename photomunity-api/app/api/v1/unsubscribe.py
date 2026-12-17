"""E-posta aboneliğinden çıkma (haftalık özet). Giriş gerektirmez; imzalı belirteç yeterlidir."""
from fastapi import APIRouter, Depends, Query, Response
from pydantic import BaseModel, Field
from sqlalchemy.ext.asyncio import AsyncSession

from app.core.database import get_db
from app.core.errors import AppError
from app.models import User
from app.services.digest import set_digest_pref, user_id_from_token

router = APIRouter(tags=["email"])


class UnsubscribeIn(BaseModel):
    token: str = Field(min_length=1, max_length=2000)


async def _unsubscribe(db: AsyncSession, token: str) -> None:
    uid = user_id_from_token(token)
    user = await db.get(User, uid) if uid else None
    if not user:
        raise AppError(400, "invalid_link")
    set_digest_pref(user, False)
    await db.commit()


@router.post("/email/unsubscribe", status_code=204)
async def unsubscribe(body: UnsubscribeIn, db: AsyncSession = Depends(get_db)):
    await _unsubscribe(db, body.token)
    return Response(status_code=204)


@router.post("/email/unsubscribe/one-click", status_code=204, include_in_schema=False)
async def unsubscribe_one_click(token: str = Query(..., max_length=2000), db: AsyncSession = Depends(get_db)):
    """RFC 8058 List-Unsubscribe-Post: posta istemcisi gövdede List-Unsubscribe=One-Click ile POST eder."""
    await _unsubscribe(db, token)
    return Response(status_code=204)
