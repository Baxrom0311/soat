#!/usr/bin/env bash
set -u
. ~/soat-toolchain/env.sh
adb kill-server >/dev/null 2>&1; adb start-server >/dev/null 2>&1
start(){
  nohup emulator -avd "$1" -port "$2" -no-window -no-audio -no-boot-anim \
    -no-snapshot -gpu swiftshader_indirect -memory 2048 -cores 4 \
    > /tmp/emu_$1.log 2>&1 &
  echo "launched $1 on $2"
}
avdmanager list avd 2>/dev/null | grep -i "Name:" || true
start soat_wear 5554
start soat_phone 5556
for i in $(seq 1 120); do
  w=$(adb -s emulator-5554 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
  p=$(adb -s emulator-5556 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')
  [ "$w" = "1" ] && [ "$p" = "1" ] && { echo "both booted after $((i*6))s"; break; }
  sleep 6
done
adb devices
