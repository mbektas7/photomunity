from collections.abc import AsyncIterator

from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker, create_async_engine
from sqlalchemy.orm import DeclarativeBase

from app.core.config import get_settings


class Base(DeclarativeBase):
    pass


engine = create_async_engine(get_settings().database_url, pool_pre_ping=True)
SessionLocal = async_sessionmaker(engine, expire_on_commit=False)


async def get_db() -> AsyncIterator[AsyncSession]:
    async with SessionLocal() as session:
        yield session


def dialect_insert(model):
    """ON CONFLICT destekli INSERT: üretimde PostgreSQL, testlerde SQLite. İkisinde de
    on_conflict_do_nothing / on_conflict_do_update aynı şekilde çalışır."""
    if engine.dialect.name == "postgresql":
        from sqlalchemy.dialects.postgresql import insert
    else:
        from sqlalchemy.dialects.sqlite import insert
    return insert(model)


async def insert_ignore(db: AsyncSession, model, **values) -> bool:
    """Eşzamanlı çift isteklerde benzersizlik hatası (500) yerine sessizce atlar. Yeni satır eklendiyse True."""
    result = await db.execute(dialect_insert(model).values(**values).on_conflict_do_nothing())
    return bool(result.rowcount)


async def upsert(db: AsyncSession, model, keys: list[str], update: list[str] | None = None, **values) -> None:
    """Varsa günceller, yoksa ekler (tek ifadede; yarış durumuna dayanıklı). `update` verilmezse anahtar
    dışındaki tüm alanlar güncellenir."""
    stmt = dialect_insert(model).values(**values)
    cols = update if update is not None else [k for k in values if k not in keys]
    await db.execute(stmt.on_conflict_do_update(index_elements=keys, set_={k: getattr(stmt.excluded, k) for k in cols}))


async def lock_row(db: AsyncSession, model, pk):
    """PostgreSQL'de satırı SELECT ... FOR UPDATE ile kilitler (SQLite'ta etkisiz, normal okuma)."""
    from sqlalchemy import select

    pk_col = model.__mapper__.primary_key[0]
    return await db.scalar(select(model).where(pk_col == pk).with_for_update().execution_options(populate_existing=True))
