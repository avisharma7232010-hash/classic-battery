#!/bin/bash
# Builds "Classic Battery.app" into ./build.
#   ./build.sh            build only
#   ./build.sh install    build, copy to ~/Applications, and launch
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Classic Battery.app"
BIN="$APP/Contents/MacOS/ClassicBattery"
FLAGS=(-O -swift-version 5 -framework AppKit -framework IOKit -framework ServiceManagement)

rm -rf "$APP" build/obj
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

for arch in arm64 x86_64; do
  xcrun swiftc "${FLAGS[@]}" -target "$arch-apple-macos14.0" Sources/*.swift -o "build/obj/ClassicBattery-$arch"
done
lipo -create build/obj/ClassicBattery-arm64 build/obj/ClassicBattery-x86_64 -output "$BIN"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$APP" >/dev/null
rm -rf build/obj
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  DEST="$HOME/Applications/Classic Battery.app"
  mkdir -p "$HOME/Applications"
  pkill -x ClassicBattery 2>/dev/null || true
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  open "$DEST"
  echo "Installed and launched $DEST"
fi
