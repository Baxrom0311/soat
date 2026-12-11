"""Exercises the room-number rules against the running API.

Clinic 2 in this scratch DB is a copy of production's clinic 4: two live rooms
called "314-xona " and "314-xona". The question a deploy has to answer is what
happens when somebody saves the first one.
"""
import json
import urllib.error
import urllib.request

B = "http://127.0.0.1:8000/api/v1"


def call(method, path, token=None, body=None):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(B + path, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", "Bearer " + token)
    try:
        with urllib.request.urlopen(req, timeout=20) as r:
            raw = r.read().decode()
            return r.status, (json.loads(raw) if raw else None)
    except urllib.error.HTTPError as e:
        raw = e.read().decode()
        try:
            return e.code, json.loads(raw)
        except Exception:
            return e.code, raw[:300]


def detail(payload):
    if isinstance(payload, dict):
        d = payload.get("detail", payload)
        if isinstance(d, list) and d:
            return d[0].get("msg", str(d[0]))
        return str(d)[:160]
    return str(payload)[:160]


_, tok = call("POST", "/auth/login", body={
    "email": "admin@toqnashuv.uz", "password": "Sinov-parol-123"})
T = tok["access_token"]

print("### 1. Xonalar (production clinic 4 nusxasi)")
_, rooms = call("GET", "/rooms", T)
for r in rooms:
    n = r["room_number"]
    print(f"    id={r['id']}  [{n}]  len={len(n)}  floor={r.get('floor')}")
spaced = [r for r in rooms if r["room_number"] != r["room_number"].strip()]
print(f"    -> bo'shliqli xona: {len(spaced)} ta")

print()
print("### 2. TO'QNASHUV: bo'shliqli xonani o'z nomi bilan saqlash")
rid = spaced[0]["id"]
code, body = call("PATCH", f"/rooms/{rid}", T, {"room_number": "314-xona "})
print(f"    PATCH /rooms/{rid}  room_number='314-xona '")
print(f"    HTTP {code}  {detail(body)}")

print()
print("### 3. Cheklovlar")
cases = [
    ("17 belgi",            {"room_number": "12345678901234567", "floor": 1}, 422),
    ("roppa-rosa 16 belgi", {"room_number": "1234567890123456", "floor": 1}, 201),
    ("ichki qo'sh bo'shliq", {"room_number": "  305    xona  ", "floor": 3}, 201),
    ("bo'sh satr",          {"room_number": "", "floor": 1}, 422),
    ("faqat bo'shliq",      {"room_number": "   ", "floor": 1}, 422),
]
for label, body, want in cases:
    code, resp = call("POST", "/rooms", T, body)
    ok = "OK " if code == want else "XATO"
    extra = ""
    if code == 201 and isinstance(resp, dict):
        n = resp["room_number"]
        extra = f"  -> saqlangan [{n}] len={len(n)}"
    elif code != want:
        extra = "  " + detail(resp)
    print(f"    [{ok}] {label:22s} HTTP {code} (kutilgan {want}){extra}")

print()
print("### 4. Tasdiqlash: baza nima ko'rsatadi")
_, rooms2 = call("GET", "/rooms", T)
for r in sorted(rooms2, key=lambda x: x["id"]):
    n = r["room_number"]
    print(f"    id={r['id']}  [{n}]  len={len(n)}")
