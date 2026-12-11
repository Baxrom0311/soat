"""Adds the account the login screen's debug 'Tezkor sinash' chip fills in.

Driving a Flutter text field through adb's IME is unreliable -- characters land
in whichever field the soft keyboard last focused -- so the phone test taps the
chip instead. That only helps if the stand actually has that account, which is
what this makes.
"""
import sys
sys.path.insert(0, "/srv/repo/server")

from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session

from app.core.config import DATABASE_URL
from app.core.security import hash_password
from app.enums import StaffRole
from app.models import Clinic, Staff

engine = create_engine(DATABASE_URL, future=True)
with Session(engine) as db:
    clinic = db.scalar(select(Clinic).where(Clinic.name == "Sinov klinikasi"))
    if clinic is None:
        raise SystemExit("Sinov klinikasi yo'q -- seed.py avval ishlasin")
    for email, pw, role, name in [
        ("nurse@example.com", "nurse123", StaffRole.NURSE, "Hamshira Sinov"),
        ("admin@example.com", "admin123", StaffRole.ADMIN, "Admin Sinov"),
    ]:
        s = db.scalar(select(Staff).where(Staff.email == email))
        if s is None:
            db.add(Staff(clinic_id=clinic.id, email=email,
                         password_hash=hash_password(pw), role=role, name=name))
            print("yaratildi", email)
        else:
            s.password_hash = hash_password(pw)
            s.clinic_id = clinic.id
            print("yangilandi", email)
    db.commit()
