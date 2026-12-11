"""Who actually causes the 409 on production's duplicate room.

The dashboard trims the name before sending it (RoomsTab.tsx:34) and the
duplicate check predates this round's work (it is in HEAD). So the question is
whether the new validator is what blocks the edit, or whether the edit was
already blocked. Payload 2 is byte-for-byte what the dashboard sends, and it
reaches the duplicate check identically with or without normalization.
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
            return e.code, raw[:200]


def msg(p):
    if isinstance(p, dict):
        d = p.get("detail", p)
        if isinstance(d, list) and d:
            return d[0].get("msg", str(d[0]))
        return str(d)[:120]
    return str(p)[:120]


_, t = call("POST", "/auth/login", body={
    "email": "admin@toqnashuv.uz", "password": "Sinov-parol-123"})
T = t["access_token"]
_, rooms = call("GET", "/rooms", T)
spaced = [r for r in rooms if r["room_number"] != r["room_number"].strip()][0]
rid = spaced["id"]
print(f"Tahrirlanadigan xona: id={rid} [{spaced['room_number']}]\n")

print("### A. Dashboard aynan nima yuboradi (trim qilingan) -- validatorga bog'liq emas")
code, body = call("PATCH", f"/rooms/{rid}", T, {"room_number": "314-xona", "floor": 3})
print(f"    {{'room_number': '314-xona', 'floor': 3}}  ->  HTTP {code}  {msg(body)}")
print("    Bu yo'l yangi validatorni chetlab o'tadi: nom allaqachon tozalangan,")
print("    ya'ni to'g'ridan-to'g'ri dublikat tekshiruviga tushadi. Demak bu")
print("    xato PRODUCTIONDA HOZIR HAM yuz beradi.\n")

print("### B. Faqat qavatni o'zgartirish (room_number yuborilmasa)")
code, body = call("PATCH", f"/rooms/{rid}", T, {"floor": 4})
print(f"    {{'floor': 4}}  ->  HTTP {code}  "
      f"{'[' + body['room_number'] + '] floor=' + str(body['floor']) if code == 200 else msg(body)}")

print("\n### C. Chiqish yo'li: boshqa nomga o'zgartirish ishlaydimi")
code, body = call("PATCH", f"/rooms/{rid}", T, {"room_number": "314-A xona", "floor": 3})
print(f"    '314-A xona'  ->  HTTP {code}  "
      f"{'[' + body['room_number'] + ']' if code == 200 else msg(body)}")

print("\n### D. Keyin xonalar")
_, rooms2 = call("GET", "/rooms", T)
for r in sorted(rooms2, key=lambda x: x["id"]):
    if r["id"] in (rid, spaced["id"]) or "314" in r["room_number"]:
        print(f"    id={r['id']}  [{r['room_number']}]  floor={r['floor']}")
