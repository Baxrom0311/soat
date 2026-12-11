#!/bin/sh
# ui.sh <device>  -- dump the view tree and print every node with text, with
# the centre point to tap.
. ~/soat-toolchain/env.sh
adb -s "$1" shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
adb -s "$1" shell cat /sdcard/ui.xml 2>/dev/null > /tmp/ui_$1.xml
python3 - "/tmp/ui_$1.xml" <<'PY'
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception as e:
    print("parse failed:", e); sys.exit(0)
for n in root.iter("node"):
    t = (n.get("text") or "").strip()
    d = (n.get("content-desc") or "").strip()
    if not t and not d:
        continue
    b = n.get("bounds") or ""
    m = re.findall(r"\d+", b)
    if len(m) != 4:
        continue
    x1, y1, x2, y2 = map(int, m)
    print(f"({(x1+x2)//2},{(y1+y2)//2})  {n.get('class','').split('.')[-1]:12s} "
          f"clk={n.get('clickable')}  {t or d!r}")
PY
