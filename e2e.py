import json, time, urllib.request
B = "http://127.0.0.1:8000/api/v1"
DEV, KEY = "sinov-esp32-01", "sinov-device-key-123456"

def c(m, p, t=None, b=None, hdr=None):
    d = json.dumps(b).encode() if b is not None else None
    r = urllib.request.Request(B + p, data=d, method=m)
    r.add_header("Content-Type", "application/json")
    if t: r.add_header("Authorization", "Bearer " + t)
    for k, v in (hdr or {}).items(): r.add_header(k, v)
    with urllib.request.urlopen(r, timeout=20) as x:
        raw = x.read().decode()
        return x.status, (json.loads(raw) if raw else None)

T = c("POST", "/auth/login", b={"email":"hamshira@sinov.uz","password":"Sinov-parol-123"})[1]["access_token"]
_, act = c("GET", "/calls/active", T)
for x in act:
    c("POST", "/calls/%d/ack" % x["call_id"], T, {})
print("tozalandi, faol:", len(c("GET", "/calls/active", T)[1]))
time.sleep(1)
s, r = c("POST", "/calls", b={"ev1527_code": 100002, "device_id": DEV,
                              "press_id": "e2e-%d" % int(time.time())},
         hdr={"X-Device-Key": KEY})
print("TUGMA BOSILDI -> HTTP %s  %s" % (s, r))
