#!/bin/sh
# Installs NurseCall for the person running this, with no root and no package
# manager: the bundle is self-contained, so this copies it into place and adds
# a menu entry that points at it.
#
# Run it from inside the unpacked folder:   ./install.sh
# Undo it with:                             ./install.sh --uninstall
#
# Everything lands under $HOME, which is deliberate. A ward PC is often a
# shared machine where the nurse has no sudo, and an install that needs a
# password is an install that does not happen.
set -eu

APP=nursecall
PREFIX="$HOME/.local"
DEST="$PREFIX/lib/$APP"
BIN="$PREFIX/bin/$APP"
DESKTOP="$PREFIX/share/applications/$APP.desktop"
# 512x512, matching the asset. The hicolor theme takes the directory name as a
# promise about the file in it: a 512px image filed under 256x256 is read by
# some launchers as a 256px one and scaled up from a size it never was.
ICON="$PREFIX/share/icons/hicolor/512x512/apps/$APP.png"
# An install from before this path changed left its file behind, and the older
# one wins in some themes. Clean it up rather than leave two.
LEGACY_ICON="$PREFIX/share/icons/hicolor/256x256/apps/$APP.png"

if [ "${1:-}" = "--uninstall" ]; then
  rm -rf "$DEST" "$BIN" "$DESKTOP" "$ICON" "$LEGACY_ICON"
  echo "NurseCall o'chirildi."
  exit 0
fi

HERE=$(cd "$(dirname "$0")" && pwd)
if [ ! -x "$HERE/$APP" ]; then
  echo "Xato: $HERE ichida '$APP' topilmadi." >&2
  echo "Bu skriptni ochilgan papka ichidan ishga tushiring." >&2
  exit 1
fi

mkdir -p "$DEST" "$PREFIX/bin" "$(dirname "$DESKTOP")" "$(dirname "$ICON")"
# --delete keeps an upgrade from leaving an old plugin's .so behind, which
# would be loaded in preference to the new one.
if command -v rsync > /dev/null 2>&1; then
  rsync -a --delete --exclude install.sh "$HERE/" "$DEST/"
else
  rm -rf "$DEST"
  mkdir -p "$DEST"
  (cd "$HERE" && tar cf - --exclude install.sh .) | (cd "$DEST" && tar xf -)
fi

ln -sf "$DEST/$APP" "$BIN"

# Not guarded by a -f test any more. It used to be, and because the asset did
# not exist the copy was skipped in silence and every install ended up with a
# generic placeholder in the launcher -- a missing icon is worth a warning.
SRC_ICON="$DEST/data/flutter_assets/assets/images/app_icon.png"
if [ -f "$SRC_ICON" ]; then
  cp "$SRC_ICON" "$ICON"
  rm -f "$LEGACY_ICON"
else
  echo "Ogohlantirish: ikonka topilmadi ($SRC_ICON) -- launcher'da bo'sh ikonka chiqadi." >&2
fi

cat > "$DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=NurseCall
Comment=Bemor chaqiruvlari — hamshira posti
Exec=$DEST/$APP
Icon=$APP
Terminal=false
Categories=Utility;
StartupWMClass=uz.boos.nursecall
EOF

command -v update-desktop-database > /dev/null 2>&1 &&
  update-desktop-database "$PREFIX/share/applications" 2>/dev/null || true

echo "NurseCall o'rnatildi: $DEST"
case ":$PATH:" in
  *":$PREFIX/bin:"*) echo "Ishga tushirish: $APP" ;;
  *) echo "Ishga tushirish: $BIN   (yoki $PREFIX/bin ni PATH ga qo'shing)" ;;
esac
