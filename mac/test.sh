#!/bin/bash
# Tests the opener's link parsing, path checks and app matching (Sources/Core.swift).
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build
xcrun swiftc -swift-version 5 -o build/core-tests Sources/Core.swift Tests/main.swift
build/core-tests
