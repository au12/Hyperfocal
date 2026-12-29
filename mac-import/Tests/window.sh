#!/bin/bash
# Opens the built app itself and takes pictures of its windows: the preview of a card,
# each settings pane, and a finished import that went through the window (not the
# command line) into a scratch library and stand-in servers. Then links from Hyperfocal
# (Open in): the app started unseen for one, a photo shown in Finder and opened in an
# app, and the question asked the first time. The workflow keeps the pictures; run after
# test.sh and build.sh.
#   Tests/window.sh FOLDER-FOR-PICTURES
set -uo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?usage: window.sh FOLDER}"
# It writes the app's own settings, import history and allowed folders: not for a Mac in use.
if [[ -z "${CI:-}" && "${HFIMPORT_SCRATCH_MAC:-}" != "1" ]]; then
  echo "window.sh overwrites Hyperfocal Import's settings and history on this Mac. It is meant for the build machine; set HFIMPORT_SCRATCH_MAC=1 to run it anyway." >&2
  exit 1
fi
mkdir -p "$OUT"
APP="$PWD/build/Hyperfocal Import.app"
STATE="$HOME/Library/Application Support/Hyperfocal Import"
T="$(mktemp -d)"
SERVER_PID=""
FAILED=0

CARD=""
LIBVOL=""
finish() {
  pkill -9 -x HyperfocalImport 2>/dev/null || true
  pkill -x Preview 2>/dev/null || true
  defaults delete com.au12.hyperfocal-import allowedRoots >/dev/null 2>&1 || true
  defaults delete com.au12.hyperfocal-import allowedApps >/dev/null 2>&1 || true
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  [[ -n "$CARD" ]] && hdiutil detach "$CARD" -force >/dev/null 2>&1 || true
  [[ -n "$LIBVOL" ]] && hdiutil detach "$LIBVOL" -force >/dev/null 2>&1 || true
  rm -rf "${T:?}"
}
trap finish EXIT

pkill -9 -x HyperfocalImport 2>/dev/null || true   # a copy left open would keep its own settings
build/core-tests --make-card "$T/card"
mkdir -p "$T/Photo/Library" "$STATE"
# (The stand-in Hyperfocal looks at the library folder itself, so it checks the copies.)
python3 Tests/mock_servers.py --port 0 --store "$T/immich" --library "$T/Photo/Library" > "$T/port" &
SERVER_PID=$!
for _ in $(seq 100); do [[ -s "$T/port" ]] && break; sleep 0.1; done
URL="http://127.0.0.1:$(head -1 "$T/port")"

settings() { # autoImport askDelete [library folder] [more JSON, starting with a comma]
  cat > "$STATE/settings.json" <<JSON
{"libraryPath": "${3:-$T/Photo/Library}", "immichURL": "$URL", "hyperfocalURL": "$URL", "autoImport": $1, "askDelete": $2, "ejectWhenDone": ${EJECT:-false}, "holdFolder": "$T/hold", "favoriteFromStars": true, "favoriteStars": 3${4:-}}
JSON
}
launch() { open "$APP" --env HFIMPORT_IMMICH_KEY=secret --env HFIMPORT_NO_KEYCHAIN=1 --args "$@"; }
shot() { # name, seconds to wait first
  sleep "$2"
  if pgrep -x HyperfocalImport >/dev/null; then
    screencapture -x "$OUT/$1.png" || echo "::warning::no screenshot for $1"
  else
    echo "::error::Hyperfocal Import isn't running for the picture \"$1\" (it quit or never opened)"
    FAILED=1
  fi
}
quit() { # asks the app to quit; one that is importing (or asking) turns that down and is stopped
  pkill -x HyperfocalImport 2>/dev/null || true
  for _ in $(seq 30); do pgrep -x HyperfocalImport >/dev/null || return 0; sleep 0.1; done
  pkill -9 -x HyperfocalImport 2>/dev/null || true
  for _ in $(seq 30); do pgrep -x HyperfocalImport >/dev/null || return 0; sleep 0.1; done
}

echo "→ the preview of a card"
settings false true
launch --card "$T/card"
shot 1-preview 8
quit

echo "→ the settings"
for pane in 0 1 2 3 4 5 6 7; do
  launch --settings "$pane"
  shot "2-settings-$pane" 5
  quit
done

echo "→ an import through the window, with the question about the card"
settings true true
launch --card "$T/card"
shot 3-finished-asking 12
quit
ls -R "$T/Photo/Library" || true
for f in 2026/1205/IMG_0001.CR3 2026/1205/IMG_0002.CR3 2026/1206/IMG_0003.CR3 2026/GRIII/12/R0000001.DNG; do
  if ! cmp -s "$T/card/DCIM/$( [[ $f == *R0000001* ]] && echo 100RICOH || echo 100CANON )/$(basename "$f")" "$T/Photo/Library/$f"; then
    echo "::error::The window's import didn't put $f in the library"
    FAILED=1
  fi
done
uploaded=$(curl -fsS "$URL/__state" | python3 -c 'import json,sys; s=json.load(sys.stdin); print(len(s["assets"]), s["calls"]["rescan"])')
echo "Immich assets and rescans: $uploaded"
[[ "$uploaded" == "2 1" ]] || { echo "::error::The window's import should upload 2 pictures and ask Hyperfocal once, got: $uploaded"; FAILED=1; }
favorites=$(curl -fsS "$URL/__state" | python3 -c 'import json,sys; s=json.load(sys.stdin); print(*[a["name"] for a in s["assets"] if a["fields"].get("isFavorite") == "true"])')
echo "Favorites in Immich: $favorites"
[[ "$favorites" == "IMG_0001.JPG" ]] || { echo "::error::The window's import should make IMG_0001.JPG (three stars) a favorite, got: $favorites"; FAILED=1; }
checked=$(curl -fsS "$URL/__state" | python3 -c 'import json,sys; s=json.load(sys.stdin); print(len([c for c in s["checksums"] if c[1] == 200]))')
echo "Copies Hyperfocal checked (and the look for the library): $checked"
[[ "$checked" == "5" ]] || { echo "::error::The window's import should have Hyperfocal check its 4 copies, got: $checked"; FAILED=1; }
grep -q "Hyperfocal checks each copy where it lies" "$HOME/Library/Logs/Hyperfocal Import/import.log" || { echo "::error::The log doesn't say that Hyperfocal checked the copies"; FAILED=1; }
[[ $(find "$T/card" -type f | wc -l | tr -d ' ') == 12 ]] || { echo "::error::The card was changed without being asked"; FAILED=1; }

echo "→ only the RAW files held: the finished import, and the held photos"
HELD_LIB="$T/Photo/Held"
mkdir -p "$HELD_LIB"
mv "$STATE/imported.jsonl" "$T/imported.keep"
settings true false "$HELD_LIB" ', "holdByDefault": "raw", "sendHeldByItself": false'
launch --card "$T/card"
shot 3b-raw-held 10
quit
[[ $(find "$T/hold/2026" -type f ! -name '.*' | wc -l | tr -d ' ') == 4 ]] || { echo "::error::Hold RAW should hold the 4 RAW files"; FAILED=1; }
[[ ! -e "$T/hold/Immich" ]] || { echo "::error::Hold RAW held JPEGs too"; FAILED=1; }
[[ -z "$(find "$HELD_LIB" -type f)" ]] || { echo "::error::Hold RAW put files in the library"; FAILED=1; }
settings false false "$HELD_LIB" ', "sendHeldByItself": false'
launch --card "$T/card"
shot 3c-held-bar 8
quit
launch --held
shot 3d-held-page 6
quit
echo "→ held photos sent by themselves, with their page on show"
settings false false "$HELD_LIB"
launch --held
shot 3e-held-sent 18
quit
[[ $(find "$HELD_LIB" -type f ! -name '.*' | wc -l | tr -d ' ') == 4 && ! -e "$T/hold/2026" ]] || { echo "::error::The held RAW files weren't sent to the library"; ls -R "$HELD_LIB" "$T/hold"; FAILED=1; }
rm -rf "${T:?}/hold"
mv "$T/imported.keep" "$STATE/imported.jsonl"

echo "→ the same card again, nothing asked"
settings false false
launch --card "$T/card"
shot 4-nothing-new 8
quit

echo "→ no card"
launch
shot 5-empty 5
quit

echo "→ a library that can't be reached: the question"
build/core-tests --make-big-card "$T/big"
settings true true "$T/Photo/Missing"
launch --card "$T/big"
shot 6-unreachable 8
quit
[[ ! -e "$T/Photo/Missing" ]] || { echo "::error::A library folder that wasn't there was created"; FAILED=1; }
[[ ! -e "$T/hold" ]] || { echo "::error::Photos were held without being asked"; FAILED=1; }

echo "→ a server that counts as slow: the offer to hold"
settings true true "$T/Photo/Library" ', "slowMBPerSecond": 1000000000, "slowMinutesLeft": 0, "slowAfterSeconds": 0'
launch --card "$T/big"
shot 7-slow 8
quit

echo "→ the same while JPEGs are still going up: hold the RAW files, or everything"
build/core-tests --make-picture-card "$T/pictures" 16 4000000
launch --card "$T/pictures"
shot 7b-slow-pictures 8
quit

echo "→ a card and a library that are volumes: the preview, the question, and the card ejected"
: > "$STATE/imported.jsonl"   # a new library, so nothing in it was imported before
kill "$SERVER_PID" 2>/dev/null || true
: > "$T/port"
python3 Tests/mock_servers.py --port 0 --store "$T/immich2" > "$T/port" &
SERVER_PID=$!
for _ in $(seq 100); do [[ -s "$T/port" ]] && break; sleep 0.1; done
URL="http://127.0.0.1:$(head -1 "$T/port")"
hdiutil create -quiet -size 64m -fs ExFAT -volname EOS_DIGITAL "$T/eos.dmg"
hdiutil create -quiet -size 64m -fs APFS -volname Photo "$T/photo.dmg"
CARD=$(hdiutil attach "$T/eos.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
LIBVOL=$(hdiutil attach "$T/photo.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
echo "card at $CARD, library volume at $LIBVOL"
mkdir -p "$LIBVOL/Library"
cp -R "$T/card/DCIM" "$CARD/"
settings false true "$LIBVOL/Library"
launch --card "$CARD"
shot 8-card-preview 8
quit

settings true true "$LIBVOL/Library"
launch --card "$CARD"
shot 9-card-asking 14
quit
cmp -s "$T/card/DCIM/100CANON/IMG_0001.CR3" "$LIBVOL/Library/2026/1205/IMG_0001.CR3" || { echo "::error::The import from the card volume didn't reach the library volume"; FAILED=1; }
[[ -f "$CARD/DCIM/100CANON/IMG_0001.CR3" ]] || { echo "::error::The card was changed while its question was unanswered"; FAILED=1; }

# Once more from nothing, with no question and the card ejected at the end.
: > "$STATE/imported.jsonl"
find "${LIBVOL:?}/Library" -mindepth 1 -delete
EJECT=true settings true false "$LIBVOL/Library"
launch --card "$CARD"
shot 10-card-ejected 14
quit
ls -R "$LIBVOL/Library" || true
cmp -s "$T/card/DCIM/100RICOH/R0000001.DNG" "$LIBVOL/Library/2026/GRIII/12/R0000001.DNG" || { echo "::error::The second import from the card volume didn't reach the library volume"; FAILED=1; }
if [[ -d "$CARD/DCIM" ]]; then
  echo "::error::The card wasn't ejected after a clean import"
  FAILED=1
else
  CARD=""
fi

LOG="$HOME/Library/Logs/Hyperfocal Import/import.log"
logged() { grep -c -- "$1" "$LOG" 2>/dev/null || true; }
enc() { python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"; }

echo "→ a link from Hyperfocal (Open in): the question, the first time"
quit
LINKLIB="$T/Link Library"
mkdir -p "$LINKLIB/2019/Trip"
cp ../assets/icon-512.png "$LINKLIB/2019/Trip/IMG 1.png"
REALLIB=$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$LINKLIB")
defaults delete com.au12.hyperfocal-import allowedRoots >/dev/null 2>&1 || true
defaults delete com.au12.hyperfocal-import allowedApps >/dev/null 2>&1 || true
STARTS=$(logged "Hyperfocal Import .* started")
open -a "$APP" --env HFIMPORT_NO_KEYCHAIN=1 "hyperfocal://open?v=1&root=$(enc "$LINKLIB")&app=Preview&p=$(enc '2019/Trip/IMG 1.png')"
shot 11-link-asking 6
quit

echo "→ a link, with the folder and the app allowed: no window, the photo shown in Finder"
defaults write com.au12.hyperfocal-import allowedRoots -array "$REALLIB"
defaults write com.au12.hyperfocal-import allowedApps -array com.apple.Preview
SHOWN=$(logged "Open in: showed 1 photo in Finder")
open -a "$APP" --env HFIMPORT_NO_KEYCHAIN=1 "hyperfocal://reveal?v=1&root=$(enc "$LINKLIB")&p=$(enc '2019/Trip/IMG 1.png')"
shot 12-link-reveal 6
[[ $(logged "Open in: showed 1 photo in Finder") -gt "$SHOWN" ]] || { echo "::error::The link didn't show the photo in Finder"; FAILED=1; }

echo "→ a second link to the copy still running: the photo opened in Preview"
OPENED=$(logged "Open in: opened 1 photo in Preview")
open "hyperfocal://open?v=1&root=$(enc "$LINKLIB")&app=Preview&p=$(enc '2019/Trip/IMG 1.png')"
shot 13-link-open 8
[[ $(logged "Open in: opened 1 photo in Preview") -gt "$OPENED" ]] || { echo "::error::The link didn't open the photo in Preview (or links don't reach this app)"; FAILED=1; }
pgrep -x Preview >/dev/null || { echo "::error::Preview isn't running after the link"; FAILED=1; }
[[ $(logged "Hyperfocal Import .* started") == "$STARTS" ]] || { echo "::error::Started for a link, the app opened its window"; FAILED=1; }
pkill -x Preview 2>/dev/null || true

echo "→ opened by hand while it runs unseen: the window"
settings false false
open "$APP"
shot 14-window-after-link 6
[[ $(logged "Hyperfocal Import .* started") -gt "$STARTS" ]] || { echo "::error::Opening the app while it ran for a link didn't open its window"; FAILED=1; }
quit

echo "— the app's log —"
cat "$HOME/Library/Logs/Hyperfocal Import/import.log" 2>/dev/null | tail -60 || true
ls -l "$OUT"
exit "$FAILED"
