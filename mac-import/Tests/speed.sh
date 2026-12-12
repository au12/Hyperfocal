#!/bin/bash
# How much several uploads at once gain over one at a time, against a stand-in Immich
# behind a link of a given speed that takes a given time to file each picture. Not a
# check (it asserts nothing): a measurement, for when the speed of imports is in question.
# Run after test.sh.
#
#   LINK=54000000 DELAY=0.42 COUNT=40 BYTES=9000000 Tests/speed.sh
#
# The defaults are a 432 Mbit/s link and 9 MB pictures that each wait 0.42 s besides
# their transfer: what a real import showed in December 2026 (14.9 MB/s, one at a time).
set -euo pipefail
cd "$(dirname "$0")/.."
BIN="${BIN:-build/hfimport-cli}"
[[ -x "$BIN" && -x build/core-tests ]] || { echo "Run test.sh first." >&2; exit 1; }
LINK="${LINK:-54000000}"
DELAY="${DELAY:-0.42}"
COUNT="${COUNT:-40}"
BYTES="${BYTES:-9000000}"

T="$(mktemp -d)"
SERVER_PID=""
cleanup() {
  [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
  rm -rf "${T:?}"
}
trap cleanup EXIT
build/core-tests --make-picture-card "$T/card" "$COUNT" "$BYTES"

for uploads in 1 2 4 8; do
  rm -rf "${T:?}/immich" "${T:?}/state" "${T:?}/lib"
  mkdir -p "$T/lib"
  : > "$T/port"
  python3 Tests/mock_servers.py --port 0 --store "$T/immich" --upload-delay "$DELAY" --bytes-per-second "$LINK" > "$T/port" &
  SERVER_PID=$!
  for _ in $(seq 100); do [[ -s "$T/port" ]] && break; sleep 0.1; done
  URL="http://127.0.0.1:$(head -1 "$T/port")"
  HFIMPORT_NO_KEYCHAIN=1 "$BIN" --state "$T/state" --zone UTC --hold-folder "$T/hold" --import "$T/card" --library "$T/lib" \
    --immich "$URL" --immich-key secret --uploads "$uploads" > "$T/out" || true
  python3 - "$T/out" "$uploads" <<'PY'
import json, sys
o = json.load(open(sys.argv[1]))
print("%s at a time: %s (%s)" % (sys.argv[2], o.get("speeds", "?"), o["counts"]))
PY
  kill "$SERVER_PID" 2>/dev/null || true
  wait "$SERVER_PID" 2>/dev/null || true
  SERVER_PID=""
done
