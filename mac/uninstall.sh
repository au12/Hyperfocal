#!/bin/bash
# Hyperfocal Opener is part of Hyperfocal Import now (mac-import/). This removes both:
# the app that opens photos from Hyperfocal, and what is left of the Opener.
#   curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac/uninstall.sh | bash
set -euo pipefail
curl -fsSL https://raw.githubusercontent.com/au12/Hyperfocal/main/mac-import/uninstall.sh | bash
