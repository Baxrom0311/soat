set -u
B=http://127.0.0.1:8010/api/v1
j() { python3 -c 'import sys,json;d=json.load(sys.stdin);print(json.dumps(d,ensure_ascii=False))' 2>/dev/null; }

TOK=$(curl -sS -X POST $B/auth/login -H 'Content-Type: application/json' \
  -d '{"email":"admin@toqnashuv.uz","password":"Sinov-parol-123"}' \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])')
A="Authorization: Bearer $TOK"
echo "### 1. Klinikadagi xonalar (production clinic 4 ning nusxasi)"
curl -sS $B/rooms -H "$A" | python3 -c '
import sys,json
for r in json.load(sys.stdin):
    print(f"  id={r[\"id\"]} [{r[\"room_number\"]}] len={len(r[\"room_number\"])} floor={r.get(\"floor\")}")'

SPACED=$(curl -sS $B/rooms -H "$A" | python3 -c '
import sys,json
print([r["id"] for r in json.load(sys.stdin) if r["room_number"].endswith(" ")][0])')
echo
echo "### 2. TO'QNASHUV: \"314-xona \" xonasini o'z nomi bilan saqlashga urinish (room_id=$SPACED)"
echo "    (yangi validator uni \"314-xona\" ga normallashtiradi -> allaqachon bor)"
curl -sS -o $S_OUT -w "    HTTP %{http_code}\n" -X PATCH $B/rooms/$SPACED -H "$A" \
  -H 'Content-Type: application/json' -d '{"room_number":"314-xona "}' -D /dev/null 2>/dev/null \
  || true
printf '    javob: '; curl -sS -X PATCH $B/rooms/$SPACED -H "$A" -H 'Content-Type: application/json' \
  -d '{"room_number":"314-xona "}' | head -c 300; echo
echo
echo "### 3. 16 belgidan uzun nom (17 belgi) -- kutilgan: 422"
printf '    HTTP '; curl -sS -o /tmp/o -w '%{http_code}\n' -X POST $B/rooms -H "$A" \
  -H 'Content-Type: application/json' -d '{"room_number":"12345678901234567","floor":1}'
printf '    javob: '; head -c 250 /tmp/o; echo
echo
echo "### 4. Ichki qo'shaloq bo'shliq -- kutilgan: 201 va nom siqilgan"
printf '    HTTP '; curl -sS -o /tmp/o2 -w '%{http_code}\n' -X POST $B/rooms -H "$A" \
  -H 'Content-Type: application/json' -d '{"room_number":"  305    xona  ","floor":3}'
printf '    saqlangan: '; python3 -c '
import json
d=json.load(open("/tmp/o2"))
print(f"[{d.get(\"room_number\")}] len={len(d.get(\"room_number\",\"\"))}")' 2>/dev/null || head -c 250 /tmp/o2; echo
echo
echo "### 5. Roppa-rosa 16 belgi -- kutilgan: 201"
printf '    HTTP '; curl -sS -o /tmp/o3 -w '%{http_code}\n' -X POST $B/rooms -H "$A" \
  -H 'Content-Type: application/json' -d '{"room_number":"1234567890123456","floor":1}'
echo
echo "### 6. Bo'sh / faqat bo'shliq nom -- kutilgan: 422"
for v in '""' '"   "'; do
  printf "    %-8s HTTP " "$v"
  curl -sS -o /dev/null -w '%{http_code}\n' -X POST $B/rooms -H "$A" \
    -H 'Content-Type: application/json' -d "{\"room_number\":$v,\"floor\":1}"
done
