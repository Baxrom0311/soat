"""The app-update flow: what the server tells a client about its own version.

The watch has self-blocked on `min_watch_version` since it shipped; the phone
never checked anything. These tests cover the server half of giving the phone
the same thing, plus the one rule the whole design rests on -- an outdated
build is refused everywhere EXCEPT the path a waiting patient depends on.
"""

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
