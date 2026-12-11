"""Presses the 433MHz button the way the ESP32 actually does it.

Creates one receiver for the test clinic, then POSTs /api/v1/calls exactly as
the firmware would: ev1527_code of a seeded button, device_id in the body, the
key in X-Device-Key, and a press_id so the retry queue is idempotent. The
second POST reuses the press_id on purpose -- that is the firmware re-sending
after a lost reply, and it must fold into the same call rather than ring twice.
"""
import json, sys, urllib.error, urllib.request
sys.path.insert(0, "/srv/repo/server")

from sqlalchemy import create_engine, select
from sqlalchemy.orm import Session
from app.core.config import DATABASE_URL
from app.core.security import hash_password
from app.models import Button, Clinic, Device, Room

B = "http://127.0.0.1:8000/api/v1"
DEV, KEY = "sinov-esp32-01", "sinov-device-key-123456"

engine = create_engine(DATABASE_URL, future=True)
with Session(engine) as db:
    clinic = db.scalar(select(Clinic).where(Clinic.name == "Sinov klinikasi"))
    d = db.scalar(select(Device).where(Device.device_id == DEV))
    if d is None:
        db.add(Device(clinic_id=clinic.id, device_id=DEV,
                      device_api_key_hash=hash_password(KEY), floor=3))
        db.commit()
        print("qurilma yaratildi:", DEV)
    room = db.scalar(select(Room).where(Room.clinic_id == clinic.id,
                                        Room.room_number == "314-xona"))
    btn = db.scalar(select(Button).where(Button.room_id == room.id))
    code = btn.ev1527_code
    print("tugma: xona=%s ev1527=%s" % (room.room_number, code))


def press(press_id):
    body = json.dumps({"ev1527_code": code, "device_id": DEV,
                       "press_id": press_id}).encode()
    r = urllib.request.Request(B + "/calls", data=body, method="POST")
    r.add_header("Content-Type", "application/json")
    r.add_header("X-Device-Key", KEY)
    try:
        with urllib.request.urlopen(r, timeout=20) as x:
            return x.status, json.loads(x.read().decode())
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode()[:200]


s1, r1 = press("sinov-press-0001")
print("1-bosish : HTTP %s  %s" % (s1, r1))
s2, r2 = press("sinov-press-0001")
print("qayta yub: HTTP %s  %s" % (s2, r2))
