"""Regressions for the whole-server audit of 2026-12-08.

One test (or a small group) per finding, each written to fail against the code as it was.
The common thread in the worst of them is silence: a press that alerted nobody, a phone
that never registered, a push that was called delivered when nothing went out. None of
those produced an error anywhere, which is why they needed a test to be seen at all.
"""

import asyncio
import json
import logging
import threading
import uuid
from datetime import datetime, timedelta, timezone

import pytest
import requests
from sqlalchemy import select, update

from app.core import billing, security
from app.core.deps import CurrentUser
from app.core.errors import Conflict, Invalid, RateLimited, Unauthorized
from app.core.rate_limit import SlidingWindowLimiter
from app.enums import CallStatus, StaffRole
from app.main import DASHBOARD_DIR
from app.models import Call, Clinic, OutboxEvent, Plan, PushToken, Room, Staff
from app.realtime import outbox
from app.repositories import call_repo
from app.services import admin_service, auth_service, contact_request_service, fcm_service, push_service
from app.ws_manager import ConnectionManager
from jobs import check_offline_devices, renotify_waiting_calls, report_latency


def press(client, c, press_id=None):
    body = {"device_id": c["device_id"], "ev1527_code": c["ev1527_code"]}
    if press_id:
        body["press_id"] = press_id
    res = client.post("/api/v1/calls", json=body, headers={"X-Device-Key": c["device_key"]})
    assert res.status_code == 201, res.text
    return res.json()


def age_call(db, call_id, **ago):
    db.execute(
        update(Call)
        .where(Call.id == call_id)
        .values(created_at=datetime.now(timezone.utc) - timedelta(**ago))
    )
    db.commit()


def events_for(db, clinic_id):
    db.expire_all()
    return db.scalars(
        select(OutboxEvent).where(OutboxEvent.clinic_id == clinic_id).order_by(OutboxEvent.id)
    ).all()


@pytest.fixture
def pushes(monkeypatch):
    sent = []
    monkeypatch.setattr(
        push_service,
        "send_new_call_notifications",
        lambda clinic_id, **kw: sent.append(("new_call", kw["call_id"], kw.get("waited_seconds"))),
    )
    monkeypatch.setattr(
        push_service,
        "send_ack_notifications",
        lambda clinic_id, call_id: sent.append(("cancel", call_id, None)),
    )
    return sent


# ------------------------------------------------------- 1. a repeat press must be heard


def test_pressing_again_on_an_old_open_call_alerts_again(client, make_clinic, db, pushes):
    """The room that went deaf: a call nobody acknowledged swallowed every later press
    until it expired twelve hours on. Same call, but phones and boards are told again."""
    c = make_clinic()
    first = press(client, c)
    age_call(db, first["call_id"], hours=3)  # long past where re-notification gives up

    again = press(client, c)

    assert again["call_id"] == first["call_id"]
    assert again["deduplicated"] is True
    assert db.query(Call).filter_by(clinic_id=c["clinic"].id).count() == 1

    repeat = events_for(db, c["clinic"].id)[-1]
    assert repeat.message["type"] == "new_call"
    assert repeat.message["repeat"] is True
    assert repeat.message["call"]["call_id"] == first["call_id"]
    assert repeat.floor == c["room"].floor
    assert repeat.push_done_at is not None

    alerts = [p for p in pushes if p[0] == "new_call"]
    assert len(alerts) == 2
    assert alerts[1][2] >= 3 * 3600  # the repeat says how long the patient has waited


def test_a_press_inside_the_retransmit_window_stays_silent(client, make_clinic, db, pushes):
    c = make_clinic()
    first = press(client, c)
    again = press(client, c)

    assert again["deduplicated"] is True
    assert len(events_for(db, c["clinic"].id)) == 1
    assert pushes == [("new_call", first["call_id"], None)]


def test_a_held_button_alerts_once_per_window_not_once_per_frame(client, make_clinic, db, pushes):
    c = make_clinic()
    first = press(client, c)
    age_call(db, first["call_id"], minutes=30)

    press(client, c)
    press(client, c)  # second receiver, or the next RF frame
    press(client, c)

    assert len([p for p in pushes if p[0] == "new_call"]) == 2


def test_a_firmware_retry_of_the_same_press_never_alerts_twice(client, make_clinic, db, pushes):
    """Same press_id == the same press arriving late, not the patient asking again."""
    c = make_clinic()
    press_id = f"{c['device_id']}-{uuid.uuid4().hex[:16]}"
    first = press(client, c, press_id)
    age_call(db, first["call_id"], minutes=30)

    retried = press(client, c, press_id)

    assert retried["call_id"] == first["call_id"]
    assert len(events_for(db, c["clinic"].id)) == 1
    assert len(pushes) == 1


# --------------------------------------------------- 2. the Flutter app can register


def test_an_fcm_token_can_be_registered(client, make_clinic, login, db):
    c = make_clinic()
    token = "dQw4w9WgXcQ-abcdefghij:APA91b" + "Hun4MxP5egoKMwt2KZFBaFUH-1RYqx_" * 4
    res = client.post("/api/v1/push-tokens", headers=login(c["nurse"]), json={"expo_push_token": token})
    assert res.status_code == 200, res.text
    assert db.query(PushToken).filter_by(expo_push_token=token).one().staff_id == c["nurse"].id


@pytest.mark.parametrize(
    "junk",
    ["short", "has spaces " * 6, "ExponentPushToken[" + "x" * 40, "<script>" * 8, "a" * 1025],
)
def test_a_token_of_neither_shape_is_still_refused(client, make_clinic, login, junk):
    c = make_clinic()
    res = client.post("/api/v1/push-tokens", headers=login(c["nurse"]), json={"expo_push_token": junk})
    assert res.status_code == 422


# ------------------------------------------- 3. deleting a room keeps what happened in it


def test_deleting_a_room_keeps_its_calls_and_closes_the_open_one(client, make_clinic, login, db):
    c = make_clinic(room_number="304", floor=3)
    admin = login(c["admin"])
    answered = press(client, c)["call_id"]
    assert client.post(f"/api/v1/calls/{answered}/ack", headers=admin, json={}).status_code == 200
    waiting = press(client, c)["call_id"]
    room_id, clinic_id = c["room"].id, c["clinic"].id

    assert client.delete(f"/api/v1/rooms/{room_id}", headers=admin).status_code == 204

    db.expunge_all()
    assert db.get(Room, room_id) is None
    kept = {call.id: call for call in db.query(Call).filter_by(clinic_id=clinic_id)}
    assert set(kept) == {answered, waiting}
    assert kept[answered].status == CallStatus.ACKNOWLEDGED
    assert kept[answered].room_id is None
    assert (kept[answered].room_number, kept[answered].floor) == ("304", 3)
    # Nobody answered it -- the room it was waiting in stopped existing.
    assert kept[waiting].status == CallStatus.EXPIRED
    assert kept[waiting].acknowledged_at is None

    # Boards are told to drop the open one, phones to stop ringing for it.
    closing = events_for(db, clinic_id)[-1]
    assert closing.message == {"type": "ack", "call_id": waiting, "status": "expired"}
    assert closing.push == {"kind": "cancel", "call_id": waiting}

    assert client.get("/api/v1/calls/active", headers=admin).json() == []
    history = client.get("/api/v1/calls/history", headers=admin).json()
    assert {(h["call_id"], h["room_number"], h["floor"]) for h in history} == {
        (answered, "304", 3),
        (waiting, "304", 3),
    }


def test_history_of_a_deleted_room_still_respects_floor_assignments(client, make_clinic, login, db):
    from app.repositories import staff_floor_repo

    c = make_clinic(room_number="304", floor=3)
    press(client, c)
    assert client.delete(f"/api/v1/rooms/{c['room'].id}", headers=login(c["admin"])).status_code == 204

    staff_floor_repo.set_floors(db, c["nurse"].id, [1])
    db.commit()
    assert client.get("/api/v1/calls/history", headers=login(c["nurse"])).json() == []
    staff_floor_repo.set_floors(db, c["nurse"].id, [3])
    db.commit()
    assert len(client.get("/api/v1/calls/history", headers=login(c["nurse"])).json()) == 1


# ------------------------------------------------------------- 4. login ceilings


def test_one_address_cannot_walk_through_many_emails(client, monkeypatch):
    """Each email was its own key, so this was never limited -- and every attempt is a
    full bcrypt on the box that also has to answer button presses."""
    monkeypatch.setattr(
        auth_service, "_login_ip_limiter", SlidingWindowLimiter(max_events=3, window_seconds=60)
    )
    codes = [
        client.post(
            "/api/v1/auth/login", json={"email": f"nobody-{uuid.uuid4().hex}@test.uz", "password": "x" * 10}
        ).status_code
        for _ in range(5)
    ]
    assert codes == [401, 401, 401, 429, 429]


def test_many_addresses_cannot_each_get_a_fresh_budget_on_one_account(make_clinic, db, monkeypatch):
    monkeypatch.setattr(
        auth_service, "_login_account_limiter", SlidingWindowLimiter(max_events=3, window_seconds=600)
    )
    c = make_clinic()
    for i in range(3):
        with pytest.raises(Unauthorized):
            auth_service.login(db, email=c["nurse"].email, password="wrong-guess", client_ip=f"10.0.0.{i}")
    # A fourth address, and even the right password: the account is closed for the window.
    with pytest.raises(RateLimited):
        auth_service.login(db, email=c["nurse"].email, password=c["password"], client_ip="10.0.0.99")


def test_signing_in_correctly_never_counts_against_the_account(make_clinic, db, monkeypatch):
    monkeypatch.setattr(
        auth_service, "_login_account_limiter", SlidingWindowLimiter(max_events=2, window_seconds=600)
    )
    c = make_clinic()
    for i in range(5):
        out = auth_service.login(db, email=c["nurse"].email, password=c["password"], client_ip=f"10.1.0.{i}")
        assert out.access_token


# ------------------------------------- 5/6. a push that did not go out is not "done"


def test_a_push_that_reached_nobody_stays_pending_and_is_retried(client, make_clinic, db, monkeypatch):
    attempts = []

    def provider_down(clinic_id, **kw):
        attempts.append(kw["call_id"])
        return len(attempts) > 2  # fails twice, then gets through

    monkeypatch.setattr(push_service, "send_new_call_notifications", provider_down)
    c = make_clinic()
    call_id = press(client, c)["call_id"]

    [event] = events_for(db, c["clinic"].id)
    assert event.push_done_at is None, "a failed send was recorded as delivered"
    assert event.push_claimed_at is None, "the claim must be released so the sweeper retries promptly"
    assert event.push_attempts == 1

    event.created_at = datetime.now(timezone.utc) - timedelta(seconds=30)
    db.commit()
    outbox.sweep_pushes()
    assert events_for(db, c["clinic"].id)[0].push_done_at is None
    outbox.sweep_pushes()

    assert attempts == [call_id] * 3
    assert events_for(db, c["clinic"].id)[0].push_done_at is not None


def test_a_late_alert_is_not_sent_for_a_call_already_answered(client, make_clinic, login, db, monkeypatch):
    """Swept minutes later, after the nurse acknowledged: ringing now would undo the cancel."""
    monkeypatch.setattr(outbox, "deliver_push", lambda event_id: None)
    sent = []
    monkeypatch.setattr(
        push_service, "send_new_call_notifications", lambda clinic_id, **kw: sent.append(kw["call_id"])
    )
    monkeypatch.setattr(push_service, "send_ack_notifications", lambda clinic_id, call_id: None)
    c = make_clinic()
    call_id = press(client, c)["call_id"]
    assert client.post(f"/api/v1/calls/{call_id}/ack", headers=login(c["nurse"]), json={}).status_code == 200

    for event in events_for(db, c["clinic"].id):
        event.created_at = datetime.now(timezone.utc) - timedelta(seconds=30)
    db.commit()
    outbox.sweep_pushes()

    assert sent == []
    assert all(e.push_done_at is not None for e in events_for(db, c["clinic"].id))


def _fcm_token(db, c):
    row = PushToken(
        clinic_id=c["clinic"].id, staff_id=c["nurse"].id, expo_push_token=f"fcm-{uuid.uuid4().hex}"
    )
    db.add(row)
    db.commit()
    return row


def test_the_push_service_says_when_nothing_got_through(make_clinic, db, monkeypatch):
    c = make_clinic()
    _fcm_token(db, c)
    _fcm_token(db, c)
    monkeypatch.setattr(fcm_service, "is_configured", lambda: True)
    send = lambda **kw: push_service.send_new_call_notifications(  # noqa: E731
        c["clinic"].id, call_id=1, room_number="101", floor=1, **kw
    )

    monkeypatch.setattr(fcm_service, "send", lambda token, **_: fcm_service.TRANSIENT)
    assert send() is False
    assert push_service.send_ack_notifications(c["clinic"].id, 1) is False
    # A transient failure must never cost a nurse her registration.
    assert db.query(PushToken).filter_by(clinic_id=c["clinic"].id).count() == 2

    # One phone reached: not retried, or that phone would buzz again for the same call.
    results = iter([None, fcm_service.TRANSIENT])
    lock = threading.Lock()

    def one_of_two(token, **_):
        with lock:
            return next(results)

    monkeypatch.setattr(fcm_service, "send", one_of_two)
    assert send() is True


def test_no_database_connection_is_held_while_the_provider_is_slow(make_clinic, db, monkeypatch):
    """The pool is eight connections for the whole API. A push used to keep one checked
    out across the provider's timeout, so eight slow pushes could stall a button press."""
    from app.database import engine

    c = make_clinic()
    _fcm_token(db, c)
    clinic_id = c["clinic"].id
    db.rollback()  # hand this test's own connection back before counting
    checked_out = []

    def watching(token, **_):
        checked_out.append(engine.pool.checkedout())
        return None

    monkeypatch.setattr(fcm_service, "is_configured", lambda: True)
    monkeypatch.setattr(fcm_service, "send", watching)
    assert push_service.send_new_call_notifications(clinic_id, call_id=1, room_number="101", floor=1)
    assert checked_out == [0]


def test_fcm_reports_a_network_failure_as_transient(monkeypatch):
    class _Down:
        def post(self, *a, **k):
            raise requests.ConnectionError("no route")

    monkeypatch.setattr(fcm_service, "_load", lambda: (object(), "proj"))
    monkeypatch.setattr(fcm_service, "_access_token", lambda: "access")
    monkeypatch.setattr(fcm_service, "_http", lambda: _Down())
    assert fcm_service.send("tok", title="t", body="b", data={}) == fcm_service.TRANSIENT


# ------------------------------------------------------------------ 8/17. websockets


class _Socket:
    def __init__(self, fail=False):
        self.sent: list[dict] = []
        self.fail = fail
        self.closed_with: int | None = None

    async def send_text(self, text: str) -> None:
        if self.fail:
            raise RuntimeError("socket o'lgan")
        self.sent.append(json.loads(text))

    async def close(self, code: int = 1000) -> None:
        self.closed_with = code


def test_a_socket_that_failed_a_send_is_closed_not_left_deaf():
    m = ConnectionManager()
    dead, alive = _Socket(fail=True), _Socket()
    m.register(dead, 1, role="nurse")
    m.register(alive, 1, role="nurse")

    asyncio.run(m.broadcast(1, {"type": "new_call"}))

    assert dead.closed_with == 1011
    assert alive.closed_with is None and len(alive.sent) == 1
    assert m.active[1] == [alive]


def test_a_failed_authority_read_asks_the_client_to_retry_not_to_sign_out():
    """4401 makes a client throw its session away. A database hiccup must not do that."""
    m = ConnectionManager()

    async def db_down():
        raise RuntimeError("connection refused")

    async def really_gone():
        return None

    retry, signed_out = _Socket(), _Socket()
    m.register(retry, 1, role="nurse", validate=db_down, staff_id=1)
    m.register(signed_out, 1, role="nurse", validate=really_gone, staff_id=2)

    assert asyncio.run(m.revalidate(retry, 1)) is False
    assert asyncio.run(m.revalidate(signed_out, 1)) is False

    assert retry.closed_with == 4503
    assert signed_out.closed_with == 4401
    assert 1 not in m.active  # neither stream stays authorized


def test_the_handshake_answers_4503_when_authority_cannot_be_read(make_clinic, login, monkeypatch):
    from fastapi.testclient import TestClient
    from starlette.websockets import WebSocketDisconnect

    from app.main import app
    from app.routers import ws as ws_router

    c = make_clinic()
    token = login(c["nurse"])["Authorization"].split(" ")[1]

    def broken(*a, **k):
        raise RuntimeError("database is down")

    monkeypatch.setattr(ws_router, "get_current_user_ws", broken)
    with (
        TestClient(app) as client,
        client.websocket_connect("/ws/calls", subprotocols=["bearer", token]) as ws,
        pytest.raises(WebSocketDisconnect) as closed,
    ):
        ws.receive_json()
    assert closed.value.code == 4503


@pytest.mark.parametrize("event", ["unassigned_signal", "unassigned_removed"])
def test_unassigned_signal_events_reach_admins_only(event):
    m = ConnectionManager()
    nurse, admin = _Socket(), _Socket()
    m.register(nurse, 1, role=StaffRole.NURSE.value)
    m.register(admin, 1, role=StaffRole.ADMIN.value)

    asyncio.run(m.broadcast(1, {"type": event}))
    asyncio.run(m.broadcast(1, {"type": "ack", "call_id": 1}))

    assert [m["type"] for m in admin.sent] == [event, "ack"]
    assert [m["type"] for m in nurse.sent] == ["ack"]


# ------------------------------------------------- 9. superadmin sessions, latency job


def test_the_latency_job_mints_a_token_the_api_still_accepts(client, db):
    """It claimed session version 0, so it was rejected as revoked from the first time
    the superadmin changed their password -- and the report failed every day after."""
    admin = (
        db.query(Staff)
        .filter(Staff.clinic_id.is_(None), Staff.role == StaffRole.SUPERADMIN)
        .order_by(Staff.id)
        .first()
    )
    if admin is None:
        admin = Staff(
            clinic_id=None,
            email=f"root-{uuid.uuid4().hex[:8]}@test.uz",
            password_hash=security.hash_password("parol12345"),
            role=StaffRole.SUPERADMIN,
            name="Root",
        )
        db.add(admin)
    admin.session_version = 4  # as after a few password changes
    db.commit()

    token = report_latency.mint_token()
    res = client.get("/api/v1/meta/latency", headers={"Authorization": f"Bearer {token}"})
    assert res.status_code == 200, res.text


# --------------------------------------------- 10. secrets stay out of the job logs


def test_a_failed_telegram_send_does_not_log_the_bot_token(monkeypatch, caplog):
    secret = "123456:AAH-not-a-real-token"
    monkeypatch.setattr(check_offline_devices, "TELEGRAM_BOT_TOKEN", secret)
    monkeypatch.setattr(check_offline_devices, "TELEGRAM_CHAT_ID", "42")
    monkeypatch.setattr(check_offline_devices, "NTFY_TOPIC_URL", "https://ntfy.example/topic-is-a-password")

    def unreachable(url, **kw):
        # What requests really raises: the full URL, token and all, in the message.
        raise requests.ConnectionError(f"Max retries exceeded with url: {url}")

    monkeypatch.setattr(check_offline_devices.requests, "post", unreachable)
    with caplog.at_level(logging.DEBUG):
        assert check_offline_devices.notify("xabar", urgent=True) is False

    assert caplog.records, "the failure must still be logged"
    assert secret not in caplog.text
    assert "topic-is-a-password" not in caplog.text


# ---------------------------------------------------------- 11. the rate limiter


def test_the_limiter_survives_many_threads_on_one_key():
    limiter = SlidingWindowLimiter(max_events=50, window_seconds=0.001, max_keys=8)
    errors = []

    def hammer(n):
        try:
            for i in range(3000):
                limiter.check("shared")
                limiter.check(f"k{n}-{i % 16}")
        except Exception as exc:  # noqa: BLE001
            errors.append(exc)

    threads = [threading.Thread(target=hammer, args=(n,)) for n in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()

    assert errors == []
    assert limiter.tracked_keys() <= 8


def test_is_limited_asks_without_spending_budget():
    limiter = SlidingWindowLimiter(max_events=2, window_seconds=60)
    assert limiter.is_limited("a") is False
    assert limiter.is_limited("a") is False
    assert limiter.check("a") and limiter.check("a")
    assert limiter.is_limited("a") is True
    assert limiter.check("a") is False


# ------------------------------------------------------------ 12/13. re-notification


def test_renotification_is_paced_by_the_last_alert_not_the_clock_minute():
    due = renotify_waiting_calls.should_renotify
    assert due(30, 30) is False  # too fresh
    assert due(120, 58) is True  # a run two seconds early must not skip the minute
    assert due(120, 20) is False  # just alerted (a repeat press did it)
    # Slow phase: one in five minutes, whichever minute the timer lands in.
    assert due(20 * 60 + 7, 4 * 60 + 50) is True
    assert due(20 * 60 + 7, 2 * 60) is False
    assert due(3 * 3600, 3 * 3600) is False  # past RENOTIFY_MAX_HOURS


def test_a_renotification_is_not_claimed_for_a_call_already_answered(client, make_clinic, login, db):
    c = make_clinic()
    call_id = press(client, c)["call_id"]
    now = datetime.now(timezone.utc)

    assert call_repo.claim_realert(db, call_id, previous=None, now=now) is True
    db.commit()
    # A second run that read the row before the first one claimed it.
    assert call_repo.claim_realert(db, call_id, previous=None, now=now) is False
    db.commit()

    assert client.post(f"/api/v1/calls/{call_id}/ack", headers=login(c["nurse"]), json={}).status_code == 200
    assert call_repo.claim_realert(db, call_id, previous=now, now=datetime.now(timezone.utc)) is False
    db.rollback()


def test_the_renotify_job_skips_a_call_answered_while_it_was_sending(client, make_clinic, login, db, pushes):
    c = make_clinic()
    call_id = press(client, c)["call_id"]
    age_call(db, call_id, minutes=3)
    due = [
        row
        for row in renotify_waiting_calls.collect(db, datetime.now(timezone.utc))
        if row["call_id"] == call_id
    ]
    assert len(due) == 1
    db.rollback()

    assert client.post(f"/api/v1/calls/{call_id}/ack", headers=login(c["nurse"]), json={}).status_code == 200
    assert renotify_waiting_calls._claim(due[0]) is False


# ------------------------------------------------------------------ 14. contact form


def test_the_lead_notification_escapes_what_the_visitor_typed(monkeypatch):
    import urllib.request

    from app.core import config

    monkeypatch.setattr(config, "TELEGRAM_BOT_TOKEN", "t")
    monkeypatch.setattr(config, "TELEGRAM_CHAT_ID", "1")
    sent = []

    class _Ok:
        def __enter__(self):
            return self

        def __exit__(self, *a):
            return False

    monkeypatch.setattr(
        urllib.request, "urlopen", lambda req, timeout=None: sent.append(json.loads(req.data)) or _Ok()
    )
    contact_request_service._send_telegram_notification(
        name="A<B & Co",
        phone="+998901234567",
        clinic_name='<a href="https://evil.example">bosing</a>',
        message=None,
        client_ip="1.2.3.4",
    )
    [payload] = sent
    assert "A&lt;B &amp; Co" in payload["text"]
    assert "<a href" not in payload["text"]
    assert "<b>Tel:</b>" in payload["text"]  # our own markup is untouched


# ---------------------------------------------------------------------- 15. payments


def _billed_clinic(db, make_clinic, *, monthly=100_000, annual=1_000_000, period=1):
    c = make_clinic()
    plan = Plan(
        name=f"Tarif {uuid.uuid4().hex[:8]}",
        price_per_device_monthly=monthly,
        price_per_device_annual=annual,
        min_price_monthly=0,
        min_price_annual=0,
    )
    db.add(plan)
    db.flush()
    clinic = db.get(Clinic, c["clinic"].id)
    clinic.plan_id = plan.id
    clinic.billing_period_months = period
    db.commit()
    actor = CurrentUser(c["admin"].id, None, "superadmin", "root@test.uz", "Root")
    return c, actor


def _pay(db, clinic_id, actor, **kw):
    kw.setdefault("note", None)
    kw.setdefault("recorded_by", "Root")
    return admin_service.record_payment(db, clinic_id, actor=actor, **kw)


def test_a_payment_is_checked_against_the_period_it_actually_covers(make_clinic, db):
    c, actor = _billed_clinic(db, make_clinic)  # monthly clinic, one receiver
    clinic_id = c["clinic"].id

    # Three months up front costs three months -- not the one month the clinic is
    # configured for, which is what the check used to compare against.
    with pytest.raises(Invalid):
        _pay(db, clinic_id, actor, amount=100_000, period_months=3)
    db.rollback()
    assert _pay(db, clinic_id, actor, amount=300_000, period_months=3).period_months == 3
    # Unchanged for the ordinary case: no period sent == the clinic's own.
    assert _pay(db, clinic_id, actor, amount=100_000, period_months=None).period_months == 1
    # A year is the annual rate, and a year and a month is both.
    assert _pay(db, clinic_id, actor, amount=1_000_000, period_months=12).amount == 1_000_000
    assert _pay(db, clinic_id, actor, amount=1_100_000, period_months=13).amount == 1_100_000


def test_price_for_period_agrees_with_effective_price_on_the_configured_period(make_clinic, db):
    c, _ = _billed_clinic(db, make_clinic, period=12)
    clinic = db.get(Clinic, c["clinic"].id)
    plan = db.get(Plan, clinic.plan_id)
    assert billing.price_for_period(clinic, plan, 2, 12) == billing.effective_price(clinic, plan, 2)
    clinic.custom_price_amount = 700_000  # negotiated, per configured (annual) period
    assert billing.price_for_period(clinic, plan, 2, 24) == 1_400_000
    assert billing.price_for_period(clinic, plan, 2, 3) is None  # no defined figure
    db.rollback()


def test_an_idempotency_key_reused_for_another_clinic_is_a_conflict_not_a_500(make_clinic, db):
    a, actor = _billed_clinic(db, make_clinic)
    b, _ = _billed_clinic(db, make_clinic)
    key = uuid.uuid4().hex

    first = _pay(db, a["clinic"].id, actor, amount=100_000, period_months=None, idempotency_key=key)
    # The same request again is still the same payment...
    again = _pay(db, a["clinic"].id, actor, amount=100_000, period_months=None, idempotency_key=key)
    assert again.id == first.id
    # ...but the same key for a different clinic is refused cleanly, and pays nothing.
    with pytest.raises(Conflict):
        _pay(db, b["clinic"].id, actor, amount=100_000, period_months=None, idempotency_key=key)
    db.rollback()
    assert db.get(Clinic, b["clinic"].id).paid_until is None


# ---------------------------------------------------------------------- 16. passwords


def test_a_password_bcrypt_cannot_hash_is_refused_cleanly(client, make_clinic, login):
    c = make_clinic()
    res = client.post(
        "/api/v1/staff",
        headers=login(c["admin"]),
        json={
            "email": f"long-{uuid.uuid4().hex[:8]}@test.uz",
            "password": "p" * 73,
            "role": "nurse",
            "name": "N",
        },
    )
    assert res.status_code == 422, res.text
    assert "72" in res.json()["detail"]

    # Bytes, not characters: 40 Cyrillic letters are 80 bytes.
    res = client.post(
        "/api/v1/auth/change-password",
        headers=login(c["nurse"]),
        json={"current_password": c["password"], "new_password": "п" * 40},
    )
    assert res.status_code == 422, res.text


def test_an_overlong_password_at_login_is_wrong_not_a_crash(client, make_clinic):
    c = make_clinic()
    res = client.post("/api/v1/auth/login", json={"email": c["nurse"].email, "password": "x" * 500})
    assert res.status_code == 401


def test_a_long_password_set_under_the_old_bcrypt_still_verifies():
    """Older bcrypt hashed only the first 72 bytes without complaint; 5.x refuses the
    input outright. Verifying the same 72 keeps such an account able to sign in."""
    long_password = "k" * 90
    stored = security.hash_password(long_password[:72])  # what the old library stored
    assert security.verify_password(long_password, stored) is True
    assert security.verify_password("z" + long_password[1:], stored) is False


# ------------------------------------------------- (c) validation errors are readable


def test_a_validation_error_is_one_readable_string(client):
    res = client.post("/api/v1/auth/login", json={"email": "not-an-email", "password": "x"})
    assert res.status_code == 422
    body = res.json()
    assert set(body) == {"detail"}
    assert isinstance(body["detail"], str)
    assert body["detail"].startswith("email:")

    res = client.post("/api/v1/auth/login", json={})
    assert res.status_code == 422
    assert "email" in res.json()["detail"] and "password" in res.json()["detail"]


# -------------------------------------------------------------- 21 / (d). dashboard CSP


def _with_index(fn):
    index = DASHBOARD_DIR / "index.html"
    created = not index.exists()
    if created:
        index.write_text("<!doctype html><title>t</title>")
    try:
        return fn()
    finally:
        if created:
            index.unlink()


def _connect_src(csp: str) -> list[str]:
    [directive] = [d.strip() for d in csp.split(";") if d.strip().startswith("connect-src")]
    return directive.split()[1:]


@pytest.mark.parametrize("path", ["/login", "/dashboard-static/index.html"])
def test_the_dashboard_page_has_the_same_policy_by_either_door(client, path):
    res = _with_index(lambda: client.get(path))
    assert res.status_code == 200
    csp = res.headers["content-security-policy"]
    assert "script-src 'self'" in csp
    assert "frame-ancestors 'none'" in csp
    assert res.headers["x-content-type-options"] == "nosniff"
    # Its own origin for websockets, and not every wss:// host there is.
    assert _connect_src(csp) == ["'self'", "wss://testserver"]


def test_a_hostile_host_header_is_not_echoed_into_the_policy(client):
    res = _with_index(lambda: client.get("/login", headers={"Host": "evil.example; script-src *"}))
    assert res.status_code == 200
    assert _connect_src(res.headers["content-security-policy"]) == ["'self'"]
    assert "evil" not in res.headers["content-security-policy"]


def test_dashboard_assets_are_served_without_the_page_headers(client):
    asset = DASHBOARD_DIR / f"probe-{uuid.uuid4().hex[:8]}.js"
    asset.write_text("// probe")
    try:
        res = client.get(f"/dashboard-static/{asset.name}")
    finally:
        asset.unlink()
    assert res.status_code == 200
    assert "content-security-policy" not in res.headers


# --- Xona raqami: har bir klientda eng katta shrift bilan chiziladigan maydon --------
# Maydon cheklanmagan `str` edi. Haqiqiy klinikalarda "306- xona", "314-xona " kabi
# yozilgan (oxirida bo'sh joy bilan), ya'ni ekranda bir xil ko'rinadigan ikki xona
# bo'lishi mumkin edi; uzun qiymat esa soatda "Tasdiqlash" tugmasini ekrandan
# chiqarib yuborardi.


def test_a_room_number_is_trimmed_before_it_is_stored(client, make_clinic, login):
    c = make_clinic()
    res = client.post(
        "/api/v1/rooms", headers=login(c["admin"]), json={"room_number": "  314-xona  ", "floor": 3}
    )
    assert res.status_code == 201, res.text
    assert res.json()["room_number"] == "314-xona"


def test_inner_whitespace_is_collapsed_so_two_rooms_cannot_look_alike(client, make_clinic, login):
    c = make_clinic()
    headers = login(c["admin"])
    first = client.post("/api/v1/rooms", headers=headers, json={"room_number": "306 xona", "floor": 3})
    assert first.status_code == 201, first.text
    # "306  xona" ko'z bilan "306 xona" dan farq qilmaydi -- ikkinchi xona emas.
    second = client.post("/api/v1/rooms", headers=headers, json={"room_number": "306  xona", "floor": 3})
    assert second.status_code == 409, second.text


@pytest.mark.parametrize("bad", ["", "   ", "Reanimatsiya bloki 12-xona"])
def test_an_empty_or_oversized_room_number_is_refused(client, make_clinic, login, bad):
    c = make_clinic()
    res = client.post("/api/v1/rooms", headers=login(c["admin"]), json={"room_number": bad, "floor": 3})
    assert res.status_code == 422, res.text
    assert isinstance(res.json()["detail"], str)


def test_renaming_a_room_trims_it_too_and_an_omitted_name_is_left_alone(client, make_clinic, login):
    c = make_clinic()
    headers = login(c["admin"])
    room_id = client.post(
        "/api/v1/rooms", headers=headers, json={"room_number": "401", "floor": 4}
    ).json()["id"]

    renamed = client.patch(f"/api/v1/rooms/{room_id}", headers=headers, json={"room_number": " 401-xona "})
    assert renamed.status_code == 200, renamed.text
    assert renamed.json()["room_number"] == "401-xona"

    moved = client.patch(f"/api/v1/rooms/{room_id}", headers=headers, json={"floor": 5})
    assert moved.status_code == 200, moved.text
    assert moved.json() == {"id": room_id, "room_number": "401-xona", "floor": 5}
