"""Login business logic. Self-serve registration is gone: clinics and their admin
accounts are provisioned by the superadmin via /api/v1/admin."""

from sqlalchemy.orm import Session

from app.core.config import (
    LOGIN_ACCOUNT_MAX_FAILURES,
    LOGIN_ACCOUNT_WINDOW_SECONDS,
    LOGIN_IP_RATE_LIMIT_MAX,
    LOGIN_IP_RATE_LIMIT_WINDOW_SECONDS,
)
from app.core.deps import CurrentUser
from app.core.errors import Forbidden, RateLimited, Unauthorized
from app.core.rate_limit import SlidingWindowLimiter
from app.core.security import create_access_token, hash_password, validate_new_password, verify_password
from app.enums import SubscriptionStatus
from app.repositories import clinic_repo, staff_repo
from app.schemas.auth import LoginOut
from app.services.session_service import revoke_staff_sessions

# Verified against a real bcrypt hash even when the email is unknown, so response
# timing can't be used to enumerate which emails have accounts.
_DUMMY_HASH = hash_password("timing-equalizer-not-a-real-password")

# Brute-force protection for login. Keyed by ip+email so one attacker can't lock a
# victim out from a single address.
LOGIN_MAX_ATTEMPTS = 5
LOGIN_WINDOW_SECONDS = 60
_login_limiter = SlidingWindowLimiter(max_events=LOGIN_MAX_ATTEMPTS, window_seconds=LOGIN_WINDOW_SECONDS)

# The ip+email key above is not enough on its own, in either direction (see the
# LOGIN_* notes in core.config):
#   - per address, every attempt: one address walking through many emails never repeated
#     a key, so it was never limited at all, and each attempt is a full bcrypt;
#   - per account, failures only: many addresses each got a fresh budget against the
#     same account. Counting failures only means signing in correctly never contributes,
#     so the cost of this cap is that somebody who knows an email can hold that one
#     account's LOGIN shut for the window -- sessions already open are untouched, and
#     alerting does not depend on logging in again.
_login_ip_limiter = SlidingWindowLimiter(
    max_events=LOGIN_IP_RATE_LIMIT_MAX, window_seconds=LOGIN_IP_RATE_LIMIT_WINDOW_SECONDS
)
_login_account_limiter = SlidingWindowLimiter(
    max_events=LOGIN_ACCOUNT_MAX_FAILURES, window_seconds=LOGIN_ACCOUNT_WINDOW_SECONDS
)

_TOO_MANY = "Too many login attempts, try again later"


def _check_login_rate(client_ip: str, email: str) -> None:
    """All three run BEFORE the password hash: a refused attempt must cost nothing."""
    if not _login_ip_limiter.check(client_ip):
        raise RateLimited(_TOO_MANY)
    if _login_account_limiter.is_limited(email.strip().lower()):
        raise RateLimited(_TOO_MANY)
    key = f"{client_ip}:{email.lower()}"
    if not _login_limiter.check(key):
        raise RateLimited(_TOO_MANY)


def login(db: Session, *, email: str, password: str, client_ip: str = "unknown") -> LoginOut:
    _check_login_rate(client_ip, email)

    staff = staff_repo.get_by_email(db, email)
    password_ok = verify_password(password, staff.password_hash if staff else _DUMMY_HASH)
    if staff is None or not password_ok:
        # Recorded for unknown emails too, so the limiter answers the same way whether
        # or not the account exists.
        _login_account_limiter.check(email.strip().lower())
        raise Unauthorized("Invalid email or password")

    # Suspended clinics can't log in at all; superadmin (clinic_id NULL) is never blocked.
    if staff.clinic_id is not None:
        clinic = clinic_repo.get(db, staff.clinic_id)
        if clinic is not None and clinic.subscription_status == SubscriptionStatus.SUSPENDED:
            raise Forbidden("subscription_suspended")

    token = create_access_token(
        staff_id=staff.id,
        clinic_id=staff.clinic_id,
        role=staff.role.value,
        email=staff.email,
        name=staff.name,
        session_version=staff.session_version,
    )
    return LoginOut(access_token=token, role=staff.role, name=staff.name, clinic_id=staff.clinic_id)


def refresh(db: Session, *, user: CurrentUser) -> LoginOut:
    """Reissues a fresh-expiry token for an already-authenticated user. Called
    periodically by the mobile app so a nurse's session (and the copy it relays
    to her paired watch over the Wearable Data Layer) never silently expires as
    long as she opens the phone app at least once within JWT_EXPIRE_MINUTES."""
    if user.clinic_id is not None:
        clinic = clinic_repo.get(db, user.clinic_id)
        if clinic is None or clinic.subscription_status == SubscriptionStatus.SUSPENDED:
            raise Forbidden("subscription_suspended")

    token = create_access_token(
        staff_id=user.staff_id,
        clinic_id=user.clinic_id,
        role=user.role,
        email=user.email,
        name=user.name,
        session_version=user.session_version,
    )
    return LoginOut(access_token=token, role=user.role, name=user.name, clinic_id=user.clinic_id)


def change_own_password(db: Session, *, staff_id: int, current_password: str, new_password: str) -> None:
    staff = staff_repo.get_by_id(db, staff_id)
    if staff is None or not verify_password(current_password, staff.password_hash):
        raise Unauthorized("Current password is incorrect")
    validate_new_password(new_password)
    staff.password_hash = hash_password(new_password)
    revoke_staff_sessions(db, staff.id)
    db.commit()
