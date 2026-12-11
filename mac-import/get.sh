#!/bin/bash
# One-line install of Hyperfocal Import, the Mac app that files a card's photos in the
# library and opens photos from Hyperfocal in your editor (Open in):
#   curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash
set -euo pipefail
TMP="$(mktemp -d)"
trap 'rm -rf "${TMP:?}"' EXIT
echo "→ Downloading the latest Hyperfocal Import…"
curl -fsSL -o "$TMP/HyperfocalImport.zip" "https://github.com/au12/Hyperfocal/releases/download/import-latest/HyperfocalImport.zip"
ditto -x -k "$TMP/HyperfocalImport.zip" "$TMP"
bash "$TMP/HyperfocalImport/install.sh"
