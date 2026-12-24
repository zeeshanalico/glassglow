#!/bin/bash
# Builds "Glassglow.app" next to this script.
set -euo pipefail
cd "$(dirname "$0")"

APP="Glassglow.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/Glassglow" Sources/*.swift \
    -framework Cocoa -framework WebKit -framework Carbon -framework ServiceManagement

cp Info.plist "$APP/Contents/Info.plist"

# Icon
swift make_icon.swift "$WORK/icon.png"
SET="$WORK/AppIcon.iconset"
mkdir "$SET"
for s in 16 32 128 256 512; do
    sips -z $s $s "$WORK/icon.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$WORK/icon.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP"
echo "Built $PWD/$APP"
