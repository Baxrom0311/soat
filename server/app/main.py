import logging
import os
from contextlib import asynccontextmanager

from fastapi import FastAPI, Request
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from sqlalchemy import text

from app.core import latency, log_redaction
from app.core.config import ENVIRONMENT
from app.core.errors import DomainError
from app.database import SessionLocal
from app.realtime.dispatcher import dispatcher
from app.routers import (
    admin,
    auth,
    buttons,
    calls,
    clinic,
    contact,
    devices,
    meta,
    push_tokens,
    rooms,
    staff,
    unassigned,
    web,
    ws,
)

# Re-exported: tests and deploy tooling locate the served directories through here.
from app.routers.web import DASHBOARD_DIR, STATIC_DIR  # noqa: F401

# Uvicorn only configures its own "uvicorn.*" loggers by default; without this, the
# app-level logging (e.g. app.services.push_service's Expo push delivery logs) never
# reaches the console/server.log because the root logger has no handler attached.
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")

# Must run AFTER basicConfig so the filter lands on configured loggers. Strips
# `token=`/`password=`-style values out of every log line -- see log_redaction for why
# this is enforced centrally instead of per call site.
log_redaction.install()

# Schema changes are applied by Alembic before starting the service.

API_ROUTERS = (
    auth,
    meta,
    admin,
    clinic,
    staff,
    rooms,
    devices,
    buttons,
    unassigned,
    calls,
    push_tokens,
    contact,
    ws,
)


def health():
    # Cheap enough to hit every few seconds from an uptime monitor, but still proves
    # the one dependency that actually matters (DB reachability) rather than just
    # "the process is alive", which a process supervisor already tells you for free.
    try:
        db = SessionLocal()
        try:
            db.execute(text("SELECT 1"))
        finally:
            db.close()
    except Exception:
        return JSONResponse(status_code=503, content={"status": "error", "db": "unreachable"})
    return {"status": "ok"}


def domain_error_response(_: Request, exc: DomainError) -> JSONResponse:
    # Byte-for-byte what fastapi.HTTPException produced when services raised it.
    return JSONResponse(status_code=exc.status_code, content={"detail": exc.detail})


def _validation_message(exc: RequestValidationError) -> str:
    parts = []
    for error in exc.errors():
        # "body" / "query" say where the framework looked, not which field is wrong.
        where = ".".join(str(p) for p in error.get("loc", ()) if p not in ("body", "query", "path", "header"))
        message = str(error.get("msg", "invalid value"))
        parts.append(f"{where}: {message}" if where else message)
    return "; ".join(parts) or "Invalid request"


def validation_error_response(_: Request, exc: RequestValidationError) -> JSONResponse:
    """A request that fails schema validation answers with the same {"detail": "<text>"}
    every other error uses.

    FastAPI's default puts a LIST of error objects in `detail`. Every client reads
    `detail` as a string -- the phone app and the Windows build fall back to a bare
    "HTTP 422" for anything else -- so a mistyped email or a too-long device id reached
    the person as a status code and nothing they could act on. Status stays 422, the
    key stays `detail`; only its value becomes the readable line the clients expect.
    """
    return JSONResponse(status_code=422, content={"detail": _validation_message(exc)})


@asynccontextmanager
async def lifespan(_: FastAPI):
    # REALTIME_DISPATCHER=0 runs without the cross-process listener and push sweeper,
    # e.g. a one-off maintenance process importing the app.
    enabled = os.getenv("REALTIME_DISPATCHER", "1") != "0"
    if enabled:
        await dispatcher.start()
    try:
        yield
    finally:
        if enabled:
            await dispatcher.stop()


def create_app() -> FastAPI:
    """Builds the application. Everything wired into it is listed here and nowhere else."""
    docs_enabled = ENVIRONMENT != "production"
    application = FastAPI(
        lifespan=lifespan,
        title="Nurse Call Backend (multi-tenant)",
        docs_url="/docs" if docs_enabled else None,
        redoc_url="/redoc" if docs_enabled else None,
        openapi_url="/openapi.json" if docs_enabled else None,
    )

    # Times the alerting path. Added after a review found that the one number this
    # whole system exists to keep small -- button press to nurse notified -- was
    # measured nowhere, so nothing would ever notice it getting worse.
    application.middleware("http")(latency.timing_middleware)
    application.add_exception_handler(DomainError, domain_error_response)
    application.add_exception_handler(RequestValidationError, validation_error_response)

    application.add_api_route("/health", health, methods=["GET"], include_in_schema=False)
    for module in API_ROUTERS:
        application.include_router(module.router)

    web.mount_static(application)
    application.include_router(web.router)
    return application


app = create_app()
