import logging

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse
from sqlalchemy.exc import IntegrityError

from app.core.messages import translate

log = logging.getLogger("photomunity.errors")


class AppError(Exception):
    def __init__(self, status_code: int, code: str, details: list[str] | None = None):
        self.status_code = status_code
        self.code = code
        self.details = details or []


def request_locale(request: Request) -> str:
    lang = request.headers.get("accept-language", "tr").lower()
    return "en" if lang.startswith("en") else "tr"


def _error(request: Request, status_code: int, code: str) -> JSONResponse:
    return JSONResponse(status_code=status_code,
                        content={"error": {"code": code, "message": translate(code, request_locale(request))}})


def register_error_handlers(app: FastAPI) -> None:
    @app.exception_handler(AppError)
    async def _handle(request: Request, exc: AppError):
        locale = request_locale(request)
        body = {"error": {"code": exc.code, "message": translate(exc.code, locale)}}
        if exc.details:
            body["error"]["details"] = [{"code": c, "message": translate(c, locale)} for c in exc.details]
        return JSONResponse(status_code=exc.status_code, content=body)

    @app.exception_handler(IntegrityError)
    async def _integrity(request: Request, exc: IntegrityError):
        # Eşzamanlı çift istek vb. benzersizlik çakışması. Oturum get_db kapanırken geri alınır (rollback).
        log.warning("Bütünlük çakışması %s %s: %s", request.method, request.url.path, exc.orig)
        return _error(request, 409, "conflict")

    @app.exception_handler(Exception)
    async def _internal(request: Request, exc: Exception):
        # İstemci hiçbir zaman düz metin 500 almaz; ayrıntı yalnız log'a düşer
        log.exception("Beklenmeyen hata %s %s", request.method, request.url.path, exc_info=exc)
        return _error(request, 500, "internal")
