#!/bin/bash
# One-line install of Hyperfocal Opener (the Mac app behind Hyperfocal's "Open in"):
#   curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac/get.sh | bash
set -euo pipefail
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "→ Downloading the latest Hyperfocal Opener…"
curl -fsSL -o "$TMP/HyperfocalOpener.zip" "https://github.com/au12/Hyperfocal/releases/download/opener-latest/HyperfocalOpener.zip"
ditto -x -k "$TMP/HyperfocalOpener.zip" "$TMP"
bash "$TMP/HyperfocalOpener/install.sh"
