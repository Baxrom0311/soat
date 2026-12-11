import json, urllib.request
B = "http://127.0.0.1:8000/api/v1"

def call(m, p, t=None, b=None):
    d = json.dumps(b).encode() if b is not None else None
    r = urllib.request.Request(B + p, data=d, method=m)
    r.add_header("Content-Type", "application/json")
    if t:
        r.add_header("Authorization", "Bearer " + t)
    with urllib.request.urlopen(r, timeout=20) as x:
        raw = x.read().decode()
        return x.status, (json.loads(raw) if raw else None)

_, tok = call("POST", "/auth/login",
              b={"email": "hamshira@sinov.uz", "password": "Sinov-parol-123"})
T = tok["access_token"]
_, calls = call("GET", "/calls/active", T)
print("faol:", [(c["call_id"], c["room_number"]) for c in calls])
for c in calls:
    if "306" not in c["room_number"]:
        cid = c["call_id"]
        s, _ = call("POST", "/calls/%d/ack" % cid, T, {})
        print("  ack %s -> HTTP %d" % (c["room_number"], s))
_, left = call("GET", "/calls/active", T)
print("qolgan:", [(c["call_id"], c["room_number"]) for c in left])
