#!/usr/bin/env bash
# ==============================================================================
# NurseCall Smartwatch (Galaxy Watch / Wear OS) Direct Installation Script
# (Google Akkaunt va Samsung Akkauntsiz to'g'ridan-to'g'ri o'rnatish)
#
#   ./tools/install-watch.sh 192.168.1.15:5555
#   ./tools/install-watch.sh 192.168.1.15:5555 --sign-in nurse@clinic.uz
#
# RELEASE APK yig'adi va o'rnatishni app/install-watch.sh ga topshiradi.
#
# Avval bu skript DEBUG APK yig'ib, `adb install -r` ni qurilma ko'rsatmasdan
# chaqirardi. Ikkalasi ham xato edi:
#   - debug imzo release imzodan farq qiladi: release o'rnatilgan soatga
#     ustidan o'rnatilmaydi, toza soatda esa telefon ilovasi bilan imzo mos
#     kelmagani uchun telefondan token uzatish ishlamaydi;
#   - bir nechta qurilma/emulyator ulangan bo'lsa adb qaysi biriga
#     o'rnatishni bilmasdi (yoki noto'g'risiga o'rnatardi).
# Endi manzil majburiy va har bir adb buyrug'i `-s <manzil>` bilan ketadi.
# ==============================================================================

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "NurseCall Smartwatch APK o'rnatish vositasi"
echo "------------------------------------------------"

WATCH_ADDR="${1:-}"
if [ -z "$WATCH_ADDR" ]; then
    read -r -p "Soatning Wireless ADB IP va Portini kiriting (masalan: 192.168.1.15:5555): " WATCH_ADDR
fi
if [ -z "$WATCH_ADDR" ]; then
    echo "XATO: soat manzili kerak (masalan 192.168.1.15:5555)." >&2
    exit 1
fi
[ "$#" -gt 0 ] && shift

if [ ! -f "$ROOT/mobile-flutter/android/keystore.properties" ]; then
    echo "XATO: release imzo sozlanmagan ($ROOT/mobile-flutter/android/keystore.properties topilmadi)." >&2
    echo "      Soat ilovasi telefon ilovasi bilan BIR XIL kalit bilan imzolanishi shart." >&2
    exit 1
fi

echo "APK fayli yig'ilmoqda (assembleRelease)..."
(cd "$ROOT" && ./gradlew :app:assembleRelease --console=plain)

exec "$ROOT/app/install-watch.sh" "$WATCH_ADDR" "$@"
