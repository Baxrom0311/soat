#!/usr/bin/env bash
# Signs an unsigned release artifact (.aab or .apk) with the upload key.
#
# Why this exists as a separate step: heavy Gradle builds run on the build
# machine, but the upload key lives on exactly one machine and stays there.
# Without keystore.properties the Gradle release build leaves the artifact
# unsigned (see app/build.gradle.kts), and this script puts the signature on
# afterwards, wherever the key actually is.
#
#   ./android/sign-release.sh path/to/app-release.aab [output.aab]
#
# Google Play wants the bundle signed with the plain JAR signature (jarsigner).
# apksigner cannot sign an .aab at all -- it will refuse with a confusing error
# about the APK's central directory, which is worth knowing before an hour
# disappears into it.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
props="$here/keystore.properties"
input="${1-}"
output="${2:-}"
[ -n "$input" ] || { echo "Ishlatilishi: $0 <fayl.aab|fayl.apk> [chiqish fayli]" >&2; exit 1; }

[ -f "$props" ] || { echo "Xato: $props topilmadi -- kalit bu mashinada emas." >&2; exit 1; }
[ -f "$input" ] || { echo "Xato: $input topilmadi." >&2; exit 1; }

# Read without echoing: these four lines are the signing secret.
store_file=$(grep -E '^storeFile=' "$props" | cut -d= -f2-)
store_pass=$(grep -E '^storePassword=' "$props" | cut -d= -f2-)
key_alias=$(grep -E '^keyAlias=' "$props" | cut -d= -f2-)
key_pass=$(grep -E '^keyPassword=' "$props" | cut -d= -f2-)
case "$store_file" in
  /*) keystore="$store_file" ;;
   *) keystore="$here/$store_file" ;;
esac
[ -f "$keystore" ] || { echo "Xato: kalit fayli topilmadi: $keystore" >&2; exit 1; }

# Refuse an artifact that is already signed. This is not pedantry: a download of
# a fresh build can fail while the stale, already-signed file from the previous
# round is still sitting at the destination, and signing it again succeeds and
# verifies -- so every check downstream passes and the wrong bundle goes to Play.
# That happened once; this is the guard.
# grep -c, not grep -q: with `set -o pipefail` above, grep -q closes the pipe as
# soon as it matches, unzip dies of SIGPIPE, and the pipeline reports failure --
# so the condition reads false exactly when a signature WAS found. The guard then
# silently does nothing, which is the one thing a guard must not do.
signatures=$(unzip -l "$input" 2>/dev/null | grep -ciE "META-INF/[^/]+\.(RSA|DSA|EC)$" || true)
if [ "${signatures:-0}" -gt 0 ]; then
  if [ "${FORCE_RESIGN:-}" = "1" ]; then
    echo "Ogohlantirish: fayl allaqachon imzolangan, FORCE_RESIGN=1 bo'lgani uchun davom etilmoqda." >&2
  else
    echo "Xato: $input allaqachon imzolangan." >&2
    echo "Yangi build yuklab olinmagan bo'lishi mumkin. Tekshiring, so'ng qaytadan urinib ko'ring" >&2
    echo "(ataylab bo'lsa: FORCE_RESIGN=1 $0 ...)." >&2
    exit 1
  fi
fi

if [ -n "$output" ]; then
  cp "$input" "$output"
  target="$output"
else
  target="$input"
fi

# -sigalg/-digestalg pinned: jarsigner's own defaults have shifted between JDKs,
# and Play rejects SHA-1 outright.
jarsigner \
  -keystore "$keystore" \
  -storepass "$store_pass" \
  -keypass "$key_pass" \
  -sigalg SHA256withRSA \
  -digestalg SHA-256 \
  "$target" "$key_alias" > /dev/null

echo "Imzolandi: $target"
# Verification is the point of the exercise: an artifact that says it is signed
# but is not gets as far as the Play Console before anybody finds out.
jarsigner -verify "$target" | tail -2
unzip -p "$target" base/manifest/AndroidManifest.xml > /dev/null 2>&1 \
  && echo "Tekshirildi: bu haqiqiy AAB (base moduli bor)."
