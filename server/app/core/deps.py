"""FastAPI dependencies: DB session, current-user extraction, role guards."""

import jwt
from fastapi import Depends, HTTPException, Request, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from app.core import billing
from app.core.config import MOBILE_APP_MIN_VERSION, UPDATE_BLOCK_EXEMPT_CLINICS
from app.core.security import decode_token
from app.database import SessionLocal
from app.enums import StaffRole
from app.repositories import clinic_repo, staff_repo

bearer_scheme = HTTPBearer(auto_error=False)


def get_db():
    db: Session = SessionLocal()
    try:
        yield db
    finally:
        db.close()


class CurrentUser:
    def __init__(
        self, staff_id: int, clinic_id: int | None, role: str, email: str, name: str, session_version: int = 0
    ):
        self.staff_id = staff_id
        self.clinic_id = clinic_id
        self.role = role
        self.email = email
        self.name = name
        self.session_version = session_version


def _user_from_payload(payload: dict) -> CurrentUser:
    try:
        role = StaffRole(payload["role"]).value
        staff_id = int(payload["sub"])
        session_version = int(payload.get("ver", 0))
    except (KeyError, ValueError, TypeError):
        raise HTTPException(status_code=401, detail="invalid token") from None
    return CurrentUser(
        staff_id=staff_id,
        clinic_id=payload.get("clinic_id"),  # null for superadmin tokens
        role=role,
        email=payload.get("email", ""),
        name=payload.get("name", ""),
        session_version=session_version,
    )


def revalidate_against_db(db: Session, user: CurrentUser) -> CurrentUser:
    """Re-derives identity and authority from the staff row instead of trusting the
    token's claims.

    A JWT is a bearer credential good for its whole lifetime (a year, for the watch),
    and /auth/refresh reissues one from the presented token. Without this read, deleting
    a staff account did NOT end its access: the holder could keep calling refresh
    forever, reading calls and acknowledging real patient alerts -- so a genuine call
    would be marked handled and disappear from the nurses' board. Demotion had the same
    hole: role travelled in the claims, so an ex-admin kept admin powers (including
    minting device credentials) until the token happened to expire.

    Costs one indexed primary-key SELECT per request, on top of the clinic read the
    clinic-scoped dependencies already do.
    """
    staff = staff_repo.get_by_id(db, user.staff_id)
    if staff is None or staff.session_version != user.session_version:
        raise HTTPException(status_code=401, detail="Account no longer exists")
    return CurrentUser(
        staff_id=staff.id,
        clinic_id=staff.clinic_id,
        role=staff.role.value,
        email=staff.email,
        name=staff.name,
        session_version=staff.session_version,
    )


def get_current_user(
    creds: HTTPAuthorizationCredentials | None = Depends(bearer_scheme),
    db: Session = Depends(get_db),
) -> CurrentUser:
    if creds is None or not creds.credentials:
        raise HTTPException(status_code=401, detail="Missing bearer token")
    try:
        payload = decode_token(creds.credentials)
    except jwt.PyJWTError:
        raise HTTPException(status_code=401, detail="Invalid or expired token") from None
    return revalidate_against_db(db, _user_from_payload(payload))


def _resolve_clinic(user: CurrentUser, db: Session):
    """Shared by the gated and ungated variants: rejects superadmin tokens (no clinic to
    act on) and reads the clinic fresh per request, so a superadmin flipping a switch
    takes effect on the clinic's very next request."""
    if user.clinic_id is None:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Clinic account required")
    clinic = clinic_repo.get(db, user.clinic_id)
    if clinic is None:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Clinic not found")
    return clinic


def get_clinic_user_ungated(
    user: CurrentUser = Depends(get_current_user), db: Session = Depends(get_db)
) -> CurrentUser:
    """Clinic member, WITHOUT the billing gate. Deliberately exempt, for two kinds of
    route only:

      1. Patient-safety alerting -- listing active calls, acknowledging one, and
         registering the push token that delivers them. An unpaid invoice must never be
         able to turn into a patient pressing a button and nobody coming; the money
         pressure belongs on clinic MANAGEMENT (see get_clinic_user), not on the alarm
         path. Note that call ingestion and heartbeat never reach any of these
         dependencies at all -- they authenticate with a device key.
      2. Reading the clinic's own billing state, so a blocked clinic can still see WHY
         it is blocked and how to pay. Gating that would leave the clinic locked out of
         the very screen that gets it unlocked.

    Everything else must use the gated variant. New routes get the gated one by default
    and only move here with a reason that fits one of the two cases above.
    """
    _resolve_clinic(user, db)
    return user


MOBILE_CLIENT_ID = "mobile-flutter"


def enforce_min_app_version(request: Request, clinic_id: int) -> None:
    """Refuse a phone build older than the server will support.

    Deliberately narrow. It fires only for a client that names itself
    MOBILE_CLIENT_ID and states a version we can read as an integer; anything
    else -- the watch, the Win7 desktop, the Flutter desk builds, and every
    phone build older than the one that started sending these headers -- is
    left alone. A header we cannot parse is treated as absent rather than as
    an offence: the alternative is 500s, or blocking a client over a typo.

    Where this is CALLED from matters more than what it does. It hangs off
    get_clinic_user, never get_clinic_user_ungated, so the alerting path --
    listing active calls, acknowledging one, registering the push token -- is
    exempt for the same reason it is exempt from the billing gate: a patient
    pressing a button and nobody coming must never be the consequence of an
    administrative state. Login and meta/version are exempt too, by having no
    clinic dependency at all; a nurse who cannot sign in cannot be told why,
    and a client that cannot read meta/version cannot learn what to do.
    """
    if request.headers.get("X-Client") != MOBILE_CLIENT_ID:
        return
    raw = request.headers.get("X-App-Version")
    if raw is None:
        return
    try:
        version = int(raw)
    except ValueError:
        return
    if version >= MOBILE_APP_MIN_VERSION:
        return
    # The escape hatch for a handset that genuinely cannot take the update.
    # Server-side on purpose, so a nurse cannot wave it away from the phone.
    if clinic_id in UPDATE_BLOCK_EXEMPT_CLINICS:
        return
    raise HTTPException(status_code=426, detail="update_required")


def get_clinic_user(
    request: Request,
    user: CurrentUser = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> CurrentUser:
    """Clinic member WITH the billing gate -- the default for clinic-scoped routes.

    Blocked == manually suspended OR payment overdue past the grace window. Returns the
    same 402 + detail as before so the dashboard's existing suspended-screen handling
    still fires.

    Also where the app-version gate lives; see enforce_min_app_version for why here
    and not in the ungated variant.
    """
    clinic = _resolve_clinic(user, db)
    if billing.is_blocked(clinic):
        raise HTTPException(status_code=status.HTTP_402_PAYMENT_REQUIRED, detail="subscription_suspended")
    enforce_min_app_version(request, clinic.id)
    return user


def _require_admin_role(user: CurrentUser) -> CurrentUser:
    if user.role != StaffRole.ADMIN.value:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Admin role required")
    return user


def require_admin(user: CurrentUser = Depends(get_clinic_user)) -> CurrentUser:
    return _require_admin_role(user)


def require_admin_ungated(user: CurrentUser = Depends(get_clinic_user_ungated)) -> CurrentUser:
    """Clinic admin without the billing gate -- only for the clinic's own billing/payment
    screen, which has to stay reachable precisely when the clinic is blocked."""
    return _require_admin_role(user)


def require_superadmin(user: CurrentUser = Depends(get_current_user)) -> CurrentUser:
    if user.role != StaffRole.SUPERADMIN.value:
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Superadmin role required")
    return user


def get_current_user_ws(token: str | None, db: Session | None = None) -> CurrentUser | None:
    """Same as get_current_user but for the WS handshake, which is not a normal request
    and so cannot use Depends. Pass `db` to get the same staff revalidation the REST
    path does -- without it a deleted account could still hold an open call stream."""
    if not token:
        return None
    try:
        payload = decode_token(token)
    except jwt.PyJWTError:
        return None
    try:
        user = _user_from_payload(payload)
        if db is None:
            return user
        return revalidate_against_db(db, user)
    except HTTPException:
        return None
