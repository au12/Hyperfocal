#!/bin/bash
# Opens the built app itself and takes pictures of its windows: the preview of a card,
# each settings tab, and a finished import that went through the window (not the
# command line) into a scratch library and stand-in servers. The workflow keeps the
# pictures; run after test.sh and build.sh.
#   Tests/window.sh FOLDER-FOR-PICTURES
set -uo pipefail
cd "$(dirname "$0")/.."
OUT="${1:?usage: window.sh FOLDER}"
mkdir -p "$OUT"
APP="$PWD/build/Hyperfocal Import.app"
STATE="$HOME/Library/Application Support/Hyperfocal Import"
T="$(mktemp -d)"
SERVER_PID=""
FAILED=0

CARD=""
LIBVOL=""
finish() {
  pkill -x HyperfocalImport 2>/dev/null || true
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  [[ -n "$CARD" ]] && hdiutil detach "$CARD" -force >/dev/null 2>&1 || true
  [[ -n "$LIBVOL" ]] && hdiutil detach "$LIBVOL" -force >/dev/null 2>&1 || true
  rm -rf "${T:?}"
}
trap finish EXIT

pkill -x HyperfocalImport 2>/dev/null || true   # a copy left open would keep its own settings
build/core-tests --make-card "$T/card"
mkdir -p "$T/Photo/Library" "$STATE"
python3 Tests/mock_servers.py --port 0 --store "$T/immich" > "$T/port" &
SERVER_PID=$!
for _ in $(seq 100); do [[ -s "$T/port" ]] && break; sleep 0.1; done
URL="http://127.0.0.1:$(head -1 "$T/port")"

settings() { # autoImport askDelete [library folder] [more JSON, starting with a comma]
  cat > "$STATE/settings.json" <<JSON
{"libraryPath": "${3:-$T/Photo/Library}", "immichURL": "$URL", "hyperfocalURL": "$URL", "autoImport": $1, "askDelete": $2, "ejectWhenDone": ${EJECT:-false}, "holdFolder": "$T/hold"${4:-}}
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
quit() {
  pkill -x HyperfocalImport 2>/dev/null || true
  for _ in $(seq 50); do pgrep -x HyperfocalImport >/dev/null || break; sleep 0.1; done
}

echo "→ the preview of a card"
settings false true
launch --card "$T/card"
shot 1-preview 8
quit

echo "→ the settings"
for tab in 0 1 2 3; do
  launch --settings "$tab"
  shot "2-settings-$tab" 5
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
[[ $(find "$T/card" -type f | wc -l | tr -d ' ') == 12 ]] || { echo "::error::The card was changed without being asked"; FAILED=1; }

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

echo "— the app's log —"
cat "$HOME/Library/Logs/Hyperfocal Import/import.log" 2>/dev/null | tail -60 || true
ls -l "$OUT"
exit "$FAILED"
