#!/bin/bash
# Installs Hyperfocal Import into ~/Applications.
#
# Works from a git checkout (builds from source) or from the release zip, which holds
# the built app next to this script.
set -euo pipefail
cd "$(dirname "$0")"

NAME="Hyperfocal Import.app"
DEST_DIR="$HOME/Applications"
DEST="$DEST_DIR/$NAME"

if [[ -d "$NAME" && ! -d "Sources" ]]; then
  SRC="$NAME"                 # prebuilt (release zip)
else
  ./build.sh
  SRC="build/$NAME"
fi

if pgrep -x HyperfocalImport >/dev/null 2>&1; then
  echo "Hyperfocal Import is open. Quit it first (an import may be running), then run this again." >&2
  exit 1
fi

mkdir -p "$DEST_DIR"
rm -rf "$DEST"
ditto "$SRC" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

# Tell Launch Services the app is here.
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

cat <<MSG

✓ Installed: $DEST ($("$DEST/Contents/MacOS/HyperfocalImport" --version))

Open it from ~/Applications (or: open "$DEST").
The first time, Settings opens: choose your library folder and enter Immich's
address and API key. macOS asks once whether the app may read removable volumes
(your cards) and network volumes (the share); after an update it asks again.
MSG
