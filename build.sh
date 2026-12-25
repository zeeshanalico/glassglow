#!/bin/bash
# Builds "Glassglow.app" next to this script.
set -euo pipefail
cd "$(dirname "$0")"

APP="Glassglow.app"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Whisper (for Live Assist) is built once into third_party/.
W="third_party/build"
[ -f "$W/src/libwhisper.a" ] || ./tools/build-whisper.sh

swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/Glassglow" Sources/*.swift \
    -import-objc-header Sources/WhisperBridge.h \
    -I third_party/whisper.cpp/include -I third_party/whisper.cpp/ggml/include \
    -L "$W/src" -L "$W/ggml/src" -L "$W/ggml/src/ggml-metal" -L "$W/ggml/src/ggml-blas" \
    -lwhisper -lggml -lggml-cpu -lggml-metal -lggml-blas -lggml-base -lc++ \
    -framework Cocoa -framework WebKit -framework Carbon -framework ServiceManagement \
    -framework Accelerate -framework Metal -framework MetalKit -framework ScreenCaptureKit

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

# Signed for local use by default. With a certificate of your own, name it in
# GLASS_SIGN_IDENTITY: macOS then keeps the app's permissions across builds.
codesign --force --sign "${GLASS_SIGN_IDENTITY:--}" "$APP"
echo "Built $PWD/$APP"
