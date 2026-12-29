#!/bin/bash
# Installs Hyperfocal Import into /Applications (~/Applications if that isn't writable)
# and makes it the app that opens photos from Hyperfocal (Open in). Hyperfocal Opener,
# the separate app that did the opening until December 2026, is removed; what it was
# allowed carries over.
#
# Most people want the installer instead (get.sh downloads and opens it). This script is
# for a git checkout (builds from source) or the release zip, which holds the built app
# next to this script.
set -euo pipefail
cd "$(dirname "$0")"

NAME="Hyperfocal Import.app"
if [[ -w /Applications ]]; then DEST_DIR="/Applications"; else DEST_DIR="$HOME/Applications"; fi
DEST="$DEST_DIR/$NAME"

if [[ -d "$NAME" && ! -d "Sources" ]]; then
  SRC="$NAME"                 # prebuilt (release zip)
else
  ./build.sh
  SRC="build/$NAME"
fi

# A copy that is running is asked to quit. It does so by itself unless an import is
# under way. (Version 1.0 would be cut off mid-import by the request, so it isn't sent one.)
if pgrep -x HyperfocalImport >/dev/null 2>&1; then
  running=""
  for copy in "/Applications/$NAME" "$HOME/Applications/$NAME"; do
    if [[ -z "$running" ]]; then running="$("$copy/Contents/MacOS/HyperfocalImport" --version 2>/dev/null || true)"; fi
  done
  if [[ -n "$running" && "$running" != 1.0.* ]]; then
    pkill -TERM -x HyperfocalImport 2>/dev/null || true
    for _ in $(seq 50); do pgrep -x HyperfocalImport >/dev/null 2>&1 || break; sleep 0.1; done
  fi
  if pgrep -x HyperfocalImport >/dev/null 2>&1; then
    echo "Hyperfocal Import is open. Quit it first (an import may be running), then run this again." >&2
    exit 1
  fi
fi

LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

mkdir -p "$DEST_DIR"
# A copy the installer package put there is owned by root.
rm -rf "${DEST:?}" 2>/dev/null || sudo rm -rf "${DEST:?}"
ditto "$SRC" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

# One copy only, so that links from Hyperfocal reach this one.
for other in "/Applications/$NAME" "$HOME/Applications/$NAME"; do
  [[ "$other" != "$DEST" && -d "$other" ]] || continue
  [[ "$(defaults read "$other/Contents/Info" CFBundleIdentifier 2>/dev/null || true)" == "com.au12.hyperfocal-import" ]] || continue
  "$LSREGISTER" -u "$other" >/dev/null 2>&1 || true
  rm -rf "${other:?}" 2>/dev/null || sudo rm -rf "${other:?}"
done

# Hyperfocal Opener is part of this app now. Remove it, so that links from Hyperfocal
# come here; the folders and apps it was allowed are taken over when this app starts.
removed_opener=""
pkill -x HyperfocalOpener 2>/dev/null || true
for old in "$HOME/Applications/Hyperfocal Opener.app" "/Applications/Hyperfocal Opener.app"; do
  [[ -d "$old" ]] || continue
  [[ "$(defaults read "$old/Contents/Info" CFBundleIdentifier 2>/dev/null || true)" == "com.au12.hyperfocal-opener" ]] || continue
  "$LSREGISTER" -u "$old" >/dev/null 2>&1 || true
  if rm -rf "${old:?}" 2>/dev/null; then removed_opener=1; fi
done

# Tell Launch Services the app is here, so hyperfocal:// links reach it right away.
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

cat <<MSG

✓ Installed: $DEST ($("$DEST/Contents/MacOS/HyperfocalImport" --version))
MSG
if [[ -n "$removed_opener" ]]; then
  cat <<MSG
✓ Removed Hyperfocal Opener: this app opens photos from Hyperfocal now, and what the
  Opener was allowed carries over.
MSG
fi
cat <<MSG

To import cards: open it from $DEST_DIR (or: open "$DEST").
The first time, Settings opens: choose your library folder and enter Immich's
address and API key.

To open photos from Hyperfocal in your editor (Open in): nothing to set up here.
In Hyperfocal: Settings → Open in → set this Mac's library folder, then Test.

macOS asks once whether the app may read removable volumes (your cards) and network
volumes (the share); after an update it asks again.
MSG
