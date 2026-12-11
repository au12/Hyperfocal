#!/bin/bash
# Builds build/Hyperfocal Import.app (universal: Apple Silicon and Intel).
# Needs Xcode or the Command Line Tools (xcode-select --install).
#   VERSION=1.0.7 BUILD=7 ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD:-1}"
ARCHS="${ARCHS:-arm64 x86_64}"
APP="build/Hyperfocal Import.app"
EXE="HyperfocalImport"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Install the Command Line Tools with:  xcode-select --install" >&2
  exit 1
fi

rm -rf "$APP" build/obj
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

slices=()
for arch in $ARCHS; do
  echo "→ Compiling ($arch)…"
  xcrun swiftc -O -wmo -swift-version 5 \
    -target "$arch-apple-macos13.0" \
    -o "build/obj/$EXE-$arch" Sources/Core/*.swift Sources/App/*.swift
  slices+=("build/obj/$EXE-$arch")
done
lipo -create -output "$APP/Contents/MacOS/$EXE" "${slices[@]}"

sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "→ Building icon…"
ICON=../assets/icon-512.png
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256; do
  sips -z $s $s "$ICON" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$ICON" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
cp "$ICON" "$ICONSET/icon_512x512.png"
sips -z 1024 1024 "$ICON" --out "$ICONSET/icon_512x512@2x.png" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Hyperfocal's accent (the web app's --accent-strong) for the system's own controls:
# default buttons in alerts, pop-up menus, focus rings. It needs Xcode's actool; with
# only the Command Line Tools the app is built without it and uses the system's accent.
if xcrun --find actool >/dev/null 2>&1; then
  echo "→ Compiling the accent colour…"
  xcrun actool Resources/Assets.xcassets --compile "$APP/Contents/Resources" --platform macosx \
    --minimum-deployment-target 13.0 --accent-color AccentColor \
    --output-partial-info-plist "$(mktemp -d)/assets.plist" >/dev/null \
    || echo "  (actool failed; the app uses the system's accent colour)"
else
  echo "→ No actool (Xcode): the app uses the system's accent colour."
fi

echo "→ Signing (ad-hoc)…"
codesign --force --sign - --identifier com.au12.hyperfocal-import "$APP"

echo "✓ Built $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/$EXE"))"
