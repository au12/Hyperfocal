#!/bin/bash
# Tests the import core (Sources/Core): capture dates and cameras, filing rules, the
# verified copy, duplicates, holding and delivering. Runs on a Mac and on Linux.
#   HFIMPORT_SAMPLES=folder ./test.sh   also reads real camera files (see Tests/samples.sh)
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
if xcrun --find swiftc >/dev/null 2>&1; then SWIFTC="xcrun swiftc"; else SWIFTC="swiftc"; fi
$SWIFTC -swift-version 5 -O -o build/core-tests Sources/Core/*.swift Tests/Fixtures.swift Tests/main.swift
build/core-tests
# Off the Mac there is no app to build: check.sh then uses the command line built from the core alone.
if [[ "$(uname)" != "Darwin" ]]; then
  $SWIFTC -swift-version 5 -O -o build/hfimport-cli Sources/Core/*.swift Tests/cli/main.swift
fi
