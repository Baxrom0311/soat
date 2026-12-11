import asyncio
import logging
import time
from contextlib import suppress

from fastapi import APIRouter, WebSocket, WebSocketDisconnect
from starlette.concurrency import run_in_threadpool

from app.core.deps import get_current_user_ws
from app.database import SessionLocal
from app.repositories import clinic_repo, staff_floor_repo
from app.ws_manager import WS_CLOSE_TRY_AGAIN, WS_CLOSE_UNAUTHORIZED, manager

logger = logging.getLogger(__name__)

router = APIRouter()

# How long the loop waits for a client frame before revalidating anyway.
REVALIDATE_EVERY_SECONDS = 30
# A client frame triggers a revalidation too (that is what makes a deleted account's
# stream close promptly), but each one is a database read: unthrottled, a client sending
# frames in a loop could keep the eight-connection pool busy on its own.
REVALIDATE_MIN_INTERVAL_SECONDS = 1


def _token_from_subprotocol(websocket: WebSocket) -> str | None:
    """Reads the JWT out of `Sec-WebSocket-Protocol: bearer, <token>`.

    Preferred over `?token=` because a query string is written verbatim into uvicorn's
    access log and nginx's -- a production journal was found holding 131 live session
    tokens that way. Subprotocol values never appear in either access log.
    """
    header = websocket.headers.get("sec-websocket-protocol")
    if not header:
        return None
    parts = [p.strip() for p in header.split(",")]
    if len(parts) >= 2 and parts[0].lower() == "bearer" and parts[1]:
        return parts[1]
    return None


@router.websocket("/ws/calls")
async def ws_calls(websocket: WebSocket, token: str | None = None):
    # `?token=` is a DEPRECATED fallback, kept only so an already-loaded dashboard tab
    # (serving a cached build from before this change) keeps working. It is redacted in
    # the logs by app.core.log_redaction. New clients must use the subprotocol.
    subprotocol_token = _token_from_subprotocol(websocket)

    # NOT billing-gated, matching GET /api/v1/calls/active (get_clinic_user_ungated):
    # this socket is how a live call reaches the board a nurse is watching, so gating it
    # would mean an unpaid invoice can stop a patient's call from being seen. Only
    # management is withheld from a blocked clinic. The two must agree -- gating one and
    # not the other would leave the board silently stale instead of visibly blocked.
    # 4402 is therefore no longer sent; anything unauthorized gets 4401.
    #
    # The session is opened before accept() so the token can be revalidated against the
    # staff row: a deleted account must not be able to hold an open call stream for the
    # remaining lifetime of its (year-long) token.
    credential = subprotocol_token or token

    def read_authority():
        with SessionLocal() as db:
            user = get_current_user_ws(credential, db)
            if user is None or user.clinic_id is None or clinic_repo.get(db, user.clinic_id) is None:
                return None
            floors = staff_floor_repo.get_visible_floors(db, user.staff_id, user.role) or []
            return user, floors

    # 4401 must only ever mean "this token/user is really invalid" -- clients sign out
    # on it. A database read that THREW says nothing about the token, so it is kept
    # apart and answered with 4503 ("try again") below.
    read_failed = False
    try:
        initial = await run_in_threadpool(read_authority)
    except Exception:
        logger.warning("Could not read authority for a call stream handshake", exc_info=True)
        initial = None
        read_failed = True

    # Accept up front: a close() before accept() is downgraded to HTTP 403 and the
    # custom close code never reaches the browser. Accept-then-close delivers 4401.
    # When the client offered a subprotocol we MUST echo one back or the browser fails
    # the connection itself.
    await websocket.accept(subprotocol="bearer" if subprotocol_token else None)

    if initial is None:
        await websocket.close(code=WS_CLOSE_TRY_AGAIN if read_failed else WS_CLOSE_UNAUTHORIZED)
        return
    user, floors = initial

    async def validate():
        current = await run_in_threadpool(read_authority)
        if current is None or current[0].clinic_id != user.clinic_id:
            return None
        return current[0].role, current[1]

    manager.register(
        websocket, user.clinic_id, role=user.role, floors=floors, validate=validate, staff_id=user.staff_id
    )
    # Starts in the past so the first client frame revalidates immediately.
    last_validated = time.monotonic() - REVALIDATE_MIN_INTERVAL_SECONDS
    try:
        while True:
            with suppress(asyncio.TimeoutError):
                await asyncio.wait_for(websocket.receive_text(), timeout=REVALIDATE_EVERY_SECONDS)
            if time.monotonic() - last_validated < REVALIDATE_MIN_INTERVAL_SECONDS:
                continue
            last_validated = time.monotonic()
            if not await manager.revalidate(websocket, user.clinic_id):
                return
    except (WebSocketDisconnect, RuntimeError):
        pass
    finally:
        manager.disconnect(websocket, user.clinic_id)
