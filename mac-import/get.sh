#!/bin/bash
# One-line install or update of Hyperfocal Import, the Mac app that files a card's photos
# in the library and opens photos from Hyperfocal in your editor (Open in). Downloads the
# latest installer to ~/Downloads and opens it:
#   curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash
set -euo pipefail
DEST="$HOME/Downloads/HyperfocalImport.pkg"
echo "→ Downloading the latest Hyperfocal Import installer to ~/Downloads…"
curl -fsSL -o "$DEST" "https://github.com/au12/Hyperfocal/releases/download/import-latest/HyperfocalImport.pkg"
echo "→ Opening the installer"
open "$DEST"
