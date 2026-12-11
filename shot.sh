#!/bin/sh
# shot.sh <device> <name>  -- screenshot on the build machine, into /tmp/shots
. ~/soat-toolchain/env.sh
mkdir -p /tmp/shots
adb -s "$1" exec-out screencap -p > /tmp/shots/"$2".png 2>/dev/null
ls -l /tmp/shots/"$2".png
