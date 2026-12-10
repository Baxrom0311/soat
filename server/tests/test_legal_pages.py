"""The two pages Google Play fetches before it will publish the app.

Play requires a privacy policy URL for every app, and a data-deletion URL for any
app that has accounts. A reviewer fetches both anonymously. If either answers 404,
redirects to a login, or comes back as a download instead of a page, the submission
is rejected -- and the rejection names neither the URL nor the reason clearly.

These are cheap tests for an expensive failure: the cost of getting it wrong is a
review cycle measured in days, repeated.
"""

import pytest

from app.main import STATIC_DIR

LEGAL_URLS = ["/maxfiylik", "/malumotlarni-ochirish"]


@pytest.mark.parametrize("url", LEGAL_URLS)
def test_the_page_is_served_as_html_without_a_login(client, url):
    res = client.get(url)
    assert res.status_code == 200, res.text
    assert res.headers["content-type"].startswith("text/html")
    # No Authorization header was sent and none may be demanded: the reviewer, and
    # any nurse reading the policy, arrives as an anonymous visitor.
    assert "WWW-Authenticate" not in res.headers


@pytest.mark.parametrize("url", LEGAL_URLS)
def test_head_works_too(client, url):
    """Link checkers -- Play's included -- probe with HEAD before they GET."""
    assert client.head(url).status_code == 200


def test_the_privacy_policy_names_what_the_app_actually_collects():
    """The policy and the database must agree.

    A policy that forgets the push token or claims patient data is stored is worse
    than no policy: Play checks it against the Data safety form, and a mismatch is
    treated as a false declaration rather than an oversight.
    """
    text = (STATIC_DIR / "maxfiylik.html").read_text(encoding="utf-8")
    for subject in ("Firebase Cloud Messaging", "pochta", "Parol", "Chaqiruv yozuvlari"):
        assert subject in text, f"maxfiylik.html da yo'q: {subject}"
    # The one claim the whole policy rests on.
    assert "Bemor haqidagi hech qanday ma'lumot yo'q" in text


def test_the_two_pages_point_at_each_other():
    """Play wants the deletion route reachable from the policy."""
    privacy = (STATIC_DIR / "maxfiylik.html").read_text(encoding="utf-8")
    deletion = (STATIC_DIR / "malumotlarni-ochirish.html").read_text(encoding="utf-8")
    assert "/malumotlarni-ochirish" in privacy
    assert "/maxfiylik" in deletion
