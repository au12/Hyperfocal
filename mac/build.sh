#!/bin/bash
# Builds build/Hyperfocal Opener.app (universal: Apple Silicon and Intel).
# Needs Xcode or the Command Line Tools (xcode-select --install).
#   VERSION=1.0.7 BUILD=7 ./build.sh
set -euo pipefail
cd "$(dirname "$0")"

VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD:-1}"
ARCHS="${ARCHS:-arm64 x86_64}"
APP="build/Hyperfocal Opener.app"
EXE="HyperfocalOpener"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Install the Command Line Tools with:  xcode-select --install" >&2
  exit 1
fi

rm -rf "$APP" build/obj
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

slices=()
for arch in $ARCHS; do
  echo "→ Compiling ($arch)…"
  xcrun swiftc -O -swift-version 5 \
    -target "$arch-apple-macos12.0" \
    -framework AppKit \
    -o "build/obj/$EXE-$arch" Sources/Core.swift Sources/main.swift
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

echo "→ Signing (ad-hoc)…"
codesign --force --sign - --identifier com.au12.hyperfocal-opener "$APP"

echo "✓ Built $APP ($VERSION, $(lipo -archs "$APP/Contents/MacOS/$EXE"))"
