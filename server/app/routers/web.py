"""Everything the server hands out that is not the API: the landing page, the APK
downloads phones update from, and the dashboard SPA with its security headers.

Kept apart from app.main so the app factory reads as a list of what is wired in, and so
the API can be reasoned about without scrolling past file serving.
"""

import re
from pathlib import Path

from fastapi import APIRouter, FastAPI, Request
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

from app.core.config import PUBLIC_HOST

STATIC_DIR = Path(__file__).resolve().parents[2] / "static"
DASHBOARD_DIR = Path(__file__).resolve().parents[2] / "dashboard"

# Both directories are build or upload output, not source: `dashboard/` is produced by
# `npm run build` at deploy time and `static/` holds files that only ever existed on the
# server. Mounting one that is absent used to raise at import, which meant the whole API
# -- every patient call, every acknowledgement -- could not start on a machine where the
# dashboard had not been built yet. Importing the app must not depend on a front-end
# build; the dashboard routes below already answer 404 when the file is missing, which is
# the right failure: the API serves patients, the dashboard is a page.
router = APIRouter()


class DashboardStaticFiles(StaticFiles):
    """The dashboard build directory, with the SPA's security headers on any HTML in it.

    The build's index.html is reachable here as /dashboard-static/index.html as well as
    through the SPA routes below. Served by plain StaticFiles it came back with no
    Content-Security-Policy at all -- the same page, the same token in localStorage,
    minus the one header that protects it. JS/CSS/images are left exactly as they were.
    """

    async def get_response(self, path: str, scope):
        response = await super().get_response(path, scope)
        if response.headers.get("content-type", "").startswith("text/html"):
            _apply_dashboard_headers(response, _host_from_scope(scope))
        return response


def mount_static(app: FastAPI) -> None:
    for path in (STATIC_DIR, DASHBOARD_DIR):
        path.mkdir(parents=True, exist_ok=True)
    app.mount("/static", StaticFiles(directory=STATIC_DIR), name="static")
    # JS/CSS bundle o'z mustaqil yo'lida — qaysi SPA route orqali ochilishidan qat'i
    # nazar (/login, /app, /admin barchasi shu bitta bundle'ni yuklaydi).
    app.mount("/dashboard-static", DashboardStaticFiles(directory=DASHBOARD_DIR), name="dashboard-assets")


@router.api_route("/", methods=["GET", "HEAD"])
def landing():
    response = FileResponse(STATIC_DIR / "landing.html")
    response.headers["Cache-Control"] = "no-cache, no-store, must-revalidate"
    return response


@router.api_route("/nurse_pic.png", methods=["GET", "HEAD"])
def serve_nurse_pic():
    return FileResponse(STATIC_DIR / "nurse_pic.png")


# Google Play will not accept an app without a reachable privacy policy, and an app
# that has accounts also needs a data-deletion page. Both must answer without a
# login -- a reviewer fetches them anonymously, and a 404 or a redirect to the
# dashboard is enough to have the submission rejected. They are served from here
# rather than left as /static/*.html so the URLs stay stable even if the files move.
@router.api_route("/maxfiylik", methods=["GET", "HEAD"])
def privacy_policy():
    return _legal_page("maxfiylik.html")


@router.api_route("/malumotlarni-ochirish", methods=["GET", "HEAD"])
def data_deletion():
    return _legal_page("malumotlarni-ochirish.html")


def _legal_page(filename: str) -> FileResponse | JSONResponse:
    path = STATIC_DIR / filename
    if not path.exists():
        return JSONResponse(status_code=404, content={"detail": "Sahifa topilmadi"})
    response = FileResponse(path, media_type="text/html; charset=utf-8")
    # Short, not no-store: these pages change rarely, but when a contact address or
    # a retention period is corrected it has to be the new text that a reviewer and
    # a nurse see, not yesterday's cached copy.
    response.headers["Cache-Control"] = "public, max-age=300"
    return response


@router.api_route("/download/app", methods=["GET", "HEAD"], include_in_schema=False)
@router.api_route("/app.apk", methods=["GET", "HEAD"], include_in_schema=False)
@router.api_route("/nursecall.apk", methods=["GET", "HEAD"], include_in_schema=False)
@router.api_route("/nursecall-v3.apk", methods=["GET", "HEAD"], include_in_schema=False)
@router.api_route("/app-v3.apk", methods=["GET", "HEAD"], include_in_schema=False)
@router.api_route("/download/NurseCall.apk", methods=["GET", "HEAD"], include_in_schema=False)
def download_mobile_app():
    apk_path = STATIC_DIR / "nursecall.apk"
    if not apk_path.exists():
        return JSONResponse(status_code=404, content={"detail": "APK topilmadi"})
    response = FileResponse(
        apk_path,
        filename="NurseCall_v3.0.0.apk",
        media_type="application/vnd.android.package-archive",
    )
    response.headers["Cache-Control"] = "no-cache, no-store, must-revalidate, max-age=0"
    response.headers["Pragma"] = "no-cache"
    response.headers["Expires"] = "0"
    response.headers["CDN-Cache-Control"] = "no-store"
    response.headers["Cloudflare-CDN-Cache-Control"] = "no-store"
    return response


@router.api_route("/download/watch", methods=["GET", "HEAD"], include_in_schema=False)
@router.api_route("/watch.apk", methods=["GET", "HEAD"], include_in_schema=False)
@router.api_route("/app-watch.apk", methods=["GET", "HEAD"], include_in_schema=False)
@router.api_route("/nursecall-watch.apk", methods=["GET", "HEAD"], include_in_schema=False)
def download_watch_app():
    apk_path = STATIC_DIR / "nursecall-watch.apk"
    if not apk_path.exists():
        return JSONResponse(status_code=404, content={"detail": "Watch APK topilmadi"})
    response = FileResponse(
        apk_path,
        filename="NurseCall-Watch.apk",
        media_type="application/vnd.android.package-archive",
    )
    response.headers["Cache-Control"] = "no-cache, no-store, must-revalidate, max-age=0"
    response.headers["Pragma"] = "no-cache"
    response.headers["Expires"] = "0"
    response.headers["CDN-Cache-Control"] = "no-store"
    response.headers["Cloudflare-CDN-Cache-Control"] = "no-store"
    return response


# The dashboard keeps a 90-day bearer token in localStorage, so any script injected into
# the page could read it. This policy is what stops an injected script from running or
# from sending what it read anywhere but this origin. Inline <script> is forbidden
# (the theme bootstrap lives in theme-init.js for that reason); inline style stays
# allowed because React's style={...} props are inline styles.
# A hostname with an optional port, and nothing else. The value comes from a request
# header and ends up inside a response header, so anything that is not plainly a host
# is dropped rather than echoed.
_HOST_RE = re.compile(r"^[A-Za-z0-9.-]{1,253}(:\d{1,5})?$")


def dashboard_csp(host: str | None = None) -> str:
    """The policy for a dashboard page served on `host`.

    connect-src used to end in a bare `wss:`, i.e. a websocket to ANY host -- which is
    precisely the exfiltration channel the rest of this policy exists to close. 'self'
    covers same-origin ws/wss in current browsers; older Safari does not treat wss as
    same-origin with https, so this origin's own wss:// endpoint is named explicitly
    instead of allowing every one.
    """
    connect = "connect-src 'self'"
    if host and _HOST_RE.match(host):
        connect += f" wss://{host}"
    return "; ".join(
        [
            "default-src 'self'",
            "script-src 'self'",
            "style-src 'self' 'unsafe-inline' https://fonts.googleapis.com",
            "font-src 'self' https://fonts.gstatic.com",
            "img-src 'self' data: blob:",
            connect,
            "object-src 'none'",
            "base-uri 'self'",
            "frame-ancestors 'none'",
            "form-action 'self'",
        ]
    )


# The policy without a host, for anything that wants to read it as a constant.
DASHBOARD_CSP = dashboard_csp()


def _host_from_scope(scope) -> str | None:
    """PUBLIC_HOST when configured, otherwise the request's own Host header."""
    if PUBLIC_HOST:
        return PUBLIC_HOST
    for name, value in scope.get("headers", []):
        if name == b"host":
            return value.decode("latin-1")
    return None


def _apply_dashboard_headers(response, host: str | None) -> None:
    response.headers["Cache-Control"] = "no-cache, no-store, must-revalidate"
    response.headers["Content-Security-Policy"] = dashboard_csp(host)
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "same-origin"


def _serve_dashboard(request: Request) -> FileResponse:
    response = FileResponse(DASHBOARD_DIR / "index.html")
    _apply_dashboard_headers(response, _host_from_scope(request.scope))
    return response


# Uchta ALOHIDA route: /login (autentifikatsiya), /app (klinika xodimi paneli),
# /admin (superadmin paneli). Bir xil React bundle serve qilinadi, lekin
# qaysi panel ko'rsatilishini frontend'dagi react-router hal qiladi — rol
# tekshiruvi endi shartli render emas, alohida himoyalangan route sifatida.
for _prefix in (
    "/login",
    "/app",
    "/admin",
    "/calls",
    "/wall",
    "/rooms",
    "/devices",
    "/staff",
    "/billing",
    "/overview",
    "/clinics",
    "/plans",
    "/requests",
):
    router.add_api_route(_prefix, _serve_dashboard, methods=["GET"], include_in_schema=False)
    router.add_api_route(
        f"{_prefix}/{{rest:path}}", _serve_dashboard, methods=["GET"], include_in_schema=False
    )
