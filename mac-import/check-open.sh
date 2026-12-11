#!/bin/bash
# Checks Open in (links from Hyperfocal) with the built app against a real file system:
# a scratch library with a photo, a script, a symlink out of the library and a missing
# file, plus an unmounted share, a too-broad folder, and apps by name and by bundle
# identifier. Uses --check, which reports what a link would do without asking,
# connecting or opening anything. Run after build.sh.
set -euo pipefail
cd "$(dirname "$0")"
BIN="build/Hyperfocal Import.app/Contents/MacOS/HyperfocalImport"
export HFIMPORT_NO_KEYCHAIN=1
T="$(mktemp -d)"
FAKE="$HOME/Applications/HFCheckEditor9.app"
cleanup() {
  rm -rf "${T:?}"
  rm -rf "${FAKE:?}"
}
trap cleanup EXIT
LIB="$T/Photo Library"
STATE="$T/state"
mkdir -p "$LIB/2019/Trip" "$T/outside" "$STATE"
touch "$LIB/2019/Trip/IMG 1.CR3" "$LIB/2019/Trip/notes.sh" "$T/outside/secret.jpg"
ln -s "$T/outside/secret.jpg" "$LIB/2019/Trip/link.jpg"

enc() { python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"; }
run() { "$BIN" --check "$1" --state "$STATE" || true; }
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
assert o["rootAllowed"] is False and o["app"]["allowed"] is False, o
assert o["connects"] is False, o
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

echo "::group::an app whose file name isn't its name (DxO's DXOPhotoLab10.app is “DxO PhotoLab 10”)"
mkdir -p "$FAKE/Contents"
cat > "$FAKE/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.au12.hf-check-editor9</string>
<key>CFBundleName</key><string>HF Check Editor 9</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>9.1</string>
</dict></plist>
PL
for q in "HF Check Editor" "HF Check Editor 9" "HF Check Editor 9.app" "HFCheckEditor9" "com.au12.hf-check-editor"; do
  out=$(run "hyperfocal://open?v=1&root=$R&app=$(enc "$q")&p=$(enc '2019/Trip/IMG 1.CR3')")
  python3 - "$out" "$FAKE" "$q" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert o.get("app", {}).get("path") == sys.argv[2], (sys.argv[3], o)
PY
done
out=$(run "hyperfocal://open?v=1&root=$R&app=$(enc "HF Check Editr")&p=$(enc '2019/Trip/IMG 1.CR3')")
python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert o["errorKind"] == "appNotFound" and "HFCheckEditor9" in o["error"], o
PY
"$BIN" --apps "$LIB/2019/Trip/IMG 1.CR3" | python3 -c '
import json, sys
apps = json.load(sys.stdin)
assert any(a["name"] == "HFCheckEditor9" and "HF Check Editor 9" in a["aliases"] for a in apps), apps
assert any(a["bundleID"] == "com.apple.Preview" for a in apps)'
echo "::endgroup::"

echo "::group::a folder on the library's share, as set up in the app, is connected first"
cat > "$STATE/settings.json" <<JSON
{"server": "10.255.255.1", "share": "NoSuchShare-$$", "user": "guest", "folder": "Library", "libraryPath": "/Volumes/NoSuchShare-$$/Library"}
JSON
for root in "/Volumes/NoSuchShare-$$/Library" "/Volumes/NoSuchShare-$$" "/Volumes/NoSuchShare-$$/Other/2019"; do
  out=$(run "hyperfocal://reveal?v=1&root=$(enc "$root")")
  python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert o["errorKind"] == "notMounted" and o["connects"] is True, o
PY
done
out=$(run "hyperfocal://reveal?v=1&root=$R&p=$(enc '2019/Trip/IMG 1.CR3')")
python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert "error" not in o and o["connects"] is False, o
PY
rm -f "${STATE:?}/settings.json"
echo "::endgroup::"

# The rest writes this user's preferences, so it runs only on the build machine.
if [[ -n "${CI:-}" ]]; then
  echo "::group::what Hyperfocal Opener was allowed still counts"
  REAL=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$LIB")
  defaults delete com.au12.hyperfocal-import >/dev/null 2>&1 || true
  defaults write com.au12.hyperfocal-opener allowedRoots -array "$REAL"
  defaults write com.au12.hyperfocal-opener allowedApps -array com.apple.Preview
  out=$(run "hyperfocal://open?v=1&root=$R&app=Preview&p=$(enc '2019/Trip/IMG 1.CR3')")
  echo "$out"
  python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert o["rootAllowed"] is True and o["app"]["allowed"] is True, o
PY
  out=$(run "hyperfocal://open?v=1&root=$R&app=com.apple.TextEdit&p=$(enc '2019/Trip/IMG 1.CR3')")
  python3 - "$out" <<'PY'
import json, sys
o = json.loads(sys.argv[1]); assert o["rootAllowed"] is True and o["app"]["allowed"] is False, o
PY
  defaults delete com.au12.hyperfocal-opener >/dev/null 2>&1 || true
  echo "::endgroup::"
fi

echo "✓ check-open.sh passed"
