#!/bin/bash
# Tests the import core (Sources/Core): capture dates and cameras, filing rules, the
# verified copy, duplicates, holding and delivering. Runs on a Mac and on Linux.
#   HFIMPORT_SAMPLES=folder ./test.sh   also reads real camera files (see check.sh)
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
if xcrun --find swiftc >/dev/null 2>&1; then SWIFTC="xcrun swiftc"; else SWIFTC="swiftc"; fi
$SWIFTC -swift-version 5 -O -o build/core-tests Sources/Core/*.swift Tests/Fixtures.swift Tests/main.swift
build/core-tests
