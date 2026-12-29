#!/bin/bash
# Checks the built tool end to end, from the command line: a card of test photos is
# planned, imported into a scratch library and a stand-in Immich, imported again, held
# and delivered, and cleared, with a stand-in Hyperfocal told about it. Run after
# test.sh (it makes the card) and build.sh.
#
#   BIN=path ./check.sh    check another build (default: the app in build/, else build/hfimport-cli)
set -euo pipefail
cd "$(dirname "$0")"

if [[ -z "${BIN:-}" ]]; then
  BIN="build/Hyperfocal Import.app/Contents/MacOS/HyperfocalImport"
  [[ -x "$BIN" ]] || BIN="build/hfimport-cli"
fi
[[ -x "$BIN" ]] || { echo "Nothing to check: build first (build.sh)." >&2; exit 1; }
[[ -x build/core-tests ]] || { echo "Run test.sh first: it builds the card maker." >&2; exit 1; }

T="$(mktemp -d)"
SERVER_PID=""
cleanup() {
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  rm -rf "${T:?}"
}
trap cleanup EXIT

start_server() { # [mock_servers.py options]
  : > "$T/port"
  rm -rf "${T:?}/immich"
  python3 Tests/mock_servers.py --port 0 --store "$T/immich" "$@" > "$T/port" &
  SERVER_PID=$!
  for _ in $(seq 100); do [[ -s "$T/port" ]] && break; sleep 0.1; done
  PORT="$(head -1 "$T/port")"
  URL="http://127.0.0.1:$PORT"
}
stop_server() {
  kill "$SERVER_PID" 2>/dev/null || true
  wait "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=""
}
restart_server() { # the same server again, at the same address, with what it had: [mock_servers.py options]
  : > "$T/port"
  python3 Tests/mock_servers.py --port "$PORT" --store "$T/immich" "$@" > "$T/port" &
  SERVER_PID=$!
  for _ in $(seq 100); do [[ -s "$T/port" ]] && break; sleep 0.1; done
}
picture_card() { # count bytes: a card of that many JPEGs, and one RAW file
  rm -rf "${T:?}/card" "${T:?}/Photo" "${T:?}/state" "${T:?}/hold"
  build/core-tests --make-picture-card "$T/card" "$1" "$2"
  mkdir -p "$T/Photo/Library"
  LIB="$T/Photo/Library"
}
new_card() { rm -rf "${T:?}/card"; build/core-tests --make-card "$T/card"; }
new_world() { # a fresh card, library, history and holding folder
  new_card
  rm -rf "${T:?}/Photo" "${T:?}/state" "${T:?}/hold"
  mkdir -p "$T/Photo/Library"
  LIB="$T/Photo/Library"
}
# Runs the tool; prints its JSON; never stops the script (the exit code is in $RC).
tool() {
  set +e
  OUT=$(HFIMPORT_NO_KEYCHAIN=1 "$BIN" --state "$T/state" --zone UTC --hold-folder "$T/hold" "$@")
  RC=$?
  set -e
}
# The same in the background, for checks that do something to the server meanwhile:
# tool_start …; (meddle); tool_wait
tool_start() {
  rm -f "$T/out" "$T/rc"
  (
    set +e
    HFIMPORT_NO_KEYCHAIN=1 "$BIN" --state "$T/state" --zone UTC --hold-folder "$T/hold" "$@" > "$T/out"
    echo $? > "$T/rc"
  ) &
  TOOL_PID=$!
}
tool_wait() {
  wait "$TOOL_PID" || true
  OUT=$(cat "$T/out")
  RC=$(cat "$T/rc")
}
now_ms() { python3 -c 'import time; print(int(time.monotonic() * 1000))'; }
# check 'python expression or statements over o (the tool's JSON), rc, lib, card, hold, immich (state)'
check() {
  local state="{}"
  [[ -n "$SERVER_PID" ]] && state=$(curl -fsS "$URL/__state")
  python3 - "$OUT" "$RC" "$T" "$state" "$1" <<'PY'
import json, os, sys
o = json.loads(sys.argv[1]) if sys.argv[1].strip().startswith("{") else sys.argv[1]
rc, T, immich, code = int(sys.argv[2]), sys.argv[3], json.loads(sys.argv[4]), sys.argv[5]
def tree(d):
    out = []
    for root, dirs, files in os.walk(os.path.join(T, d)):
        dirs.sort()
        for f in sorted(files):
            out.append(os.path.relpath(os.path.join(root, f), os.path.join(T, d)))
    return sorted(out)
def by(rel, key="outcome"):
    return next(r for r in o["results"] if r["rel"] == rel)[key]
def same(a, b):
    return open(os.path.join(T, a), "rb").read() == open(os.path.join(T, b), "rb").read()
lib, card, hold = tree("Photo/Library"), tree("card"), tree("hold")
# On a Mac, deleting a file takes its "._" twin along; compare cards without those.
plain = [p for p in card if not os.path.basename(p).startswith("._")]
counts = o.get("counts", {}) if isinstance(o, dict) else {}
try:
    exec(code)
except AssertionError as e:
    print("CHECK FAILED:", code.strip())
    print("  ", e)
    print("  rc =", rc, "| library:", lib, "| held:", hold)
    print("  output:", json.dumps(o, indent=1)[:3000] if isinstance(o, dict) else o)
    sys.exit(1)
PY
}

RAW_FILES='["2026/1205/IMG_0001.CR3", "2026/1205/IMG_0002.CR3", "2026/1206/IMG_0003.CR3", "2026/GRIII/12/R0000001.DNG"]'

echo "::group::basics"
tool --version;           check 'assert rc == 0 and isinstance(o, str) and o.strip(), o'
tool --help;              check 'assert rc == 0 and "--import SOURCE" in o, o'
tool --no-such-option;    check 'assert rc == 2 and "Unknown option" in o, o'
tool --plan;              check 'assert rc == 2, o'
tool;                     check 'assert rc == 2, o'
tool --plan "$T/no-card"; check 'assert rc == 1 and "error" in o, o'
echo "::endgroup::"

echo "::group::plan: where everything would go, and nothing is touched"
new_world
tool --plan "$T/card" --library "$LIB" --immich "http://127.0.0.1:9"
check '
assert rc == 0, rc
assert o["scanned"].endswith("/DCIM"), o["scanned"]
plan = {f["rel"]: (f["plan"], f["detail"]) for f in o["files"]}
assert plan["DCIM/100CANON/IMG_0001.CR3"] == ("copy", "2026/1205/IMG_0001.CR3"), plan
assert plan["DCIM/100CANON/IMG_0003.CR3"] == ("copy", "2026/1206/IMG_0003.CR3"), plan
assert plan["DCIM/100RICOH/R0000001.DNG"] == ("copy", "2026/GRIII/12/R0000001.DNG"), plan
assert plan["DCIM/100CANON/IMG_0001.JPG"] == ("upload", "Immich"), plan
assert plan["DCIM/100CANON/MVI_0004.MP4"] == ("ignored", ""), plan
assert o["counts"] == {"copy": 4, "upload": 2, "ignored": 2}, o["counts"]
gr = next(f for f in o["files"] if f["name"] == "R0000001.DNG")
assert gr["camera"] == "RICOH GR III" and gr["filed"] == "2026:12:05 09:00:00" and gr["filedBy"] == "exifOriginal" and gr["folder"] == "2026/GRIII/12", gr
assert lib == [] and not os.path.exists(os.path.join(T, "state")), (lib, "a plan must write nothing")
'
tool --plan "$T/card" --library "$T/Photo/Missing" --immich "http://127.0.0.1:9"
check 'assert rc == 0 and "libraryProblem" in o and o["counts"] == {"unchecked": 4, "upload": 2, "ignored": 2}, o'
tool --plan "$T/card" --library "$LIB"
check '
jpg = next(f for f in o["files"] if f["name"] == "IMG_0001.JPG")
assert o["counts"] == {"copy": 4, "ignored": 4} and jpg["plan"] == "ignored" and "Immich" in jpg["detail"], (o["counts"], jpg)   # no Immich set up: pictures stay
'
tool --import "$T/card" --library "$LIB"
check '
assert rc == 0 and counts == {"imported": 4, "ignored": 4}, (rc, counts)   # and that is not a failure
assert by("DCIM/100CANON/IMG_0001.JPG", "detail") == "left on the card: Immich isn\x27t set up", o
'
new_world
tool --plan "$T/card"
check 'assert rc == 0 and "No library is set" in o["libraryProblem"], o'
echo "::endgroup::"

echo "::group::import: RAW to the library, pictures to Immich, Hyperfocal told"
start_server --password hunter2
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hyperfocal "$URL" --hyperfocal-password hunter2
check "
assert rc == 0, rc
assert lib == $RAW_FILES, lib
assert same('card/DCIM/100CANON/IMG_0001.CR3', 'Photo/Library/2026/1205/IMG_0001.CR3') and same('card/DCIM/100RICOH/R0000001.DNG', 'Photo/Library/2026/GRIII/12/R0000001.DNG')
assert counts == {'imported': 4, 'uploaded': 2, 'ignored': 2}, counts
assert all(r['verified'] for r in o['results'] if r['outcome'] in ('imported', 'uploaded')), o['results']
assert by('DCIM/100CANON/IMG_0001.JPG', 'detail') == 'Immich'
assert o['folders'] == {'2026/1205': 2, '2026/1206': 1, '2026/GRIII/12': 1}, o['folders']
assert sorted(a['name'] for a in immich['assets']) == ['IMG_0001.JPG', 'R0000001.JPG'], immich['assets']
a = next(a for a in immich['assets'] if a['name'] == 'IMG_0001.JPG')
assert a['size'] == os.path.getsize(os.path.join(T, 'card/DCIM/100CANON/IMG_0001.JPG'))
assert a['fields']['fileCreatedAt'] == '2026-12-05T14:03:22.000Z' and a['fields']['deviceId'] == 'Hyperfocal Import', a['fields']
assert same('card/DCIM/100CANON/IMG_0001.JPG', 'immich/' + a['sha1'] + '-IMG_0001.JPG')
assert o['rescanAsked'] and immich['rescans'] == [{}] and immich['calls']['login'] == 1, (o, immich['calls'], immich['rescans'])
assert len(card) == 12, card   # the card is untouched
"
echo "::endgroup::"

echo "::group::the card again: nothing is copied or sent twice"
before=$(curl -fsS "$URL/__state")
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hyperfocal "$URL" --hyperfocal-password hunter2
check "
was = json.loads('''$before''')
assert rc == 0 and counts == {'present': 6, 'ignored': 2}, counts
assert all(r['verified'] for r in o['results'] if r['outcome'] == 'present')
assert lib == $RAW_FILES
assert immich['calls']['upload'] == was['calls']['upload'] and immich['calls']['check'] == was['calls']['check'], 'Immich should not even be asked'
assert not o['rescanAsked'] and immich['calls']['rescan'] == was['calls']['rescan'], 'no new photos, no rescan'
"
echo "::endgroup::"

echo "::group::with the history lost, the servers themselves say what they have"
rm -rf "${T:?}/state"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "
assert rc == 0 and counts == {'present': 6, 'ignored': 2}, counts
assert by('DCIM/100CANON/IMG_0001.CR3', 'verified') is False, 'found by content, not verified by this Mac'
assert by('DCIM/100CANON/IMG_0001.JPG', 'verified') is True, 'Immich confirmed it by checksum'
assert len(immich['assets']) == 2 and lib == $RAW_FILES
"
echo "::endgroup::"

echo "::group::--delete removes what was verified, and only that"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --delete
check "
assert rc == 0 and o['deleted'] == 2 and o['notDeleted'] == [], o   # the two pictures Immich confirmed
assert 'DCIM/100CANON/IMG_0001.JPG' not in card and 'DCIM/100CANON/IMG_0001.CR3' in card and 'DCIM/100CANON/MVI_0004.MP4' in card, card
"
new_card
rm -rf "${T:?}/state" "${T:?}/Photo/Library"; mkdir -p "$LIB"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --delete
check "
assert rc == 0 and o['deleted'] == 6, o
assert plain == ['.Spotlight-V100/store.db', 'DCIM/100CANON/MVI_0004.MP4', 'DCIM/CANONMSC/M0100.CTG', 'MISC/thumbs/T0001.JPG', 'System Volume Information/x.CR2'], card
assert lib == $RAW_FILES
"
stop_server
echo "::endgroup::"

echo "::group::Immich 4 (no device fields), a strict Immich 4, and an upload that goes missing"
for version in 4 4-strict; do
  new_world
  start_server --immich-version "$version"
  tool --import "$T/card" --library "$LIB" --immich "$URL/api/" --immich-key secret
  check "assert rc == 0 and counts == {'imported': 4, 'uploaded': 2, 'ignored': 2} and len(immich['assets']) == 2, ('$version', counts, o)"
  stop_server
done
new_world
start_server --lose-uploads
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "
assert rc == 1 and counts.get('failed') == 2 and counts.get('imported') == 4, counts
assert 'sent again next time' in by('DCIM/100CANON/IMG_0001.JPG', 'detail')
assert by('DCIM/100CANON/IMG_0001.JPG', 'verified') is False
"
stop_server
echo "::endgroup::"

echo "::group::keys Immich refuses"
new_world
start_server
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key wrong
check "
assert rc == 1 and counts == {'imported': 4, 'failed': 2, 'ignored': 2}, counts
assert 'refused the API key' in by('DCIM/100CANON/IMG_0001.JPG', 'detail'), o
assert immich['calls']['upload'] == 0
"
tool --import "$T/card" --library "$LIB" --immich "$URL"
check "assert rc == 1 and \"Immich isn't set up\" in by('DCIM/100CANON/IMG_0001.JPG', 'detail'), o"
stop_server
start_server --read-only-key
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 1 and 'asset.upload' in by('DCIM/100CANON/IMG_0001.JPG', 'detail'), o"
stop_server
echo "::endgroup::"

echo "::group::pictures go to Immich several at a time, and the library takes several copies at once"
# Each upload takes this stand-in 0.3 s to file, as a real Immich takes a moment for each
# picture. One at a time, twelve pictures wait that out twelve times over.
picture_card 12 300000
start_server --upload-delay 0.3
t0=$(now_ms)
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --uploads 1
one_at_a_time=$(( $(now_ms) - t0 ))
check "
assert rc == 0 and counts == {'imported': 1, 'uploaded': 12}, (rc, counts)
assert immich['most_at_once'] == 1, immich['most_at_once']
"
stop_server
picture_card 12 300000
start_server --upload-delay 0.3
t0=$(now_ms)
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
several=$(( $(now_ms) - t0 ))
echo "twelve pictures, one at a time: ${one_at_a_time} ms; four at a time: ${several} ms"
check "
assert rc == 0 and counts == {'imported': 1, 'uploaded': 12}, (rc, counts)
assert all(r['verified'] for r in o['results']), o['results']
assert len(immich['assets']) == 12 and immich['calls']['upload'] == 12, immich['calls']
assert 2 <= immich['most_at_once'] <= 4, ('several uploads at once, and no more than four', immich['most_at_once'])
assert all(same('card/DCIM/100CANON/' + a['name'], 'immich/' + a['sha1'] + '-' + a['name']) for a in immich['assets']), 'each upload is its picture'
assert $several < $one_at_a_time * 0.7, ('four at a time should be well ahead of one at a time', $several, $one_at_a_time)
"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --delete
check "assert rc == 0 and counts == {'present': 13} and o['deleted'] == 13, (counts, o.get('deleted'))"
stop_server
# The setting, as the app writes it.
picture_card 6 100000
start_server --upload-delay 0.3
mkdir -p "$T/state"
echo '{"parallelUploads": 2, "parallelCopies": 2}' > "$T/state/settings.json"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and counts == {'imported': 1, 'uploaded': 6} and immich['most_at_once'] == 2, (counts, immich['most_at_once'])"
stop_server
# A card of RAW files, three at a time, comes out as it does one at a time.
for copies in 1 3; do
  new_world
  for n in 1 2 3 4 5 6 7; do cp "$T/card/DCIM/100CANON/IMG_0001.CR3" "$T/card/DCIM/100CANON/COPY_$n.CR3"; printf '%s' "$n" >> "$T/card/DCIM/100CANON/COPY_$n.CR3"; done
  tool --import "$T/card" --library "$LIB" --copies "$copies"
  check "
assert rc == 0 and counts == {'imported': 11, 'ignored': 4}, ($copies, counts)
assert len(lib) == 11 and not any('.hfpart' in p for p in lib), lib
assert all(same('card/DCIM/100CANON/COPY_%d.CR3' % n, 'Photo/Library/2026/1205/COPY_%d.CR3' % n) for n in range(1, 8))
"
done
echo "::endgroup::"

echo "::group::uploads that are cut off are sent again, without a word"
# The connection breaks while Immich answers…
picture_card 6 400000
start_server --break-answers 2
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "
assert rc == 0 and not o['stopped'] and counts == {'imported': 1, 'uploaded': 6}, (rc, counts, o['log'])
assert all(r['verified'] for r in o['results']), o['results']
assert immich['calls']['cut'] == 2 and immich['calls']['upload'] == 8 and len(immich['assets']) == 6, immich['calls']
"
stop_server
# …or so that only half of an answer arrives, with Immich having taken the picture: it is
# asked about again, found there by its checksum, and not sent a second time.
picture_card 6 400000
start_server --garble-answers 2
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "
assert rc == 0 and not o['stopped'] and counts == {'imported': 1, 'uploaded': 4, 'present': 2}, (rc, counts, o['log'])
assert all(r['verified'] for r in o['results']), o['results']
assert immich['calls']['upload'] == 6 and len(immich['assets']) == 6, ('nothing is uploaded twice', immich['calls'])
assert sum('couldn\x27t be read' in line for line in o['log']) == 2, o['log']
"
stop_server
# …or half-way through the upload itself. (On a Mac only: elsewhere the networking
# library quietly sends such an upload again by itself, and waits a minute doing it.)
if [[ "$(uname)" == "Darwin" ]]; then
  picture_card 6 400000
  start_server --drop-uploads 2
  tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
  check "
assert rc == 0 and not o['stopped'] and counts == {'imported': 1, 'uploaded': 6}, (rc, counts, o['log'])
assert all(r['verified'] for r in o['results']), o['results']
assert immich['calls']['cut'] == 2 and immich['calls']['upload'] == 8 and len(immich['assets']) == 6, immich['calls']
"
  stop_server
fi
# A proxy in front of Immich says 503 while Immich restarts: sent again, like a dropped connection.
picture_card 6 100000
start_server --unavailable 3
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "
assert rc == 0 and counts == {'imported': 1, 'uploaded': 6} and all(r['verified'] for r in o['results']), (rc, counts, o['log'])
assert immich['calls']['upload'] == 9 and len(immich['assets']) == 6, immich['calls']
"
stop_server
# Cut off every time: after a few quiet tries the question is put (here: stop).
picture_card 3 400000
start_server --break-answers 1000
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --uploads 1
check "
assert rc == 1 and not o['stopped'] and 'Immich' in o['problem'], o
assert immich['calls']['upload'] == 4 and len(immich['assets']) == 0, ('four tries at the first picture, then the question', immich['calls'])
assert counts == {'imported': 1, 'skipped': 3}, counts
"
stop_server
echo "::endgroup::"

echo "::group::Immich goes away in the middle of an import: it is waited for, and the import goes on"
picture_card 10 300000
start_server --upload-delay 0.4
tool_start --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --uploads 2 --reconnect 30
sleep 1.3
stop_server
sleep 3
restart_server
tool_wait
check "
assert rc == 0 and not o['stopped'], (rc, o)
assert counts.get('uploaded', 0) + counts.get('present', 0) == 10 and counts.get('imported') == 1, counts
assert all(r['verified'] for r in o['results']), o['results']
assert len(immich['assets']) == 10, len(immich['assets'])
assert any('Immich answers again.' in line for line in o['log']), o['log']
"
stop_server
# It stays away: after the wait, what is left is held (when that is the answer), and what was
# sent but never confirmed is not called safe.
picture_card 10 300000
start_server --upload-delay 0.4
tool_start --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --uploads 2 --reconnect 1 --hold-if-unreachable
sleep 1.3
stop_server
tool_wait
check "
assert rc == 0 and not o['stopped'], (rc, o)
assert counts.get('held', 0) >= 1 and counts.get('uploaded', 0) + counts.get('held', 0) == 10, counts
assert not any(r['verified'] for r in o['results'] if r['outcome'] in ('uploaded', 'held')), 'nothing unconfirmed may be deleted from the card'
assert len([p for p in hold if p.startswith('Immich/')]) == counts['held'], hold
"
# …and with the server back, the same card again settles every picture, each once.
restart_server
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and counts.get('held', 0) + counts.get('present', 0) == 11, counts"
tool --deliver --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and o['stillHeld'] == 0 and hold == [] and len(immich['assets']) == 10, (o['counts'], hold, len(immich['assets']))"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and counts == {'present': 11} and all(r['verified'] for r in o['results']), counts"
stop_server
echo "::endgroup::"

echo "::group::this computer sleeps in the middle of the uploads: they are cut, and sent again on waking"
picture_card 6 300000
start_server --upload-delay 1.5
echo 0 > "$T/asleep"
tool_start --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --uploads 2 --asleep-file "$T/asleep"
sleep 1.0
echo 900 > "$T/asleep"   # fifteen minutes pass, as far as the import can tell
tool_wait
check "
assert rc == 0 and not o['stopped'] and counts.get('uploaded', 0) + counts.get('present', 0) == 6, (rc, counts, o['log'])
assert all(r['verified'] for r in o['results']), o['results']
assert len(immich['assets']) == 6, len(immich['assets'])
assert sum('This Mac slept (about 15 min)' in line for line in o['log']) == 1, o['log']
assert any('cut off when this Mac went to sleep' in line for line in o['log']), o['log']
"
stop_server
echo "::endgroup::"

echo "::group::the Test for Immich (the settings' button), as --immich-check"
new_world
for version in 3 4 4-strict; do
  start_server --immich-version "$version"
  tool --immich-check --immich "$URL" --immich-key secret
  check "
assert rc == 0 and o['ok'] is True and o['version'] == '${version:0:1}.2.1' and o['address'] == '$URL', o
assert immich['calls']['ping'] == 1 and immich['calls']['check'] == 1, immich['calls']
assert immich['calls']['empty_check'] == 0, 'a real Immich answers 500 to a duplicate check with nothing in it'
assert immich['assets'] == [] and immich['calls']['upload'] == 0, 'the test uploads nothing'
"
  stop_server
done
start_server
tool --immich-check --immich "$URL" --immich-key wrong
check "assert rc == 1 and o['ok'] is False and 'refused the API key' in o['error'], o"
tool --immich-check --immich "$URL"
check "assert rc == 1 and 'No API key' in o['error'], o"
tool --immich-check
check "assert rc == 1 and 'No Immich address' in o['error'], o"
tool --immich-check --immich "http://" --immich-key secret
check "assert rc == 1 and \"isn't an address\" in o['error'], o"
stop_server
start_server --read-only-key
tool --immich-check --immich "$URL" --immich-key secret
check "assert rc == 1 and 'asset.upload' in o['error'], o"
stop_server
tool --immich-check --immich "http://127.0.0.1:9" --immich-key secret
check "assert rc == 1 and 'reach Immich' in o['error'], o"
echo "::endgroup::"

echo "::group::Hyperfocal that can't be told doesn't fail the import"
new_world
start_server --password hunter2
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hyperfocal "$URL" --hyperfocal-password nope
check "assert rc == 0 and not o['rescanAsked'] and 'refused the password' in o['rescanProblem'] and counts['imported'] == 4, o"
new_world
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hyperfocal "$URL"
check "assert rc == 0 and 'asks for its password' in o['rescanProblem'], o"
new_world
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hyperfocal "http://127.0.0.1:9"
check "
assert rc == 0 and \"Couldn't reach Hyperfocal\" in o['rescanProblem'], o
# …and a Hyperfocal that can't be asked to check the copies doesn't either: they are read back.
assert counts['imported'] == 4 and o['readBack'] == 4 and o['checkedOnServer'] == 0, (counts, o['readBack'], o['checkedOnServer'])
assert any(\"Hyperfocal couldn't be asked to check copies\" in l and 'read back over the network instead' in l for l in o['log']), o['log'][:4]
"
stop_server
echo "::endgroup::"

echo "::group::Hyperfocal checks each copy where it lies: no copy is read back"
new_world
start_server --password hunter2 --library "$LIB"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hyperfocal "$URL" --hyperfocal-password hunter2
check "
print([l for l in o['log'] if 'Hyperfocal' in l or l.startswith('Speeds')])
assert rc == 0 and counts == {'imported': 4, 'uploaded': 2, 'ignored': 2}, counts
assert o['checkedOnServer'] == 4 and o['readBack'] == 0, (o['checkedOnServer'], o['readBack'])
assert all(r['verified'] for r in o['results'] if r['outcome'] in ('imported', 'uploaded')), o['results']
assert lib == $RAW_FILES, lib   # (and so the small file left to see whether Hyperfocal looks here is gone again)
assert same('card/DCIM/100CANON/IMG_0001.CR3', 'Photo/Library/2026/1205/IMG_0001.CR3') and same('card/DCIM/100RICOH/R0000001.DNG', 'Photo/Library/2026/GRIII/12/R0000001.DNG')
asked = immich['checksums']
assert len(asked) == 5 and all(st == 200 for _, st in asked), asked   # the look for the library, then the four copies
assert asked[0][0].startswith('.hyperfocal-import.'), asked
assert sorted(os.path.dirname(p) for p, _ in asked[1:]) == ['2026/1205', '2026/1205', '2026/1206', '2026/GRIII/12'], asked
assert all(os.path.basename(p).startswith('.') and p.endswith('.hfpart') for p, _ in asked), asked
assert immich['calls']['login'] == 1 and o['rescanAsked'], immich['calls']   # one sign-in for the look, the checks and the rescan
assert any(l.startswith('Hyperfocal checks each copy where it lies') for l in o['log']), o['log'][:4]
"
asked_before=$(curl -fsS "$URL/__state" | python3 -c 'import json, sys; print(len(json.load(sys.stdin)["checksums"]))')
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hyperfocal "$URL" --hyperfocal-password hunter2
check "
assert rc == 0 and counts == {'present': 6, 'ignored': 2} and lib == $RAW_FILES, (counts, lib)
assert len(immich['checksums']) == $asked_before + 1, 'the card again: the look for the library, and no copy to ask about'
"

echo "— a photo whose name begins with an underscore (a Canon set to Adobe RGB)"
rm -rf "${T:?}/adobe"
build/core-tests --make-mixed-card "$T/adobe" 2 300000 1 1000
mv "$T/adobe/DCIM/100CANON/R6_0001.CR3" "$T/adobe/DCIM/100CANON/_MG_0001.CR3"
tool --import "$T/adobe" --library "$LIB" --hyperfocal "$URL" --hyperfocal-password hunter2
check "
assert rc == 0 and counts.get('imported') == 2 and o['checkedOnServer'] == 2 and o['readBack'] == 0, (counts, o['checkedOnServer'], o['readBack'])
assert '2026/1205/_MG_0001.CR3' in lib and not any('hfpart' in p for p in lib), lib
names = [os.path.basename(p) for p, st in immich['checksums'] if st == 200]
assert any(n.startswith('.hf_MG_0001.CR3.') for n in names) and not any(n.startswith('._') for n in names), names
"

echo "— held on this Mac, then delivered: checked on the server too"
new_world
tool --import "$T/card" --library "$LIB" --hold
check "assert rc == 0 and counts == {'held': 4, 'ignored': 4} and lib == [], (counts, lib)"
tool --deliver --library "$LIB" --hyperfocal "$URL" --hyperfocal-password hunter2
check "
assert rc == 0 and counts.get('imported') == 4 and o['checkedOnServer'] == 4 and o['readBack'] == 0, (counts, o['checkedOnServer'], o['readBack'])
assert lib == $RAW_FILES, lib
"

echo "— --read-back: Hyperfocal isn't asked, and every copy is read back"
new_world
asked_before=$(curl -fsS "$URL/__state" | python3 -c 'import json, sys; print(len(json.load(sys.stdin)["checksums"]))')
tool --import "$T/card" --library "$LIB" --hyperfocal "$URL" --hyperfocal-password hunter2 --read-back
check "
assert rc == 0 and counts.get('imported') == 4 and o['readBack'] == 4 and o['checkedOnServer'] == 0, (counts, o['readBack'])
assert len(immich['checksums']) == $asked_before and o['rescanAsked'], 'not asked about any copy, and still told about the new photos'
"
stop_server

echo "— Hyperfocal looks at the folder above the library: the copies are found there"
new_world
start_server --library "$T/Photo"
tool --import "$T/card" --library "$LIB" --hyperfocal "$URL" --hyperfocal-folder Library
check "
assert rc == 0 and counts.get('imported') == 4 and o['checkedOnServer'] == 4 and o['readBack'] == 0, (counts, o['checkedOnServer'], o['readBack'])
assert len(immich['checksums']) == 5 and all(p.startswith('Library/') and st == 200 for p, st in immich['checksums']), immich['checksums']
assert lib == $RAW_FILES, lib
"
stop_server

echo "— Hyperfocal looks at another folder altogether: it says so, and the copies are read back"
new_world
mkdir -p "$T/elsewhere"
start_server --library "$T/elsewhere"
tool --import "$T/card" --library "$LIB" --hyperfocal "$URL"
check "
assert rc == 0 and counts.get('imported') == 4 and o['checkedOnServer'] == 0 and o['readBack'] == 4, (counts, o['checkedOnServer'], o['readBack'])
assert all(r['verified'] for r in o['results'] if r['outcome'] == 'imported')
assert any(\"Hyperfocal doesn't see the library folder\" in l and 'read back over the network instead' in l for l in o['log']), o['log'][:4]
assert [st for _, st in immich['checksums']] == [404], immich['checksums']   # only the look for the library
assert lib == $RAW_FILES and tree('elsewhere') == [], (lib, tree('elsewhere'))
"
stop_server

echo "— a Hyperfocal from before it could: the copies are read back"
new_world
start_server
tool --import "$T/card" --library "$LIB" --hyperfocal "$URL"
check "
assert rc == 0 and counts.get('imported') == 4 and o['checkedOnServer'] == 0 and o['readBack'] == 4, (counts, o['readBack'])
assert any(\"doesn't check copies yet\" in l for l in o['log']) and immich['checksums'] == [] and lib == $RAW_FILES, (o['log'][:4], immich['checksums'], lib)
"
stop_server

echo "— checksums that aren't the original's: those copies are read back to see, and pass"
new_world
start_server --library "$LIB" --wrong-checksums 2
tool --import "$T/card" --library "$LIB" --hyperfocal "$URL" --copies 1
check "
assert rc == 0 and counts.get('imported') == 4 and o['checkedOnServer'] == 2 and o['readBack'] == 2, (counts, o['checkedOnServer'], o['readBack'])
assert all(r['verified'] for r in o['results'] if r['outcome'] == 'imported') and lib == $RAW_FILES
assert len([l for l in o['log'] if \"isn't the original's\" in l]) == 2 and not any('in a row' in l for l in o['log']), o['log']
assert same('card/DCIM/100CANON/IMG_0001.CR3', 'Photo/Library/2026/1205/IMG_0001.CR3') and same('card/DCIM/100CANON/IMG_0003.CR3', 'Photo/Library/2026/1206/IMG_0003.CR3')
"
stop_server

echo "— a Hyperfocal that can't read the copies: after three it is no longer asked"
new_world
rm -rf "${T:?}/six"
build/core-tests --make-mixed-card "$T/six" 6 200000 1 1000
start_server --library "$LIB" --no-checksums 99
tool --import "$T/six" --library "$LIB" --hyperfocal "$URL" --copies 1
check "
assert rc == 0 and counts.get('imported') == 6 and o['checkedOnServer'] == 0 and o['readBack'] == 6, (counts, o['checkedOnServer'], o['readBack'])
assert all(r['verified'] for r in o['results'] if r['outcome'] == 'imported')
assert [st for _, st in immich['checksums']] == [200, 500, 500, 500], immich['checksums']
assert len([l for l in o['log'] if \"couldn't vouch for 3 copies in a row\" in l]) == 1, o['log']
for n in range(1, 7):
    assert same('six/DCIM/100CANON/R6_%04d.CR3' % n, 'Photo/Library/2026/1205/R6_%04d.CR3' % n), n
"
stop_server
echo "— the Test for Hyperfocal (the settings' button), as --hyperfocal-check"
new_world
start_server --password hunter2 --library "$LIB"
tool --hyperfocal-check --library "$LIB" --hyperfocal "$URL" --hyperfocal-password hunter2
check "
print(o)
assert rc == 0 and o['ok'] and o['version'] == '0.5.0' and o['checksCopies'] is True and 'why' not in o, o
assert 'checks each copy on the server' in o['said'] and lib == [], (o, lib)   # nothing is left in the library
"
tool --hyperfocal-check --library "$LIB" --hyperfocal "$URL" --hyperfocal-password nope
check "assert rc == 1 and not o['ok'] and 'refused the password' in o['error'], o"
tool --hyperfocal-check --library "$LIB" --hyperfocal "$URL" --hyperfocal-password hunter2 --read-back
check "assert rc == 0 and o['ok'] and 'checksCopies' not in o and o['said'] == 'Hyperfocal 0.5.0 answers.', o"
tool --hyperfocal-check --library "$T/Photo/Missing" --hyperfocal "$URL" --hyperfocal-password hunter2
check "assert rc == 0 and o['ok'] and 'checksCopies' not in o and 'once the library is connected' in o['said'], o"
tool --hyperfocal-check --library "$LIB"
check "assert rc == 1 and 'No Hyperfocal address' in o['error'], o"
tool --hyperfocal-check --library "$LIB" --hyperfocal "http://127.0.0.1:9"
check "assert rc == 1 and \"Couldn't reach Hyperfocal\" in o['error'], o"
stop_server
mkdir -p "$T/elsewhere"
start_server --library "$T/elsewhere"
tool --hyperfocal-check --library "$LIB" --hyperfocal "$URL"
check "
assert rc == 0 and o['ok'] and o['checksCopies'] is False and \"doesn't see the library folder\" in o['why'], o
assert 'read back over the network instead' in o['said'] and lib == [], (o, lib)
"
stop_server
start_server
tool --hyperfocal-check --library "$LIB" --hyperfocal "$URL"
check "assert rc == 0 and o['ok'] and o['checksCopies'] is False and \"doesn't check copies yet\" in o['why'], o"
stop_server
echo "::endgroup::"

echo "::group::JPEGs go first, and only the RAW files held"
new_world
start_server
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret
check "
assert rc == 0 and counts == {'imported': 4, 'uploaded': 2, 'ignored': 2}, counts
said = [line.split()[0] for line in o['log'] if line.startswith(('uploaded ', 'imported '))]
assert said == ['uploaded'] * 2 + ['imported'] * 4, said
"
stop_server
new_world
start_server
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hold-raw
check "
assert rc == 0 and counts == {'held': 4, 'uploaded': 2, 'ignored': 2} and lib == [] and hold == $RAW_FILES, (counts, lib, hold)
assert all(r['verified'] == (r['outcome'] == 'uploaded') for r in o['results']), 'only what is in Immich may be deleted from the card'
"
tool --deliver --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and counts == {'imported': 4} and hold == [] and lib == $RAW_FILES, (counts, hold, lib)"
stop_server
# Slow while the pictures go up: the RAW file is held, and every picture still goes to Immich.
picture_card 6 4000000
start_server --upload-delay 0.2
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hold-raw-if-slow --slow-rate 1e15 --slow-after 0 --slow-left 0 --uploads 2
check "
assert rc == 0 and counts == {'held': 1, 'uploaded': 6} and lib == [] and len(immich['assets']) == 6, (counts, lib, o['log'])
"
stop_server
picture_card 6 4000000
start_server --upload-delay 0.2
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hold-if-slow --slow-rate 1e15 --slow-after 0 --slow-left 0 --uploads 2
check "
assert rc == 0 and counts['held'] >= 2 and counts['held'] + counts['uploaded'] == 7 and lib == [], (counts, lib)
"
stop_server
echo "::endgroup::"

echo "::group::servers that can't be reached: stop, or hold on this Mac and deliver later"
new_world
tool --import "$T/card" --library "$T/Photo/Missing" --immich "http://127.0.0.1:9" --immich-key secret
check "
assert rc == 1 and o['stopped'] and \"couldn't be reached\" in o['problem'], o
assert counts == {'skipped': 6, 'ignored': 2} and lib == [] and hold == [], (counts, lib, hold)
"
tool --import "$T/card" --library "$LIB" --immich "http://127.0.0.1:9" --immich-key secret
check "
assert rc == 1 and not o['stopped'] and 'Immich' in o['problem'], o
assert counts == {'imported': 4, 'skipped': 2, 'ignored': 2}, counts   # the RAW files still went
"
new_world
tool --import "$T/card" --library "$T/Photo/Missing" --immich "http://127.0.0.1:9" --immich-key secret --hold-if-unreachable
check "
assert rc == 0 and not o['stopped'] and counts == {'held': 6, 'ignored': 2}, (rc, counts)
assert hold == ['2026/1205/IMG_0001.CR3', '2026/1205/IMG_0002.CR3', '2026/1206/IMG_0003.CR3', '2026/GRIII/12/R0000001.DNG', 'Immich/IMG_0001.JPG', 'Immich/R0000001.JPG'], hold
assert not any(r['verified'] for r in o['results']), 'held photos are not safe to delete from the card'
assert lib == []
"
tool --import "$T/card" --library "$T/Photo/Missing" --immich "http://127.0.0.1:9" --immich-key secret --hold-if-unreachable --delete
check "assert rc == 0 and o['deleted'] == 0 and len(card) == 12, (o, card)"
tool --deliver --library "$T/Photo/Missing" --immich "http://127.0.0.1:9" --immich-key secret
check "assert rc == 1 and o['stillHeld'] == 6 and len(hold) == 6, o"
start_server --password hunter2
tool --deliver --library "$LIB" --immich "$URL" --immich-key secret --hyperfocal "$URL" --hyperfocal-password hunter2
check "
assert rc == 0 and counts == {'imported': 4, 'uploaded': 2} and o['stillHeld'] == 0, (rc, counts, o)
assert lib == $RAW_FILES and hold == [], (lib, hold)
assert same('card/DCIM/100CANON/IMG_0002.CR3', 'Photo/Library/2026/1205/IMG_0002.CR3')
assert sorted(a['name'] for a in immich['assets']) == ['IMG_0001.JPG', 'R0000001.JPG']
assert next(a for a in immich['assets'] if a['name'] == 'IMG_0001.JPG')['fields']['fileCreatedAt'] == '2026-12-05T14:03:22.000Z'
assert o['rescanAsked'] and immich['rescans'] == [{}]
"
tool --deliver --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and o['results'] == [] and o['stillHeld'] == 0, o"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --delete
check "assert rc == 0 and counts == {'present': 6, 'ignored': 2} and o['deleted'] == 6, (counts, o)   # delivered, so now they may go"
stop_server
echo "::endgroup::"

echo "::group::--hold: always to this Mac first"
new_world
start_server
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hold
check "assert rc == 0 and counts == {'held': 6, 'ignored': 2} and lib == [] and immich['assets'] == [] and len(hold) == 6, (counts, lib, hold)"
tool --plan "$T/card" --library "$LIB" --hold
check "assert o['counts'] == {'held': 6, 'ignored': 2}, o['counts']"
tool --deliver --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and counts == {'imported': 4, 'uploaded': 2} and hold == [] and lib == $RAW_FILES, (counts, hold, lib)"
stop_server
echo "::endgroup::"

echo "::group::sidecars (.xmp, .dop) go with their photos"
new_world
echo -n "dxo edits" > "$T/card/DCIM/100CANON/IMG_0001.CR3.dop"
echo -n "lightroom" > "$T/card/DCIM/100CANON/IMG_0001.xmp"
echo -n "orphan" > "$T/card/DCIM/100CANON/IMG_0099.xmp"
tool --plan "$T/card" --library "$LIB"
check "
plan = {f['name']: f for f in o['files']}
assert plan['IMG_0001.CR3']['sidecars'] == ['IMG_0001.CR3.dop', 'IMG_0001.xmp'], plan['IMG_0001.CR3']
assert 'IMG_0001.CR3.dop' not in plan and plan['IMG_0099.xmp']['plan'] == 'ignored', 'a sidecar is part of its photo; one without a photo stays'
"
tool --import "$T/card" --library "$LIB" --delete
check "
assert rc == 0 and counts.get('imported') == 4 and o['sidecars'] == 2, (counts, o['sidecars'])
assert '2026/1205/IMG_0001.CR3.dop' in lib and '2026/1205/IMG_0001.xmp' in lib, lib
assert open(os.path.join(T, 'Photo/Library/2026/1205/IMG_0001.CR3.dop')).read() == 'dxo edits'
assert o['deleted'] == 4 and o['deletedSidecars'] == 2, (o['deleted'], o['deletedSidecars'])
assert 'DCIM/100CANON/IMG_0099.xmp' in plain and not any(p.endswith(('IMG_0001.CR3.dop', 'IMG_0001.xmp')) for p in plain), plain
"
echo "— with --no-sidecars they stay behind"
new_world
echo -n "dxo" > "$T/card/DCIM/100CANON/IMG_0002.CR3.dop"
tool --import "$T/card" --library "$LIB" --no-sidecars
check "assert rc == 0 and o['sidecars'] == 0 and not any(p.endswith('.dop') for p in lib), lib"
echo "— held, edited while held, then delivered"
new_world
echo -n "dxo" > "$T/card/DCIM/100CANON/IMG_0003.CR3.dop"
tool --import "$T/card" --library "$LIB" --hold
check "assert rc == 0 and '2026/1206/IMG_0003.CR3.dop' in hold, hold"
echo -n "edited later" > "$T/hold/2026/1206/IMG_0003.xmp"
tool --deliver --library "$LIB"
check "
assert rc == 0 and counts.get('imported') == 4 and o['sidecars'] == 2, (counts, o['sidecars'])
assert '2026/1206/IMG_0003.CR3.dop' in lib and '2026/1206/IMG_0003.xmp' in lib and not any(p.startswith('2026/') for p in hold), (lib, hold)
"
echo "::endgroup::"

echo "::group::pictures rated in the camera become favorites in Immich"
# (On the card IMG_0001 has three stars, and R0000001 has none.)
for version in 3 4 4-strict; do
  new_world
  start_server --immich-version "$version"
  tool --plan "$T/card" --library "$LIB" --immich "$URL" --favorites 3
  check "assert {f['name']: f['favorite'] for f in o['files'] if f['plan'] == 'upload'} == {'IMG_0001.JPG': True, 'R0000001.JPG': False}, o['files']"
  tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --favorites 3
  check "
assert rc == 0 and counts == {'imported': 4, 'uploaded': 2, 'ignored': 2} and o['favorites'] == 1, ('$version', counts, o)
assert {a['name']: a['fields'].get('isFavorite') for a in immich['assets']} == {'IMG_0001.JPG': 'true', 'R0000001.JPG': None}, immich['assets']
assert by('DCIM/100CANON/IMG_0001.JPG', 'favorite') is True and by('DCIM/100RICOH/R0000001.JPG', 'favorite') is False
assert any('1 picture uploaded as a favorite in Immich (3 stars and up)' in l for l in o['log']), o['log']
"
  stop_server
done
echo "— four stars asked for, or none: no favorites"
for least in 4 0; do
  new_world
  start_server
  tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --favorites "$least"
  check "assert rc == 0 and o['favorites'] == 0 and len(immich['assets']) == 2 and not any('isFavorite' in a['fields'] for a in immich['assets']), immich['assets']"
  stop_server
done
echo "— the setting made in the app; held first, then delivered"
new_world
start_server
mkdir -p "$T/state"
echo '{"favoriteFromStars": true, "favoriteStars": 2}' > "$T/state/settings.json"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --hold
check "assert rc == 0 and counts['held'] == 6 and immich['assets'] == [], counts"
tool --deliver --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and o['favorites'] == 1 and [a['name'] for a in immich['assets'] if a['fields'].get('isFavorite') == 'true'] == ['IMG_0001.JPG'], (o, immich['assets'])"
stop_server
echo "— protected in the camera, a GR III's pair and an R6's picture with too few stars; and the card can still be cleared"
lock() { if [[ "$(uname)" == Darwin ]]; then chflags uchg "$@"; else chmod a-w "$@"; fi; }
new_world
start_server
lock "$T/card/DCIM/100RICOH/R0000001.DNG" "$T/card/DCIM/100RICOH/R0000001.JPG" "$T/card/DCIM/100CANON/IMG_0001.JPG"
tool --import "$T/card" --library "$LIB" --immich "$URL" --immich-key secret --favorites 5 --favorite-protected --delete
check "
assert rc == 0 and o['favorites'] == 2 and sorted(a['name'] for a in immich['assets'] if a['fields'].get('isFavorite') == 'true') == ['IMG_0001.JPG', 'R0000001.JPG'], (o, immich['assets'])
assert any('(5 stars, or protected in the camera)' in l for l in o['log']), o['log']
assert o['deleted'] == 6 and o['notDeleted'] == [], o
"
stop_server
new_world
tool --plan "$T/card" --favorites 6
check "assert rc == 2 and '1 to 5' in o, o"
echo "::endgroup::"

echo "::group::settings made in the app apply to the command line"
new_world
start_server
mkdir -p "$T/state"
cat > "$T/state/settings.json" <<JSON
{"libraryPath": "$LIB", "immichURL": "$URL", "rules": {"defaultFolder": "{YYYY}/{YYYY}-{MM}-{DD}", "cameras": [{"match": "gr iii", "folder": "Ricoh/{YY}{MM}"}]}}
JSON
HFIMPORT_IMMICH_KEY=secret tool --import "$T/card"
check "
assert rc == 0 and counts == {'imported': 4, 'uploaded': 2, 'ignored': 2}, counts
assert lib == ['2026/2026-12-05/IMG_0001.CR3', '2026/2026-12-05/IMG_0002.CR3', '2026/2026-12-06/IMG_0003.CR3', 'Ricoh/2612/R0000001.DNG'], lib
"
stop_server
echo "::endgroup::"

if [[ -n "${HFIMPORT_SAMPLES:-}" && -n "$(find "$HFIMPORT_SAMPLES" -maxdepth 1 -type f ! -name '*.part' 2>/dev/null | head -1)" ]]; then
  echo "::group::real camera files from $HFIMPORT_SAMPLES"
  new_world
  rm -rf "${T:?}/card"; mkdir -p "$T/card/DCIM/100MIXED"
  find "$HFIMPORT_SAMPLES" -maxdepth 1 \( -type f -o -type l \) ! -name '*.part' -exec cp {} "$T/card/DCIM/100MIXED/" \;
  tool --import "$T/card" --library "$LIB"
  check "
print('  ', lib)
want = {'GR3.DNG': '2019/GRIII/04', 'GR3x.DNG': '2022/GRIII/05', 'R6.CR3': '2021/0512', 'R.CR3': '2021/0510', '5DSR.CR2': '2019/0122', '1DX.CR2': '2012/0906'}
have = {os.path.basename(p): os.path.dirname(p) for p in lib}
for name, folder in want.items():
    if os.path.exists(os.path.join(T, 'card/DCIM/100MIXED', name)):
        assert have.get(name) == folder, (name, have.get(name), folder)
        assert same('card/DCIM/100MIXED/' + name, 'Photo/Library/' + folder + '/' + name)
assert counts.get('failed', 0) == 0 and counts.get('imported', 0) == len(lib) and len(lib) >= 1, counts
"
  echo "::endgroup::"
fi

echo "✓ check.sh passed ($BIN)"
