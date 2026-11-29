#!/bin/bash
# Checks the built app against a real file system: a scratch library with a photo, a
# script, a symlink out of the library and a missing file, plus an unmounted share, a
# too-broad folder, and apps by name and by bundle identifier. Uses --check, which
# reports what a link would do without asking or opening anything. Run after build.sh.
set -euo pipefail
cd "$(dirname "$0")"
BIN="build/Hyperfocal Opener.app/Contents/MacOS/HyperfocalOpener"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
LIB="$T/Photo Library"
mkdir -p "$LIB/2019/Trip" "$T/outside"
touch "$LIB/2019/Trip/IMG 1.CR3" "$LIB/2019/Trip/notes.sh" "$T/outside/secret.jpg"
ln -s "$T/outside/secret.jpg" "$LIB/2019/Trip/link.jpg"

enc() { python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"; }
run() { "$BIN" --check "$1" || true; }
R=$(enc "$LIB")

echo "::group::open: a photo, a script, a symlink out, a missing file"
out=$(run "hyperfocal://open?v=1&root=$R&app=Preview&p=$(enc '2019/Trip/IMG 1.CR3')&p=$(enc 2019/Trip/notes.sh)&p=$(enc 2019/Trip/link.jpg)&p=$(enc 2019/Trip/gone.NEF)")
echo "$out"
python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1])
assert "error" not in o, o
assert o["action"] == "open"
assert o["app"]["path"].endswith("/Preview.app"), o["app"]
assert o["app"]["key"] == "com.apple.Preview", o["app"]
assert len(o["files"]) == 1 and o["files"][0].endswith("/Photo Library/2019/Trip/IMG 1.CR3"), o["files"]
assert sorted(o["refused"]) == ["2019/Trip/link.jpg", "2019/Trip/notes.sh"], o["refused"]
assert o["missing"] == ["2019/Trip/gone.NEF"], o["missing"]
PY
echo "::endgroup::"

expect_error() { # link, kind
  local out
  out=$(run "$1")
  echo "$out"
  python3 - "$out" "$2" <<'PY'
import json, sys
o = json.loads(sys.argv[1])
assert o.get("errorKind") == sys.argv[2], (o, sys.argv[2])
PY
}

echo "::group::errors"
expect_error "hyperfocal://reveal?v=1&root=%2FVolumes%2FNoSuchShare-$$%2FLibrary" notMounted
expect_error "hyperfocal://reveal?v=1&root=$(enc "$T/nope")" rootMissing
expect_error "hyperfocal://reveal?v=1&root=%2FVolumes" tooBroad
expect_error "hyperfocal://reveal?v=1&root=%2F" tooBroad
expect_error "hyperfocal://reveal?v=1&root=$(enc "$HOME")" tooBroad
expect_error "hyperfocal://reveal?v=1&root=$(enc "$LIB/2019/Trip/IMG 1.CR3")" notAFolder
expect_error "hyperfocal://open?v=1&root=$R&app=No%20Such%20App%20Here&p=a.jpg" appNotFound
expect_error "hyperfocal://open?v=1&root=$R&app=Preview&p=..%2Fescape.jpg" badPath
expect_error "hyperfocal://open?v=9&root=$R&app=Preview&p=a.jpg" newerLink
echo "::endgroup::"

echo "::group::apps by bundle identifier and by path; reveal"
out=$(run "hyperfocal://open?v=1&root=$R&app=com.apple.Preview&p=$(enc '2019/Trip/IMG 1.CR3')")
python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert o["app"]["key"] == "com.apple.Preview", o
PY
out=$(run "hyperfocal://open?v=1&root=$R&app=$(enc /System/Applications/Preview.app)&p=$(enc '2019/Trip/IMG 1.CR3')")
python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert o["app"]["key"] == "com.apple.Preview", o
PY
out=$(run "hyperfocal://reveal?v=1&root=$R&p=$(enc '2019/Trip/IMG 1.CR3')")
python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert o["action"] == "reveal" and len(o["files"]) == 1 and "app" not in o, o
PY
echo "::endgroup::"

echo "✓ check.sh passed"
