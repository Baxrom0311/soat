#!/usr/bin/env bash
set -u
. ~/soat-toolchain/env.sh
cd ~/soat-build/repo
echo "=== WEAR OS (:app) release ==="
./gradlew --no-daemon :app:assembleRelease -x lint 2>&1 | tail -6
ls -l app/build/outputs/apk/release/*.apk 2>&1
echo "=== FLUTTER debug apk -> local API ==="
cd ~/soat-build/repo/mobile-flutter
flutter pub get > /tmp/pg.log 2>&1; echo "pub get rc=$?"
flutter build apk --debug --dart-define=API_BASE_URL=http://10.0.2.2:8010 2>&1 | tail -6
ls -l build/app/outputs/flutter-apk/app-debug.apk 2>&1
echo "BUILD DONE"
