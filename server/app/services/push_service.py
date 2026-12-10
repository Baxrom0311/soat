"""Expo push notification delivery for new calls.

This runs as a FastAPI BackgroundTask *after* the call has already been committed,
broadcast over the dashboard websocket, and the HTTP response to the ESP32 device has
been sent -- it is a pure side effect. Nothing in here may ever raise: any failure
(network error, invalid token, Expo API error) is logged and swallowed so it can never
take down or delay the main /api/v1/calls ingestion flow.

Failure is reported by return value instead: both entry points return False when not a
single phone was reached AND at least one attempt failed for a reason that may pass
(provider down, no network). The outbox keeps such an event pending and the sweeper
retries it. A partial delivery returns True -- retrying would buzz every phone that did
get the message, and the re-notify job covers the ones that did not.

No database connection is held while talking to Expo or FCM. The pool is eight
connections for the whole API; with a session open across a ten-second provider timeout,
eight slow pushes were enough to make the next button press wait for a connection.
Tokens are read and the session closed before the first request goes out, and a second
short session removes whatever turned out to be dead.
"""

import logging
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field

import requests

from app.database import SessionLocal
from app.repositories import push_token_repo
from app.services import fcm_service

logger = logging.getLogger(__name__)

EXPO_PUSH_URL = "https://exp.host/--/api/v2/push/send"

# Expo rejects requests with more than 100 messages, so large clinics must be chunked.
EXPO_PUSH_CHUNK_SIZE = 100

# FCM v1 has no multicast, so a clinic's nurses are messaged in parallel rather than
# one after another: in sequence the last phone on a 30-nurse floor heard about the
# call several seconds after the first.
FCM_PARALLEL_SENDS = 8


def _mask(token: str) -> str:
    """Enough of a push token to tell two apart in a log, not enough to send to it."""
    return f"{token[:12]}…{token[-4:]}" if len(token) > 20 else "…"


@dataclass(frozen=True)
class PushTarget:
    """One registered phone, detached from the session that read it -- so the sends
    below can run with no database connection checked out."""

    expo_push_token: str
    staff_id: int


@dataclass
class _Outcome:
    delivered: int = 0
    # Failures that may pass on another attempt: provider 5xx, timeout, no network.
    transient: int = 0
    dead: list[str] = field(default_factory=list)

    def merge(self, other: "_Outcome") -> None:
        self.delivered += other.delivered
        self.transient += other.transient
        self.dead.extend(other.dead)

    @property
    def worth_retrying(self) -> bool:
        return self.delivered == 0 and self.transient > 0


def _load_targets(clinic_id: int, floor: int | None = None) -> list[PushTarget]:
    """floor=None means every phone in the clinic (a cancellation); otherwise only the
    staff who cover that floor. The session is closed before this returns."""
    with SessionLocal() as db:
        rows = (
            push_token_repo.list_by_clinic(db, clinic_id)
            if floor is None
            else push_token_repo.list_by_clinic_for_floor(db, clinic_id, floor)
        )
        return [PushTarget(expo_push_token=row.expo_push_token, staff_id=row.staff_id) for row in rows]


def _forget_dead_tokens(tokens: list[str]) -> None:
    if not tokens:
        return
    with SessionLocal() as db:
        for token in tokens:
            push_token_repo.delete_by_token(db, token)
        db.commit()


def _is_expo(target: PushTarget) -> bool:
    return target.expo_push_token.startswith("ExponentPushToken[")


def send_new_call_notifications(
    clinic_id: int,
    *,
    call_id: int,
    room_number: str,
    floor: int,
    waited_seconds: int | None = None,
) -> bool:
    """Alert every nurse responsible for this floor, over whichever push service her
    app generation uses. Opens its own DB sessions -- by the time a BackgroundTask runs,
    the request-scoped session may be running on a different worker thread, so sharing
    it isn't worth the risk for a non-critical side effect.

    Returns False only when nothing was delivered and trying again might help; see the
    module docstring.
    """
    try:
        all_tokens = _load_targets(clinic_id, floor)
        if not all_tokens:
            logger.info("No push tokens registered for clinic_id=%s, skipping push", clinic_id)
            return True

        # A repeat says how long the patient has been waiting. The first alert
        # cannot -- there is nothing to report yet -- but by the third one the
        # number is the whole message: it is the difference between "somebody
        # called" and "somebody has been calling for nine minutes".
        if waited_seconds is None:
            title = f"Xona {room_number} chaqirdi!"
            body = f"{floor}-qavat"
        else:
            minutes = max(1, round(waited_seconds / 60))
            title = f"Xona {room_number} — {minutes} daqiqa kutyapti"
            body = f"{floor}-qavat · javob berilmadi"
        payload = {"call_id": call_id, "room_number": room_number, "floor": floor}

        # Two app generations are in the field at once while clinics migrate off the
        # Expo build, and the token itself says which is which: Expo's are always
        # `ExponentPushToken[...]`, FCM registration tokens never are. Routing on the
        # shape means no migration flag, no per-clinic switch, and no moment where a
        # nurse who has not updated yet stops receiving calls.
        expo_tokens = [t for t in all_tokens if _is_expo(t)]
        fcm_tokens = [t for t in all_tokens if not _is_expo(t)]

        outcome = _Outcome()
        if fcm_tokens:
            outcome.merge(
                _send_fcm(
                    fcm_tokens, title=title, body=body, data=payload, clinic_id=clinic_id, call_id=call_id
                )
            )
        if expo_tokens:
            outcome.merge(
                _send_expo(
                    expo_tokens, title=title, body=body, data=payload, clinic_id=clinic_id, call_id=call_id
                )
            )

        _forget_dead_tokens(outcome.dead)
        return not outcome.worth_retrying
    except Exception:
        logger.exception(
            "Unexpected error sending push notifications for clinic_id=%s call_id=%s", clinic_id, call_id
        )
        return False


def _send_expo(
    tokens: list[PushTarget],
    *,
    title: str,
    body: str,
    data: dict,
    clinic_id: int,
    call_id: int,
) -> _Outcome:
    outcome = _Outcome()
    messages = [
        {
            "to": token.expo_push_token,
            "title": title,
            "body": body,
            "data": data,
            "priority": "high",
            "sound": "default",
        }
        for token in tokens
    ]

    for start in range(0, len(messages), EXPO_PUSH_CHUNK_SIZE):
        chunk_tokens = tokens[start : start + EXPO_PUSH_CHUNK_SIZE]
        chunk_messages = messages[start : start + EXPO_PUSH_CHUNK_SIZE]
        try:
            resp = requests.post(
                EXPO_PUSH_URL,
                json=chunk_messages,
                headers={"Content-Type": "application/json", "Accept": "application/json"},
                timeout=10,
            )
        except requests.RequestException:
            logger.exception(
                "Expo push request failed for clinic_id=%s call_id=%s (chunk of %d tokens)",
                clinic_id,
                call_id,
                len(chunk_messages),
            )
            outcome.transient += len(chunk_messages)
            continue

        logger.info(
            "Expo push send -> status=%s clinic_id=%s call_id=%s tokens=%d",
            resp.status_code,
            clinic_id,
            call_id,
            len(chunk_messages),
        )

        if resp.status_code >= 400:
            logger.warning("Expo push API returned an error: %s", resp.text)
            # 429 and 5xx are Expo asking to be tried again; any other 4xx is a request
            # it will refuse just the same next time.
            if resp.status_code == 429 or resp.status_code >= 500:
                outcome.transient += len(chunk_messages)
            continue

        try:
            tickets = resp.json()
        except ValueError:
            logger.warning("Expo push API returned a non-JSON body: %s", resp.text)
            continue

        dead = _dead_expo_tokens(tickets, chunk_tokens)
        outcome.dead.extend(dead)
        outcome.delivered += len(chunk_messages) - len(dead)

    return outcome


def _dead_expo_tokens(payload: dict, tokens: list[PushTarget]) -> list[str]:
    """Expo returns one 'ticket' per message, in the same order as the request array.
    A ticket with status == 'error' and details.error == 'DeviceNotRegistered' means
    the token is permanently dead (app uninstalled, etc.) -- returned so the caller
    deletes it and we stop wasting requests on it.
    """
    tickets = payload.get("data") if isinstance(payload, dict) else None
    if not isinstance(tickets, list):
        logger.warning("Unexpected Expo push response shape: %r", payload)
        return []

    dead: list[str] = []
    for token, ticket in zip(tokens, tickets, strict=False):
        if not isinstance(ticket, dict):
            continue
        status = ticket.get("status")
        if status != "error":
            continue
        error_type = (ticket.get("details") or {}).get("error")
        logger.warning(
            "Expo push error for token=%s: %s (%s)",
            _mask(token.expo_push_token),
            ticket.get("message"),
            error_type,
        )
        if error_type == "DeviceNotRegistered":
            dead.append(token.expo_push_token)
            logger.info("Removed dead push token=%s", _mask(token.expo_push_token))
    return dead


def _send_fcm(
    tokens: list[PushTarget],
    *,
    title: str,
    body: str,
    data: dict,
    clinic_id: int,
    call_id: int,
) -> _Outcome:
    """One request per token, FCM_PARALLEL_SENDS at a time: FCM HTTP v1 has no
    multicast. A failure on one nurse's phone never stops the message reaching the
    others. Touches no database: dead tokens are returned for the caller to delete.
    """
    outcome = _Outcome()
    if not tokens:
        # Nothing to send -- most commonly a clinic where every signed-in
        # client is the legacy desktop app (no push registration at all) or
        # a brand-new test clinic with no mobile logins yet. Falling through
        # to the branch below would build a ThreadPoolExecutor sized to
        # len(tokens), i.e. max_workers=0, which raises ValueError and was
        # taking the whole acknowledge-notification step down with it on
        # every single ack for such a clinic.
        return outcome

    if not fcm_service.is_configured():
        logger.warning(
            "FCM tokens registered for clinic_id=%s but FCM is not configured -- %d nurse(s) "
            "will not be alerted",
            clinic_id,
            len(tokens),
        )
        return outcome

    def _one(token: PushTarget) -> str | None:
        try:
            return fcm_service.send(
                token.expo_push_token,
                title=title,
                body=body,
                data={**data, "clinic_id": clinic_id, "staff_id": token.staff_id},
            )
        except Exception:
            logger.exception("FCM send crashed")
            return fcm_service.TRANSIENT

    if len(tokens) == 1:
        results = [_one(tokens[0])]
    else:
        with ThreadPoolExecutor(max_workers=min(FCM_PARALLEL_SENDS, len(tokens))) as pool:
            results = list(pool.map(_one, tokens))

    for token, error in zip(tokens, results, strict=True):
        if error is None:
            outcome.delivered += 1
        elif error == fcm_service.TRANSIENT:
            outcome.transient += 1
        # Only these two mean the registration is permanently gone. Everything else --
        # quota, server error, network -- is transient, and deleting a token over a
        # transient failure silently unsubscribes a nurse until she reinstalls.
        elif error in ("UNREGISTERED", "INVALID_ARGUMENT"):
            outcome.dead.append(token.expo_push_token)
            logger.info("Removed dead FCM token (%s)", error)

    logger.info(
        "FCM push -> delivered=%d/%d clinic_id=%s call_id=%s",
        outcome.delivered,
        len(tokens),
        clinic_id,
        call_id,
    )
    return outcome


def send_ack_notifications(clinic_id: int, call_id: int) -> bool:
    """Cancel the alert on every FCM phone, including phones asleep in the background.
    Returns False only when nothing was delivered and trying again might help."""
    try:
        tokens = [t for t in _load_targets(clinic_id) if not _is_expo(t)]
        outcome = _send_fcm(
            tokens,
            title="",
            body="",
            data={"type": "ack", "call_id": call_id},
            clinic_id=clinic_id,
            call_id=call_id,
        )
        _forget_dead_tokens(outcome.dead)
        return not outcome.worth_retrying
    except Exception:
        logger.exception("Call cancellation push failed for call_id=%s", call_id)
        return False
