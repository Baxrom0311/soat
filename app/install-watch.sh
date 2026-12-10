#!/usr/bin/env bash
#
# Install the ward watch app over Wi-Fi, and optionally sign the watch in.
#
# Wear OS watches have no USB port, so everything goes over the network. The
# watch has to be on the same Wi-Fi as this computer, and the connection is
# forgotten whenever the watch reboots or leaves the network -- which is why
# this script reconnects rather than assuming a connection is still there.
#
#   ./app/install-watch.sh 192.168.1.42:5555
#   ./app/install-watch.sh 192.168.1.42:5555 --sign-in nurse@clinic.uz
#
# Pairing first, on Wear OS 4 and newer (once per watch, ever):
#   adb pair <ip>:<pairing-port>     # both shown on the watch
#
set -euo pipefail

# adb: $ADB berilgan bo'lsa o'sha; aks holda PATH'dagi; u ham bo'lmasa macOS'dagi
# Android Studio'ning standart joyi.
if [ -z "${ADB:-}" ]; then
  ADB="$(command -v adb || true)"
  [ -n "$ADB" ] || ADB="$HOME/Library/Android/sdk/platform-tools/adb"
fi
APK="${APK:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/build/outputs/apk/release/app-release.apk}"
HOST="${1:-}"

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
fail() { printf '\n\033[1;31mXATO: %s\033[0m\n' "$*" >&2; exit 1; }

[ -n "$HOST" ] || fail "soat manzilini bering, masalan: ./app/install-watch.sh 192.168.1.42:5555"
[ -x "$ADB" ]  || fail "adb topilmadi: $ADB"
[ -f "$APK" ]  || fail "APK topilmadi: $APK  (avval ./gradlew :app:assembleRelease)"

say "Soatga ulanmoqda: $HOST"
"$ADB" connect "$HOST" | sed 's/^/  /'
# `adb connect` prints "connected" and exits 0 even when the watch refused, so
# the device list is what actually says whether this worked.
"$ADB" devices | grep -q "^$HOST[[:space:]]*device$" \
  || fail "ulanmadi. Soatda: Sozlamalar > Dasturchi > Wi-Fi orqali debug YOQILGAN bo'lsinmi? Bir xil Wi-Fi da turibdimi?"

say "O'rnatilmoqda ($(du -h "$APK" | cut -f1))"
# -r keeps the existing data, so a watch that was already signed in stays signed
# in across the upgrade. A signature mismatch fails here rather than silently.
if ! "$ADB" -s "$HOST" install -r "$APK" 2>&1 | sed 's/^/  /' | grep -q Success; then
  fail "o'rnatilmadi. Avvalgi nusxa boshqa kalit bilan imzolangan bo'lsa:
  $ADB -s $HOST uninstall uz.boos.nursecall
  (diqqat: bu soatdagi kirishni ham o'chiradi)"
fi

# A different applicationId installs alongside the legacy watch app. Stop its
# polling service after successful installation so two apps cannot alert at once.
if "$ADB" -s "$HOST" shell pm path uz.soat.reminder | grep -q package:; then
  "$ADB" -s "$HOST" shell am force-stop uz.soat.reminder
  "$ADB" -s "$HOST" shell pm disable-user --user 0 uz.soat.reminder >/dev/null
  say "Eski soat ilovasi o‘chirib qo‘yildi; yangi ilovada telefon orqali yoki --sign-in bilan kiring"
fi

say "O'rnatildi"
"$ADB" -s "$HOST" shell dumpsys package uz.boos.nursecall \
  | grep -E "versionName|versionCode" | head -2 | sed 's/^/  /'

# Start the app so the monitoring service is running again. `install -r` kills
# the process and Android does not restart a sticky service after an update, so
# without this an updated watch stays silent until somebody opens the app. (The
# app also restarts itself on MY_PACKAGE_REPLACED; this covers a first install,
# where the app has never run and receives no broadcasts yet.) The service is not
# exported, so it is started through the launcher activity, which starts it.
start_app() {
  # `am start` exits 0 even when it could not start anything (it only prints
  # "Error: ..."), so the output is what has to be checked, not the exit code.
  local out
  out=$("$ADB" -s "$HOST" shell am start -n uz.boos.nursecall/uz.soat.reminder.MainActivity 2>&1) || true
  if [ -z "$out" ] || printf '%s' "$out" | grep -qiE 'error|exception'; then
    printf '%s\n' "$out" | sed 's/^/  /' >&2
    fail "ilovani ishga tushirib bo'lmadi — soatda NurseCall ilovasini qo'lda oching"
  fi
}
say "Ilova ishga tushirilmoqda (kuzatuv xizmati)"
start_app

if [ "${2:-}" = "--sign-in" ]; then
  EMAIL="${3:-}"
  [ -n "$EMAIL" ] || fail "--sign-in uchun email kerak"
  # Whatever happens below (including `fail`), the password does not outlive
  # this script's use of it.
  trap 'unset PASSWORD' EXIT
  read -rsp "  $EMAIL paroli: " PASSWORD; echo

  say "Serverdan token olinmoqda"
  # The password never appears on a command line (where `ps` would show it) and
  # the body is built by a JSON encoder, so a quote or backslash in the password
  # cannot break or alter the request: it goes python -> stdin -> curl.
  #
  # Inside `if`, so that a curl failure (no network, DNS, TLS) reaches the message
  # below instead of `set -e -o pipefail` ending the script silently.
  if RESPONSE=$(printf '%s' "$PASSWORD" \
      | NC_EMAIL="$EMAIL" python3 -c 'import json,os,sys; sys.stdout.write(json.dumps({"email": os.environ["NC_EMAIL"], "password": sys.stdin.read()}))' \
      | curl -sS --max-time 20 -X POST https://nurcecall.boos.uz/api/v1/auth/login \
          -H 'Content-Type: application/json' --data-binary @-); then
    unset PASSWORD
  else
    unset PASSWORD
    fail "server javob bermadi — tarmoqni tekshiring (curl xatosi yuqorida)"
  fi
  TOKEN=$(printf '%s' "$RESPONSE" | python3 -c 'import sys,json
try:
    print(json.load(sys.stdin).get("access_token", ""))
except Exception:
    print("")')
  [ -n "$TOKEN" ] || fail "kirib bo'lmadi — email yoki parol noto'g'ri"

  # The receiver is protected by the DUMP permission, so adb can send this and
  # no other app on the watch can.
  "$ADB" -s "$HOST" shell am broadcast \
    -a uz.soat.reminder.CONFIGURE -p uz.boos.nursecall --es token "$TOKEN" >/dev/null
  # The app is already running (started above); the token wakes its poll loop.
  say "Soat $EMAIL hisobi bilan kirdi"
  echo "  Chaqiruvni qabul qilganda tarixda shu hamshiraning ismi yoziladi."
fi

say "Tayyor"
echo "  Loglarni ko'rish:  $ADB -s $HOST logcat -s NurseCall:* AndroidRuntime:E"
echo "  Uzish:             $ADB disconnect $HOST"
