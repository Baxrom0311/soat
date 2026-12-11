"""The app-update flow: what the server tells a client about its own version.

The watch has self-blocked on `min_watch_version` since it shipped; the phone
never checked anything. These tests cover the server half of giving the phone
the same thing, plus the one rule the whole design rests on -- an outdated
build is refused everywhere EXCEPT the path a waiting patient depends on.
"""

import pytest

from app.core import deps
from app.core.config import parse_int_set
from app.routers import meta


def test_the_old_keys_are_still_there(client):
    # The watch and the Win7 client read these two and nothing else.
    body = client.get("/api/v1/meta/version").json()
    assert "min_mobile_version" in body
    assert "min_watch_version" in body


def test_the_new_keys_are_reported(client):
    body = client.get("/api/v1/meta/version").json()
    for key in (
        "latest_mobile_version",
        "mobile_update_note",
        "mobile_update_url",
        "play_listing_url",
        "play_migration",
    ):
        assert key in body, key


def test_play_migration_is_off_while_there_is_no_listing(client, monkeypatch):
    # A button that leads to an empty URL is the dead end the design forbids.
    monkeypatch.setattr(meta, "PLAY_MIGRATION_ON", True)
    monkeypatch.setattr(meta, "PLAY_LISTING_URL", "")
    assert client.get("/api/v1/meta/version").json()["play_migration"] is False


def test_play_migration_is_on_once_both_are_set(client, monkeypatch):
    monkeypatch.setattr(meta, "PLAY_MIGRATION_ON", True)
    monkeypatch.setattr(meta, "PLAY_LISTING_URL", "https://play.example/app")
    body = client.get("/api/v1/meta/version").json()
    assert body["play_migration"] is True
    assert body["play_listing_url"] == "https://play.example/app"


def test_parse_int_set_survives_rubbish():
    # The exemption list is typed by hand into a .env on a tired evening.
    assert parse_int_set("3, , x,7") == frozenset({3, 7})
    assert parse_int_set("") == frozenset()


# --- The version gate -------------------------------------------------------
#
# Hung on get_clinic_user, which the codebase already separates from
# get_clinic_user_ungated for exactly this kind of reason: "the money pressure
# belongs on clinic management, not on the alarm path". The same line holds for
# version pressure, so the alerting routes need no new carve-out list.

GATED = "/api/v1/calls/history"
OLD = {"X-Client": "mobile-flutter", "X-App-Version": "1"}


def test_a_request_with_no_client_header_is_not_blocked(client, make_clinic, login, monkeypatch):
    # The watch, the Win7 client and every Flutter build older than this one.
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    c = make_clinic()
    assert client.get(GATED, headers=login(c["nurse"])).status_code == 200


def test_an_old_mobile_build_is_refused(client, make_clinic, login, monkeypatch):
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 20)
    c = make_clinic()
    r = client.get(GATED, headers={**login(c["nurse"]), "X-Client": "mobile-flutter", "X-App-Version": "19"})
    assert r.status_code == 426
    assert r.json()["detail"] == "update_required"


def test_a_current_mobile_build_passes(client, make_clinic, login, monkeypatch):
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 20)
    c = make_clinic()
    r = client.get(GATED, headers={**login(c["nurse"]), "X-Client": "mobile-flutter", "X-App-Version": "20"})
    assert r.status_code == 200


def test_the_desk_build_is_never_blocked(client, make_clinic, login, monkeypatch):
    # Same ApiClient, same pubspec version, its own installer and its own
    # release pace. Blocking phones must not stop the nurses' station PC.
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    c = make_clinic()
    r = client.get(GATED, headers={**login(c["nurse"]), "X-Client": "desktop-flutter"})
    assert r.status_code == 200


@pytest.mark.parametrize("value", ["abc", "", "1.2", "9" * 400])
def test_an_unparseable_version_header_does_not_blow_up(client, make_clinic, login, monkeypatch, value):
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 20)
    c = make_clinic()
    r = client.get(GATED, headers={**login(c["nurse"]), "X-Client": "mobile-flutter", "X-App-Version": value})
    assert r.status_code == 200


def test_an_exempt_clinic_is_let_through(client, make_clinic, login, monkeypatch):
    c = make_clinic()
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    monkeypatch.setattr(deps, "UPDATE_BLOCK_EXEMPT_CLINICS", frozenset({c["clinic"].id}))
    r = client.get(GATED, headers={**login(c["nurse"]), **OLD})
    assert r.status_code == 200


def test_the_alerting_path_works_on_an_outdated_build(client, make_clinic, login, monkeypatch):
    # The whole point of the system. An outdated build must still show a
    # waiting patient's call.
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    c = make_clinic()
    r = client.get("/api/v1/calls/active", headers={**login(c["nurse"]), **OLD})
    assert r.status_code == 200


def test_acknowledging_works_on_an_outdated_build(client, make_clinic, login, monkeypatch):
    c = make_clinic()
    headers = login(c["nurse"])
    call_id = client.post(
        "/api/v1/calls",
        json={"device_id": c["device_id"], "ev1527_code": c["ev1527_code"]},
        headers={"X-Device-Key": c["device_key"]},
    ).json()["call_id"]
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    r = client.post(f"/api/v1/calls/{call_id}/ack", json={}, headers={**headers, **OLD})
    assert r.status_code == 200


def test_login_and_meta_are_reachable_by_an_outdated_build(client, make_clinic, monkeypatch):
    # A nurse who cannot sign in cannot be shown why she is blocked, and a
    # client that cannot read meta/version cannot learn what to do about it.
    monkeypatch.setattr(deps, "MOBILE_APP_MIN_VERSION", 99)
    c = make_clinic()
    assert client.get("/api/v1/meta/version", headers=OLD).status_code == 200
    r = client.post(
        "/api/v1/auth/login",
        json={"email": c["nurse"].email, "password": c["password"]},
        headers=OLD,
    )
    assert r.status_code == 200
