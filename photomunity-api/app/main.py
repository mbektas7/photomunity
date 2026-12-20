import logging
from contextlib import asynccontextmanager

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.api.v1 import (
    admin, admin_settings, auth, billing, calls, collections, comments, communities, contests, critiques, events, gear, groups, guides, map, messaging, moderation,
    notifications, photos, plans, search, site, stats, themes, unsubscribe, users,
)
from app.core.config import get_settings
from app.core.errors import register_error_handlers
from app.services import app_settings
from app.services.ratelimit import limiter
from app.services.realtime import hub

log = logging.getLogger("photomunity")
settings = get_settings()


@asynccontextmanager
async def lifespan(app: FastAPI):
    app.state.arq = None
    if settings.environment != "test":
        await limiter.connect(settings.redis_url)
        await hub.start(settings.redis_url)
        await app_settings.start()  # panelden girilen anahtarlar (.env'in önüne geçer), 60 sn'de bir yenilenir
        try:
            from arq import create_pool
            from arq.connections import RedisSettings

            app.state.arq = await create_pool(RedisSettings.from_dsn(settings.redis_url))
        except Exception:
            log.warning("Redis'e bağlanılamadı; fotoğraflar API sürecinde işlenecek (yalnızca geliştirme için).")
    yield
    await app_settings.stop()
    if app.state.arq:
        await app.state.arq.aclose()
    await hub.stop()


app = FastAPI(title=settings.app_name, version="0.1.0", lifespan=lifespan)
app.add_middleware(CORSMiddleware, allow_origins=settings.cors_origins, allow_credentials=True,
                   allow_methods=["*"], allow_headers=["*"])
register_error_handlers(app)

for router in (auth.router, users.router, photos.router, notifications.router, moderation.router,
               communities.router, contests.router, messaging.router, groups.router, calls.router, map.router, guides.router, billing.router, stats.router,
               admin.router, admin.public, admin_settings.router, comments.router,
               themes.router, themes.admin_router, critiques.router, collections.router, events.router, plans.router, plans.shared_router, gear.router,
               search.router, unsubscribe.router, site.router):
    app.include_router(router, prefix=settings.api_prefix)


@app.get("/health", tags=["system"])
async def health():
    return {"status": "ok"}
