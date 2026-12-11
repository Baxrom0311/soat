"""Seeds the scratch DB with what the test plan asks for.

Two clinics on purpose:

  * "Sinov klinikasi" -- the rooms the manual test plan names (101, 314-xona,
    306- xona), so the watch screens can be checked against real names rather
    than tidy ones.
  * "To'qnashuv sinovi" -- a byte-for-byte copy of what production's clinic 4
    actually holds: two live rooms, "314-xona " (trailing space) and
    "314-xona", each with calls against it. Written through the ORM, which is
    how they got there in the first place: the new validator lives in the
    pydantic schema, so it guards the API and not a direct insert. That is the
    point -- this reproduces the state a deploy would have to survive.
"""
import sys
from datetime import datetime, timedelta, timezone

sys.path.insert(0, "/srv/repo/server")

from sqlalchemy import create_engine, delete, select
from sqlalchemy.orm import Session

from app.core.config import DATABASE_URL
from app.core.security import hash_password
from app.enums import CallStatus, StaffRole, SubscriptionStatus
from app.models import Button, Call, Clinic, Room, Staff

now = datetime.now(timezone.utc)
engine = create_engine(DATABASE_URL, future=True)


def clinic_named(db, name):
    c = db.scalar(select(Clinic).where(Clinic.name == name))
    if c is None:
        c = Clinic(
            name=name,
            subscription_status=SubscriptionStatus.ACTIVE,
            billing_period_months=1,
            paid_until=now + timedelta(days=40),
            enforcement_enabled=True,
        )
        db.add(c)
        db.flush()
    return c


def staff(db, clinic, email, role, name):
    if db.scalar(select(Staff).where(Staff.email == email)) is None:
        db.add(Staff(
            clinic_id=clinic.id, email=email,
            password_hash=hash_password("Sinov-parol-123"),
            role=role, name=name,
        ))


def room(db, clinic, number, floor, with_button=True):
    r = db.scalar(select(Room).where(
        Room.clinic_id == clinic.id, Room.room_number == number))
    if r is None:
        r = Room(clinic_id=clinic.id, room_number=number, floor=floor)
        db.add(r)
        db.flush()
    if with_button and db.scalar(select(Button).where(Button.room_id == r.id)) is None:
        db.add(Button(clinic_id=clinic.id, room_id=r.id, ev1527_code=100000 + r.id))
    return r


with Session(engine) as db:
    main = clinic_named(db, "Sinov klinikasi")
    staff(db, main, "admin@sinov.uz", StaffRole.ADMIN, "Admin Adminov")
    staff(db, main, "hamshira@sinov.uz", StaffRole.NURSE, "Hamshira Hamshirayeva")

    rooms = {}
    for number, floor in [
        ("101", 1),            # plain: must still render as "Xona 101"
        ("314-xona", 3),        # already says xona: must NOT become "Xona 314-xona"
        ("306- xona", 3),       # 9 chars with an inner space: the font ladder
        ("7", 1),
        ("212", 2),
    ]:
        rooms[number] = room(db, main, number, floor)

    db.execute(delete(Call).where(Call.clinic_id == main.id))
    # One call per waiting-colour step, so all three can be seen at once.
    for number, age in [("306- xona", 5), ("314-xona", 200), ("101", 800)]:
        r = rooms[number]
        db.add(Call(
            clinic_id=main.id, room_id=r.id, room_number=r.room_number,
            floor=r.floor, status=CallStatus.ACTIVE,
            created_at=now - timedelta(seconds=age),
            press_id=f"seed-{number}-{int(now.timestamp())}",
        ))

    # --- production's clinic 4, reproduced ---
    clash = clinic_named(db, "To'qnashuv sinovi")
    staff(db, clash, "admin@toqnashuv.uz", StaffRole.ADMIN, "Admin Toqnashuvov")
    staff(db, clash, "hamshira@toqnashuv.uz", StaffRole.NURSE, "Hamshira Toqnashuvova")
    spaced = room(db, clash, "314-xona ", 3)   # production room id 7, 19 calls
    plain = room(db, clash, "314-xona", 3)     # production room id 25, 41 calls
    db.execute(delete(Call).where(Call.clinic_id == clash.id))
    for r, n in [(spaced, 2), (plain, 3)]:
        for i in range(n):
            db.add(Call(
                clinic_id=clash.id, room_id=r.id, room_number=r.room_number,
                floor=r.floor, status=CallStatus.EXPIRED,
                created_at=now - timedelta(hours=i + 1),
                press_id=f"clash-{r.id}-{i}",
            ))
    db.commit()
    print(f"main clinic_id={main.id} rooms={len(rooms)} calls=3")
    print(f"clash clinic_id={clash.id} spaced_room_id={spaced.id} plain_room_id={plain.id}")
