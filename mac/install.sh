#!/bin/bash
# Installs Hyperfocal Opener into ~/Applications and registers it for hyperfocal:// links.
#
# Works from a git checkout (builds from source) or from the release zip, which holds
# the built app next to this script.
set -euo pipefail
cd "$(dirname "$0")"

NAME="Hyperfocal Opener.app"
DEST_DIR="$HOME/Applications"
DEST="$DEST_DIR/$NAME"

if [[ -d "$NAME" && ! -f "Sources/main.swift" ]]; then
  SRC="$NAME"                 # prebuilt (release zip)
else
  ./build.sh
  SRC="build/$NAME"
fi

mkdir -p "$DEST_DIR"
pkill -x HyperfocalOpener 2>/dev/null || true
rm -rf "$DEST"
ditto "$SRC" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

# Tell Launch Services the app is here, so hyperfocal:// links reach it right away.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

cat <<MSG

✓ Installed: $DEST ($("$DEST/Contents/MacOS/HyperfocalOpener" --version))

Next, in Hyperfocal: Settings → Open in → set this Mac's library folder
(for example /Volumes/Photo/Library), then Test.

The first time, your browser asks to open Hyperfocal Opener (Chrome: tick
"Always allow"), and the opener asks you to allow the folder and each editor.
MSG
