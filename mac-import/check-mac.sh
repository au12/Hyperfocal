#!/bin/bash
# Checks the parts of the built app that only exist on a Mac and that check.sh can't
# reach: a card as macOS mounts one (a FAT disk image), a HEIF picture read through
# ImageIO, and, with SHARE=1, the library on a share that is mounted, dropped, mounted
# again (by an import, and by a link from Hyperfocal), whose copies a stand-in Hyperfocal
# checks where they lie, and that stops answering (this Mac's own file sharing with
# guest access; needs sudo). Run after test.sh and build.sh.
#
#   HFIMPORT_FULL_SAMPLE=whole-raw-file ./check-mac.sh      (see Tests/samples.sh)
#   SHARE=1 ./check-mac.sh
set -euo pipefail
cd "$(dirname "$0")"
BIN="$PWD/build/Hyperfocal Import.app/Contents/MacOS/HyperfocalImport"
[[ -x "$BIN" ]] || { echo "Build first (build.sh)." >&2; exit 1; }
[[ -x build/core-tests ]] || { echo "Run test.sh first: it builds the card maker." >&2; exit 1; }

T="$(mktemp -d)"
MOUNT=""
SERVER_PID=""
HF_PID=""
SHARE_NAME="HFImportCheck$$"
SHARED=""
AGENT_ON=""
cleanup() {
  if [[ -n "$AGENT_ON" ]]; then
    HFIMPORT_NO_KEYCHAIN=1 "$BIN" --open-on-insert off >/dev/null 2>&1 || true
    pkill -x HyperfocalImport 2>/dev/null || true
  fi
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  [[ -n "$HF_PID" ]] && kill "$HF_PID" 2>/dev/null || true
  [[ -n "$MOUNT" ]] && hdiutil detach "$MOUNT" -force >/dev/null 2>&1 || true
  if [[ -n "$SHARED" ]]; then
    umount -f "/Volumes/$SHARE_NAME" 2>/dev/null || true
    sudo sharing -r "$SHARE_NAME" 2>/dev/null || true
    # (sudo: what the guest wrote through the share isn't this user's to delete)
    sudo rm -rf "/Users/Shared/${SHARE_NAME:?}"
  fi
  rm -rf "${T:?}"
}
trap cleanup EXIT

tool() {
  set +e
  OUT=$(HFIMPORT_NO_KEYCHAIN=1 "$BIN" --state "$T/state" --zone UTC --hold-folder "$T/hold" "$@")
  RC=$?
  set -e
}
# The same in the background, for a check that does something to the server meanwhile.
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
# check 'python over o (the tool's JSON), rc and tree(folder)'
check() {
  python3 - "$OUT" "$RC" "$T" "$1" <<'PY'
import json, os, sys
o = json.loads(sys.argv[1]) if sys.argv[1].strip()[:1] in ("{", "[") else sys.argv[1]
rc, T, code = int(sys.argv[2]), sys.argv[3], sys.argv[4]
def tree(d):
    base = d if d.startswith("/") else os.path.join(T, d)
    out = []
    for root, dirs, files in os.walk(base):
        for f in files:
            out.append(os.path.relpath(os.path.join(root, f), base))
    return sorted(out)
try:
    exec(code)
except AssertionError as e:
    print("CHECK FAILED:", code.strip())
    print("  ", e)
    print("  rc =", rc)
    print("  output:", o if isinstance(o, str) else json.dumps(o, indent=1)[:4000])
    sys.exit(1)
PY
}

build/core-tests --make-card "$T/src"
mkdir -p "$T/Photo/Library"
LIB="$T/Photo/Library"

echo "::group::a card as macOS mounts it (FAT disk image)"
hdiutil create -quiet -size 48m -fs "MS-DOS FAT32" -volname HFCARD "$T/card.dmg"
MOUNT=$(hdiutil attach "$T/card.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
echo "mounted at $MOUNT"
[[ -d "$MOUNT" ]]
cp -R "$T/src/DCIM" "$MOUNT/"
# A RAW file with nothing readable in it: it is filed by the file's own date.
head -c 3000 /dev/urandom > "$MOUNT/DCIM/100CANON/NODATE.CR2"
touch -t 202311141000 "$MOUNT/DCIM/100CANON/NODATE.CR2"
if command -v SetFile >/dev/null 2>&1; then SetFile -d "11/14/2023 10:00:00" "$MOUNT/DCIM/100CANON/NODATE.CR2" || true; fi
ls -lU "$MOUNT/DCIM/100CANON" || true
# Protected in the camera: the card's own read-only mark, seen again after mounting it anew.
chflags uchg "$MOUNT/DCIM/100RICOH/R0000001.DNG" "$MOUNT/DCIM/100RICOH/R0000001.JPG"
hdiutil detach "$MOUNT" >/dev/null
MOUNT=$(hdiutil attach "$T/card.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
ls -lO "$MOUNT/DCIM/100RICOH"

set +e; OUT=$("$BIN" --volumes); RC=$?; set -e
check "
print(o)
mine = [v for v in o if v['path'] == '$MOUNT']
assert rc == 0 and len(mine) == 1 and mine[0]['card'] and not mine[0]['readOnly'], o
"
tool --plan "$MOUNT" --library "$LIB" --immich "http://127.0.0.1:9"
check "
assert rc == 0 and o['counts'] == {'copy': 5, 'upload': 2, 'ignored': 2}, o['counts']
plan = {f['name']: f for f in o['files']}
assert plan['IMG_0001.CR3']['detail'] == '2026/1205/IMG_0001.CR3' and plan['R0000001.DNG']['detail'] == '2026/GRIII/12/R0000001.DNG', plan
n = plan['NODATE.CR2']
print('undated file:', n['filed'], n['filedBy'], n['folder'])
assert n['filedBy'] in ('fileCreated', 'fileModified') and n['folder'] == '2023/1114', n
assert not any(f['name'].startswith('._') for f in o['files']), 'hidden twins must be skipped'
"
python3 Tests/mock_servers.py --port 0 --store "$T/immich" > "$T/port" &
SERVER_PID=$!
for _ in $(seq 100); do [[ -s "$T/port" ]] && break; sleep 0.1; done
URL="http://127.0.0.1:$(head -1 "$T/port")"
tool --import "$MOUNT" --library "$LIB" --immich "$URL" --immich-key secret --favorite-protected --delete
check "
assert o['favorites'] == 1 and [a['name'] for a in immich['assets'] if a['fields'].get('isFavorite') == 'true'] == ['R0000001.JPG'], (o, immich)
assert rc == 0 and o['counts'] == {'imported': 5, 'uploaded': 2, 'ignored': 2}, o['counts']
assert o['deleted'] == 7 and o['notDeleted'] == [], o
left = [p for p in tree('$MOUNT') if not any(part.startswith('.') for part in p.split('/'))]
print('left on the card:', left)
assert sorted(os.path.basename(p) for p in left) == ['M0100.CTG', 'MVI_0004.MP4'], left
lib = tree('Photo/Library')
assert lib == ['2023/1114/NODATE.CR2', '2026/1205/IMG_0001.CR3', '2026/1205/IMG_0002.CR3', '2026/1206/IMG_0003.CR3', '2026/GRIII/12/R0000001.DNG'], lib
"
tool --import "$MOUNT" --library "$LIB" --immich "$URL" --immich-key secret
check "assert rc == 0 and o['counts'] == {'ignored': 2}, o['counts']"
hdiutil detach "$MOUNT" >/dev/null
MOUNT=""
echo "::endgroup::"

echo "::group::a full card, several files at a time: three copies and four uploads at once, read off a card image"
build/core-tests --make-mixed-card "$T/full" 12 8000000 12 3000000
hdiutil create -quiet -size 200m -fs "MS-DOS FAT32" -volname HFFULL "$T/full.dmg"
MOUNT=$(hdiutil attach "$T/full.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
cp -R "$T/full/DCIM" "$MOUNT/"
mkdir -p "$T/Photo/Full"
tool --import "$MOUNT" --library "$T/Photo/Full" --immich "$URL" --immich-key secret
check "
print(o.get('speeds'))
print([l for l in o['log'] if l.startswith('Speeds')])
assert rc == 0 and o['counts'] == {'imported': 12, 'uploaded': 12}, (rc, o['counts'])
assert all(r['verified'] for r in o['results']), [r for r in o['results'] if not r['verified']]
lib = tree('Photo/Full')
assert len(lib) == 12 and not any('.hfpart' in p for p in lib), lib
for n in range(1, 13):
    name = 'R6_%04d.CR3' % n
    assert open(os.path.join(T, 'full/DCIM/100CANON', name), 'rb').read() == open(os.path.join(T, 'Photo/Full/2026/1205', name), 'rb').read(), name
"
state=$(curl -fsS "$URL/__state")
python3 - "$state" <<'PY'
import json, sys
s = json.loads(sys.argv[1])
print("uploads at once:", s["most_at_once"], "| calls:", s["calls"])
assert 2 <= s["most_at_once"] <= 4, s["most_at_once"]
PY
tool --import "$MOUNT" --library "$T/Photo/Full" --immich "$URL" --immich-key secret --delete
check "assert rc == 0 and o['counts'] == {'present': 24} and o['deleted'] == 24, (o['counts'], o.get('deleted'))"
kill "$SERVER_PID" 2>/dev/null || true
SERVER_PID=""
hdiutil detach "$MOUNT" >/dev/null
MOUNT=""
echo "::endgroup::"

if [[ -n "${HFIMPORT_FULL_SAMPLE:-}" && -s "$HFIMPORT_FULL_SAMPLE" ]]; then
  echo "::group::a HEIF picture, read through ImageIO"
  mkdir -p "$T/heif/DCIM/100CANON"
  if sips -s format heic "$HFIMPORT_FULL_SAMPLE" --out "$T/heif/DCIM/100CANON/IMG_0007.HEIC" >/dev/null 2>&1; then
    tool --plan "$T/heif" --library "$LIB" --immich "http://127.0.0.1:9"
    check "
f = o['files'][0]
print(f)
assert f['kind'] == 'picture' and f['plan'] == 'upload', f
assert f['camera'] == 'Canon EOS R6' and f['filed'] == '2021:05:12 12:18:20' and f['filedBy'] == 'exifOriginal', f
"
  else
    echo "::warning::sips couldn't make a HEIF from the sample; skipped"
  fi
  echo "::endgroup::"
fi

if [[ "${SHARE:-}" == "1" ]]; then
  echo "::group::the library on a share: mounted, dropped and mounted again"
  # Under /Users/Shared: the file server can't enter this user's private temporary folder.
  SHARE_DIR="/Users/Shared/$SHARE_NAME"
  mkdir -p "$SHARE_DIR/Library"
  chmod -R 777 "$SHARE_DIR"
  sudo sysadminctl -smbGuestAccess on 2>&1 | tail -1 || true
  sudo sharing -a "$SHARE_DIR" -S "$SHARE_NAME" -n "$SHARE_NAME" -s 001 -g 001
  SHARED=1
  sudo launchctl load -w /System/Library/LaunchDaemons/com.apple.smbd.plist 2>/dev/null || true
  sudo launchctl kickstart system/com.apple.smbd 2>/dev/null || true
  sleep 3
  sharing -l | sed -n '1,20p' || true
  # A library of its own, so a history of its own: nothing here was imported into it before.
  mkdir -p "$T/state"
  : > "$T/state/imported.jsonl"
  cat > "$T/state/settings.json" <<JSON
{"server": "127.0.0.1", "share": "$SHARE_NAME", "user": "guest", "folder": "Library"}
JSON
  export HFIMPORT_ALLOW_LOOPBACK=1
  libcheck() {
    set +e
    OUT=$(HFIMPORT_NO_KEYCHAIN=1 "$BIN" --library-check --state "$T/state" --no-ui)
    RC=$?
    set -e
    echo "$OUT"
  }

  libcheck
  check "assert rc == 0 and o['library'] == '/Volumes/$SHARE_NAME/Library' and o['writable'] and o['volume']['type'] == 'smbfs', o"
  libcheck
  check "
assert rc == 0 and o['library'] == '/Volumes/$SHARE_NAME/Library' and o['notes'] == [], ('already mounted: nothing to do', o)
print('the share takes writes at', o.get('writeMBps'), 'MB/s', o.get('advice', ''))
assert o.get('writeMBps', 0) > 1, o
"

  tool --import "$T/src"
  check "
assert rc == 0 and o['counts'] == {'imported': 4, 'ignored': 4}, o['counts']   # no Immich set up here, so the two pictures stay
served = tree('$SHARE_DIR/Library')
assert served == ['2026/1205/IMG_0001.CR3', '2026/1205/IMG_0002.CR3', '2026/1206/IMG_0003.CR3', '2026/GRIII/12/R0000001.DNG'], served
assert open(os.path.join(T, 'src/DCIM/100CANON/IMG_0001.CR3'), 'rb').read() == open('$SHARE_DIR/Library/2026/1205/IMG_0001.CR3', 'rb').read()
"

  echo "— sidecars through the share, renamed with a photo whose name is taken"
  rm -rf "${T:?}/cars"
  build/core-tests --make-mixed-card "$T/cars" 2 300000 1 1000
  echo -n "dxo" > "$T/cars/DCIM/100CANON/R6_0001.CR3.dop"
  echo -n "xmp" > "$T/cars/DCIM/100CANON/R6_0001.xmp"
  # (sudo: the folder was made through the share, by its guest user.)
  sudo mkdir -p "$SHARE_DIR/Library/2026/1205"
  echo -n "another photo" | sudo tee "$SHARE_DIR/Library/2026/1205/R6_0001.CR3" > /dev/null
  sudo chmod 666 "$SHARE_DIR/Library/2026/1205/R6_0001.CR3"
  tool --import "$T/cars"
  check "
assert rc == 0 and o['counts'].get('imported') == 2 and o['sidecars'] == 2, (o['counts'], o['sidecars'], o['log'][-6:])
served = tree('$SHARE_DIR/Library/2026/1205')
assert 'R6_0001-2.CR3' in served and 'R6_0001-2.CR3.dop' in served and 'R6_0001-2.xmp' in served, served
assert open('$SHARE_DIR/Library/2026/1205/R6_0001-2.CR3.dop').read() == 'dxo' and not any('.hfpart' in p for p in served), served
"
  # Only these: the first import's photos stay, as the checks after this expect. Through
  # the share, not on the server's disk: macOS keeps what it knows of a share's folders
  # for a while, and would still see files removed behind its back.
  rm -f "/Volumes/$SHARE_NAME/Library/2026/1205/"R6_*

  echo "— a full card through the share, three copies at a time"
  tool --import "$T/full" --copies 3
  check "
print(o.get('speeds'))
print([l for l in o['log'] if l.startswith('Speeds')])
assert rc == 0 and o['counts'].get('imported') == 12 and o['counts'].get('failed', 0) == 0, o['counts']
assert all(r['verified'] for r in o['results'] if r['outcome'] == 'imported')
served = tree('$SHARE_DIR/Library/2026/1205')
assert not any('.hfpart' in p for p in served), served
for n in range(1, 13):
    name = 'R6_%04d.CR3' % n
    assert open(os.path.join(T, 'full/DCIM/100CANON', name), 'rb').read() == open('$SHARE_DIR/Library/2026/1205/' + name, 'rb').read(), name
"

  echo "— another card through the share, each copy checked by Hyperfocal where it lies instead of read back"
  # A stand-in Hyperfocal on this machine that looks at the served folder itself, as
  # the real one looks at the disk behind the share. Its photo folder is the whole
  # share, so the library is the folder "Library" inside it: the app has to find that.
  python3 Tests/mock_servers.py --port 0 --store "$T/hf" --library "$SHARE_DIR" > "$T/hfport" &
  HF_PID=$!
  for _ in $(seq 100); do [[ -s "$T/hfport" ]] && break; sleep 0.1; done
  HF_URL="http://127.0.0.1:$(head -1 "$T/hfport")"
  build/core-tests --make-mixed-card "$T/full2" 12 8000000 1 1000
  for f in "$T"/full2/DCIM/100CANON/R6_*.CR3; do mv "$f" "${f/R6_/R7_}"; done
  tool --import "$T/full2" --copies 3 --hyperfocal "$HF_URL"
  check "
print(o.get('speeds'))
print([l for l in o['log'] if 'Hyperfocal' in l or l.startswith('Speeds')])
assert rc == 0 and o['counts'].get('imported') == 12 and o['counts'].get('failed', 0) == 0, o['counts']
assert all(r['verified'] for r in o['results'] if r['outcome'] == 'imported')
assert o['checkedOnServer'] == 12 and o['readBack'] == 0, (o['checkedOnServer'], o['readBack'])
served = tree('$SHARE_DIR/Library/2026/1205')
assert not any('.hfpart' in p for p in served) and not any('.hfpart' in p for p in tree('$SHARE_DIR')), served
for n in range(1, 13):
    name = 'R7_%04d.CR3' % n
    assert open(os.path.join(T, 'full2/DCIM/100CANON', name), 'rb').read() == open('$SHARE_DIR/Library/2026/1205/' + name, 'rb').read(), name
"
  python3 - "$(curl -fsS "$HF_URL/__state")" <<'PY'
import json, sys
asked = json.loads(sys.argv[1])["checksums"]
print("Hyperfocal was asked about:", asked[:3], "…")
# The look for the library: not in Hyperfocal's photo folder itself, but in "Library" inside it.
assert asked[0][1] == 404 and asked[0][0].startswith(".hyperfocal-import."), asked[:3]
assert asked[1][1] == 200 and asked[1][0].startswith("Library/.hyperfocal-import."), asked[:3]
assert len(asked) == 14 and all(st == 200 and p.startswith("Library/2026/1205/.R7_") for p, st in asked[2:]), asked
PY

  echo "— the share is disconnected: it is mounted again"
  umount "/Volumes/$SHARE_NAME"
  [[ ! -d "/Volumes/$SHARE_NAME/Library" ]]
  libcheck
  check "assert rc == 0 and o['library'] == '/Volumes/$SHARE_NAME/Library' and any('Connecting' in n for n in o['notes']), o"
  tool --import "$T/src"
  check "assert o['counts'].get('present') == 4, o['counts']"

  if [[ -n "${CI:-}" ]]; then
    echo "— a link from Hyperfocal (Open in) for a photo on the share, which has dropped: connected first, then shown"
    # The app itself takes the link and reads its own settings: point them at this share
    # (on the build machine only), and allow the folder as a person would have.
    APP_STATE="$HOME/Library/Application Support/Hyperfocal Import"
    LOG="$HOME/Library/Logs/Hyperfocal Import/import.log"
    mkdir -p "$APP_STATE"
    cp "$T/state/settings.json" "$APP_STATE/settings.json"
    defaults write com.au12.hyperfocal-import allowedRoots -array "/Volumes/$SHARE_NAME/Library"
    pkill -9 -x HyperfocalImport 2>/dev/null || true
    umount "/Volumes/$SHARE_NAME"
    [[ ! -d "/Volumes/$SHARE_NAME/Library" ]]
    before=$(grep -c "Open in: showed 1 photo in Finder" "$LOG" 2>/dev/null || true)
    open -a "$PWD/build/Hyperfocal Import.app" --env HFIMPORT_NO_KEYCHAIN=1 --env HFIMPORT_ALLOW_LOOPBACK=1 \
      "hyperfocal://reveal?v=1&root=%2FVolumes%2F$SHARE_NAME%2FLibrary&p=2026%2F1205%2FIMG_0001.CR3"
    shown=""
    for _ in $(seq 80); do
      now=$(grep -c "Open in: showed 1 photo in Finder" "$LOG" 2>/dev/null || true)
      if [[ "${now:-0}" -gt "${before:-0}" ]]; then shown=1; break; fi
      sleep 0.5
    done
    tail -5 "$LOG" || true
    pkill -9 -x HyperfocalImport 2>/dev/null || true
    rm -f "${APP_STATE:?}/settings.json"
    defaults delete com.au12.hyperfocal-import allowedRoots >/dev/null 2>&1 || true
    [[ -n "$shown" ]] || { echo "The link didn't show the photo within 40 seconds."; exit 1; }
    [[ -d "/Volumes/$SHARE_NAME/Library" ]] || { echo "The link didn't connect the share."; exit 1; }
  fi

  echo "— the server goes away with copies under way: they are given up, and what hadn't arrived is held"
  # Twelve files of 96 MB with nothing readable in them (filed by their date), so that
  # the copying lasts long enough to pull the server out from under it.
  mkdir -p "$T/huge/DCIM/100CANON"
  for n in 01 02 03 04 05 06 07 08 09 10 11 12; do
    dd if=/dev/urandom of="$T/huge/DCIM/100CANON/BIG_$n.CR2" bs=1m count=96 2>/dev/null
    touch -t 202311141000 "$T/huge/DCIM/100CANON/BIG_$n.CR2"
  done
  began=$(date +%s)
  tool_start --import "$T/huge" --copies 3 --reconnect 5 --hold-if-unreachable
  sleep 1.5
  sudo launchctl unload -w /System/Library/LaunchDaemons/com.apple.smbd.plist 2>/dev/null || true
  sudo pkill -x smbd 2>/dev/null || true
  tool_wait
  echo "the import ended $(( $(date +%s) - began )) s after it began; the server went away 1.5 s in"
  check "
print(o['counts'], '|', o.get('speeds'))
print([l for l in o['log'] if not l.startswith(('imported ', 'held '))][:14])
c = o['counts']
assert rc == 0 and not o['stopped'] and c.get('failed', 0) == 0, (rc, c, o['log'][-12:])
assert c.get('imported', 0) + c.get('held', 0) == 12, c
if c.get('held', 0) == 0:
    print('::warning::The import was done before the server went away: nothing was learnt about a server that drops with copies under way.')
held = [p for p in tree('hold') if not os.path.basename(p).startswith('.')]
assert len(held) == c.get('held', 0), (held, c)
for p in held:
    assert open(os.path.join(T, 'hold', p), 'rb').read() == open(os.path.join(T, 'huge/DCIM/100CANON', os.path.basename(p)), 'rb').read(), p
assert not any(r['verified'] for r in o['results'] if r['outcome'] == 'held'), 'held photos may not be deleted from the card'
"
  rm -rf "${T:?}/hold" "${T:?}/huge"
  : > "$T/state/imported.jsonl"

  echo "— the same with Hyperfocal checking the copies: the server goes away under them"
  sudo launchctl load -w /System/Library/LaunchDaemons/com.apple.smbd.plist 2>/dev/null || true
  sudo launchctl kickstart system/com.apple.smbd 2>/dev/null || true
  sleep 3
  libcheck
  check "assert rc == 0 and o['library'] == '/Volumes/$SHARE_NAME/Library', o"
  mkdir -p "$T/huge/DCIM/100CANON"
  for n in 01 02 03 04 05 06 07 08 09 10 11 12; do
    dd if=/dev/urandom of="$T/huge/DCIM/100CANON/BIH_$n.CR2" bs=1m count=96 2>/dev/null
    touch -t 202311151000 "$T/huge/DCIM/100CANON/BIH_$n.CR2"
  done
  began=$(date +%s)
  tool_start --import "$T/huge" --copies 3 --reconnect 5 --hold-if-unreachable --hyperfocal "$HF_URL"
  sleep 1.2
  sudo launchctl unload -w /System/Library/LaunchDaemons/com.apple.smbd.plist 2>/dev/null || true
  sudo pkill -x smbd 2>/dev/null || true
  tool_wait
  echo "the import ended $(( $(date +%s) - began )) s after it began; the server went away 1.2 s in"
  check "
print(o['counts'], '| checked on the server:', o['checkedOnServer'], '| read back:', o['readBack'], '|', o.get('speeds'))
print([l for l in o['log'] if not l.startswith(('imported ', 'held '))][:14])
c = o['counts']
assert rc == 0 and not o['stopped'] and c.get('failed', 0) == 0, (rc, c, o['log'][-12:])
assert c.get('imported', 0) + c.get('held', 0) == 12, c
assert o['checkedOnServer'] + o['readBack'] == c.get('imported', 0), (o['checkedOnServer'], o['readBack'], c)
if c.get('held', 0) == 0:
    print('::warning::The import was done before the server went away: nothing was learnt about a server that drops under copies it is checking.')
held = [p for p in tree('hold') if not os.path.basename(p).startswith('.')]
assert len(held) == c.get('held', 0), (held, c)
for p in held:
    assert open(os.path.join(T, 'hold', p), 'rb').read() == open(os.path.join(T, 'huge/DCIM/100CANON', os.path.basename(p)), 'rb').read(), p
# What did arrive is the original, whichever way it was proven.
for r in o['results']:
    if r['outcome'] == 'imported':
        assert r['verified'] and open(os.path.join(T, 'huge/DCIM/100CANON', r['name']), 'rb').read() == open(os.path.join('$SHARE_DIR/Library', r['detail']), 'rb').read(), r
assert not any(r['verified'] for r in o['results'] if r['outcome'] == 'held'), 'held photos may not be deleted from the card'
"
  rm -rf "${T:?}/hold" "${T:?}/huge"
  : > "$T/state/imported.jsonl"

  echo "— the server stops answering: the dead mount is cleared, and the reason is reported"
  sudo launchctl unload -w /System/Library/LaunchDaemons/com.apple.smbd.plist 2>/dev/null || true
  sudo pkill -x smbd 2>/dev/null || true
  sleep 2
  libcheck
  check "assert rc == 1 and 'error' in o, o"
  tool --import "$T/src"
  check "assert rc == 1 and o['stopped'] and 'The library' in o['problem'], o"
  # As if this card had never been imported: forget the history and empty the served folder.
  : > "$T/state/imported.jsonl"
  sudo find "${SHARE_DIR:?}/Library" -mindepth 1 -delete
  tool --import "$T/src" --hold-if-unreachable
  check "assert rc == 0 and o['counts'].get('held') == 4, o['counts']"

  echo "— the server is back: mounted again, and the held photos are delivered"
  sudo launchctl load -w /System/Library/LaunchDaemons/com.apple.smbd.plist 2>/dev/null || true
  sudo launchctl kickstart system/com.apple.smbd 2>/dev/null || true
  sleep 3
  libcheck
  check "assert rc == 0 and o['library'] == '/Volumes/$SHARE_NAME/Library', o"
  tool --deliver
  check "
assert o['counts'].get('imported') == 4, o['counts']
assert tree('$SHARE_DIR/Library') == ['2026/1205/IMG_0001.CR3', '2026/1205/IMG_0002.CR3', '2026/1206/IMG_0003.CR3', '2026/GRIII/12/R0000001.DNG'], tree('$SHARE_DIR/Library')
"
  echo "::endgroup::"
fi

if [[ "${AGENT:-}" == "1" ]]; then
  echo "::group::opening when a card goes in (the background item)"
  # The card is made first, with the item still off, so that inserting it is one clean event.
  hdiutil create -quiet -size 48m -fs "MS-DOS FAT32" -volname HFCARD2 "$T/card2.dmg"
  MOUNT=$(hdiutil attach "$T/card2.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
  cp -R "$T/src/DCIM" "$MOUNT/"
  # A photo no history on this runner can know, so that the card has something to import.
  head -c 3000 /dev/urandom > "$MOUNT/DCIM/100CANON/NEW_$RANDOM$RANDOM.CR2"

  # What the item decides, without it: a disk image is never a card on its own…
  set +e; OUT=$("$BIN" --inserted --dry-run); RC=$?; set -e
  check "
print(o)
mine = [d for d in o if d['path'] == '$MOUNT']
assert rc == 0 and len(mine) == 1 and not mine[0]['opens'] and 'disk image' in mine[0]['why'], o
"
  set +e; OUT=$("$BIN" --volumes); RC=$?; set -e
  check "
mine = [v for v in o if v['path'] == '$MOUNT']
assert rc == 0 and len(mine) == 1 and mine[0]['diskImage'] and not mine[0]['physical'] and mine[0]['device'] and mine[0]['appeared'], o
"
  # …counted as one (as the checks do), a card that has just gone in with a new photo opens…
  set +e; OUT=$(HFIMPORT_DISK_IMAGES_AS_CARDS=1 "$BIN" --inserted --dry-run); RC=$?; set -e
  check "
print(o)
mine = [d for d in o if d['path'] == '$MOUNT']
assert rc == 0 and len(mine) == 1 and mine[0]['opens'] and 'not imported yet' in mine[0]['why'], o
"
  hdiutil detach "$MOUNT" >/dev/null
  MOUNT=""
  # …and an empty card doesn't.
  hdiutil create -quiet -size 48m -fs "MS-DOS FAT32" -volname HFEMPTY "$T/empty.dmg"
  EMPTY=$(hdiutil attach "$T/empty.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
  mkdir -p "$EMPTY/DCIM/100CANON"
  set +e; OUT=$(HFIMPORT_DISK_IMAGES_AS_CARDS=1 "$BIN" --inserted --dry-run); RC=$?; set -e
  check "
print(o)
mine = [d for d in o if d['path'] == '$EMPTY']
assert rc == 0 and len(mine) == 1 and not mine[0]['opens'] and 'no photos' in mine[0]['why'], o
"
  hdiutil detach "$EMPTY" -force >/dev/null 2>&1 || true

  AGENT_ON=1
  set +e; OUT=$(HFIMPORT_NO_KEYCHAIN=1 HFIMPORT_DISK_IMAGES_AS_CARDS=1 "$BIN" --open-on-insert on); RC=$?; set -e
  echo "$OUT"
  check "assert rc == 0 and o['on'] is True and os.path.exists(o['item']), o"
  /usr/libexec/PlistBuddy -c "Print :EnvironmentVariables:HFIMPORT_DISK_IMAGES_AS_CARDS" "$HOME/Library/LaunchAgents/com.au12.hyperfocal-import.inserted.plist"
  launchctl print "gui/$(id -u)/com.au12.hyperfocal-import.inserted" 2>&1 | sed -n '1,12p' || true

  # Insert it: the item should open the app on the card.
  MOUNT=$(hdiutil attach "$T/card2.dmg" | awk -F'\t' '/\/Volumes\//{print $NF}' | tail -1)
  opened=""
  for _ in $(seq 60); do
    if pgrep -f "HyperfocalImport --card" >/dev/null; then opened=1; break; fi
    sleep 0.5
  done
  ps ax -o pid,command | grep -i "[H]yperfocalImport" || true
  set +e; OUT=$(HFIMPORT_NO_KEYCHAIN=1 "$BIN" --open-on-insert off); RC=$?; set -e
  AGENT_ON=""
  check "assert rc == 0 and o['on'] is False and not os.path.exists(o['item']), o"
  pkill -x HyperfocalImport 2>/dev/null || true
  sleep 1
  hdiutil detach "$MOUNT" -force >/dev/null 2>&1 || true
  MOUNT=""
  grep "mounted:" "$HOME/Library/Logs/Hyperfocal Import/import.log" | tail -5 || true
  [[ -n "$opened" ]] || { echo "The app wasn't opened by the background item within 30 seconds."; exit 1; }
  echo "::endgroup::"
fi

echo "✓ check-mac.sh passed"
