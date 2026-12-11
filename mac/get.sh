#!/bin/bash
# Hyperfocal Opener is part of Hyperfocal Import now (mac-import/), which opens photos
# from Hyperfocal in your editor and also imports cards. This line still works, so the
# install line shown by Hyperfocal 0.5 and older keeps working: it installs Hyperfocal
# Import, which takes over from the Opener and removes it.
#   curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac/get.sh | bash
set -euo pipefail
echo "Hyperfocal Opener is part of Hyperfocal Import now. Installing that…"
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/get.sh | bash
