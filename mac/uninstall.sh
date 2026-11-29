#!/bin/bash
# Removes Hyperfocal Opener and what it remembers (the folders and apps you allowed).
set -euo pipefail
DEST="$HOME/Applications/Hyperfocal Opener.app"
pkill -x HyperfocalOpener 2>/dev/null || true
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
[[ -d "$DEST" ]] && "$LSREGISTER" -u "$DEST" >/dev/null 2>&1 || true
rm -rf "$DEST"
defaults delete com.au12.hyperfocal-opener 2>/dev/null || true
echo "✓ Hyperfocal Opener removed."
