#!/usr/bin/env python3
"""Stand-ins for Immich and Hyperfocal, for check.sh.

Immich: /api/server/ping, /api/server/version, /api/assets/bulk-upload-check and /api/assets
(multipart upload), with the key "secret". Hyperfocal: /api/status, /api/login, /api/rescan
and, with --library, /api/import/checksum.
/__state reports what was received; uploaded files are saved under --store.

    mock_servers.py --port 0 --store DIR [--immich-version 3|4|4-strict] [--password PW]
                    [--lose-uploads] [--read-only-key]
                    [--upload-delay SECONDS] [--bytes-per-second N] [--drop-uploads N] [--break-answers N]
                    [--unavailable N] [--garble-answers N]
                    [--library DIR [--wrong-checksums N] [--no-checksums N] [--checksum-delay SECONDS]]

Prints the port it listens on as its first line. What was uploaded is remembered in
--store, so a server started again on the same folder still has it (a server that went
away and came back).

--upload-delay: wait this long before answering an upload (the time a real Immich takes
to file a picture). --bytes-per-second: all uploads together arrive no faster than this
(the link). --drop-uploads: hang up on the first N uploads half-way through, without an
answer. --break-answers: take the first N uploads whole, then break the answer off in the
middle (and keep nothing). --unavailable: answer the first N uploads with 503, as a proxy
does while the Immich behind it restarts. --garble-answers: take and keep the first N
uploads, but answer with half an answer (what a Mac makes of an answer that was cut off:
"201", and a body that stops in the middle).

--library: Hyperfocal's photo folder. With it this Hyperfocal says it can hash a copy
where it lies ("features": ["import-checksum"]) and does, by the rules of the real one
(server/src/import.rs): only a hidden `.….<8 hex>.hfpart` file inside that folder.
--wrong-checksums: the first N copies asked about get a checksum that isn't theirs.
--no-checksums: the first N get a 500. (Neither counts the small file the app leaves to
see whether Hyperfocal looks at its library.) --checksum-delay: take this long over each.
"""
import argparse
import hashlib
import json
import os
import re
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

parser = argparse.ArgumentParser()
parser.add_argument("--port", type=int, default=0)
parser.add_argument("--store", required=True)
parser.add_argument("--immich-version", default="3", choices=["3", "4", "4-strict"])
parser.add_argument("--password", default="")
parser.add_argument("--lose-uploads", action="store_true", help="take uploads but don't keep them")
parser.add_argument("--read-only-key", action="store_true", help="answer 403 to uploads and duplicate checks")
parser.add_argument("--upload-delay", type=float, default=0.0)
parser.add_argument("--bytes-per-second", type=float, default=0.0)
parser.add_argument("--drop-uploads", type=int, default=0)
parser.add_argument("--break-answers", type=int, default=0)
parser.add_argument("--unavailable", type=int, default=0)
parser.add_argument("--garble-answers", type=int, default=0)
parser.add_argument("--library", default="")
parser.add_argument("--wrong-checksums", type=int, default=0)
parser.add_argument("--no-checksums", type=int, default=0)
parser.add_argument("--checksum-delay", type=float, default=0.0)
args = parser.parse_args()

os.makedirs(args.store, exist_ok=True)
lock = threading.Lock()
assets = {}  # sha1 hex -> {id, name, size, fields}
INDEX = os.path.join(args.store, "assets.json")
if os.path.exists(INDEX):
    with open(INDEX) as f:
        assets = json.load(f)
calls = {"ping": 0, "check": 0, "empty_check": 0, "upload": 0, "cut": 0, "rescan": 0, "login": 0, "status": 0, "checksum": 0}
rescans = []
# The copies Hyperfocal was asked to hash: [path, status answered].
checksums = []
wrong_left = args.wrong_checksums
none_left = args.no_checksums
PARTIAL = re.compile(r"^\..+\.[0-9a-f]{8}\.hfpart$")
SESSION = "hf_session=tok123"
# Uploads being received or filed right now, and the most there were at once.
in_flight = 0
most_at_once = 0
drops_left = args.drop_uploads
breaks_left = args.break_answers
unavailable_left = args.unavailable
garbles_left = args.garble_answers


class Link:
    """Lets `rate` bytes a second through, shared by everything that asks."""

    def __init__(self, rate):
        self.rate = rate
        self.lock = threading.Lock()
        self.free_at = time.monotonic()

    def take(self, n):
        if not self.rate:
            return
        with self.lock:
            now = time.monotonic()
            self.free_at = max(self.free_at, now) + n / self.rate
            wait = self.free_at - now
        if wait > 0:
            time.sleep(wait)


link = Link(args.bytes_per_second)


class CutOff(Exception):
    """The upload didn't arrive whole: the sender went away, or this server was told to drop it."""


def hex_checksum(c):
    """Immich takes a SHA-1 as 40 hex digits or 28 base64 characters."""
    if len(c) == 28:
        import base64

        return base64.b64decode(c).hex()
    return c.lower()


def parse_multipart(body, boundary):
    fields, files = {}, {}
    for part in body.split(b"--" + boundary):
        if not part or part in (b"--\r\n", b"--"):
            continue
        part = part.lstrip(b"\r\n")
        head, sep, data = part.partition(b"\r\n\r\n")
        if not sep:
            continue
        if data.endswith(b"\r\n"):
            data = data[:-2]
        disp = re.search(rb'name="([^"]*)"(?:; filename="([^"]*)")?', head)
        if not disp:
            continue
        name = disp.group(1).decode()
        if disp.group(2) is not None:
            files[name] = (disp.group(2).decode(), data)
        else:
            fields[name] = data.decode()
    return fields, files


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send_json(self, status, obj, headers=None):
        data = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(data)

    def body(self):
        return self.rfile.read(int(self.headers.get("Content-Length") or 0))

    def upload_body(self):
        """An upload's body, no faster than the link, and cut off half-way when told to."""
        global drops_left
        length = int(self.headers.get("Content-Length") or 0)
        with lock:
            drop = drops_left > 0
            if drop:
                drops_left -= 1
        parts, got = [], 0
        while got < length:
            if drop and got >= length // 2:
                raise CutOff()
            data = self.rfile.read(min(65536, length - got))
            if not data:
                raise CutOff()
            link.take(len(data))
            parts.append(data)
            got += len(data)
        return b"".join(parts)

    def hang_up(self):
        calls["cut"] += 1
        self.close_connection = True
        try:
            self.connection.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass

    def key_ok(self):
        return self.headers.get("x-api-key") == "secret"

    def checksum(self, body):
        """Hyperfocal hashes a copy in progress where it lies (as server/src/import.rs does)."""
        global wrong_left, none_left
        try:
            asked = json.loads(body or b"{}")
            path, size = asked["path"], asked.get("size")
        except (ValueError, KeyError, TypeError):
            return self.send_json(400, {"error": "bad json"})

        def answer(status, obj):
            with lock:
                calls["checksum"] += 1
                checksums.append([path, status])
            return self.send_json(status, obj)

        steps = path.split("/") if isinstance(path, str) else []
        if not steps or path.startswith("/") or "\\" in path or "\0" in path or any(s in ("", ".", "..") for s in steps):
            return answer(400, {"error": "the path must be inside the library"})
        if not PARTIAL.match(steps[-1]):
            return answer(400, {"error": "only a copy in progress (a hidden .hfpart file) can be asked about"})
        full = os.path.join(args.library, *steps)
        at = args.library
        for step in steps:
            at = os.path.join(at, step)
            if os.path.islink(at):
                return answer(404, {"error": "no such copy in the library"})
        if not os.path.isfile(full):
            return answer(404, {"error": "no such copy in the library"})
        if size is not None and os.path.getsize(full) != size:
            return answer(409, {"error": "the copy here is %d bytes" % os.path.getsize(full)})
        probe = steps[-1].startswith(".hyperfocal-import.")
        if args.checksum_delay and not probe:
            time.sleep(args.checksum_delay)
        with lock:
            none = not probe and none_left > 0
            if none:
                none_left -= 1
            wrong = not probe and not none and wrong_left > 0
            if wrong:
                wrong_left -= 1
        if none:
            return answer(500, {"error": "the copy couldn't be read: Input/output error"})
        h = hashlib.sha256()
        total = 0
        with open(full, "rb") as f:
            while True:
                data = f.read(1 << 20)
                if not data:
                    break
                h.update(data)
                total += len(data)
        if wrong:
            h.update(b"not what was asked about")
        return answer(200, {"sha256": h.hexdigest(), "size": total})

    def do_GET(self):
        if self.path == "/api/server/ping":
            calls["ping"] += 1
            return self.send_json(200, {"res": "pong"})
        if self.path == "/api/server/version":
            return self.send_json(200, {"major": int(args.immich_version[0]), "minor": 2, "patch": 1})
        if self.path == "/api/status":
            calls["status"] += 1
            if args.password and SESSION not in (self.headers.get("Cookie") or ""):
                return self.send_json(200, {"version": "0.5.0", "auth": True, "logged_in": False})
            status = {"version": "0.5.0", "logged_in": True, "photos": 3}
            if args.library:
                status["features"] = ["import-checksum"]
            return self.send_json(200, status)
        if self.path == "/__state":
            with lock:
                return self.send_json(
                    200,
                    {"assets": list(assets.values()), "calls": calls, "rescans": rescans, "most_at_once": most_at_once, "checksums": checksums},
                )
        self.send_json(404, {"message": "not found"})

    def do_POST(self):
        global in_flight, most_at_once, breaks_left, unavailable_left, garbles_left
        if self.path == "/api/assets" and self.key_ok() and not args.read_only_key:
            with lock:
                calls["upload"] += 1
                in_flight += 1
                most_at_once = max(most_at_once, in_flight)
            try:
                body = self.upload_body()
                if args.upload_delay:
                    time.sleep(args.upload_delay)
                with lock:
                    broken = breaks_left > 0
                    if broken:
                        breaks_left -= 1
                    away = not broken and unavailable_left > 0
                    if away:
                        unavailable_left -= 1
                    garbled = not broken and not away and garbles_left > 0
                    if garbled:
                        garbles_left -= 1
                if away:
                    self.send_json(503, {"message": "Service Unavailable"})
                    return
                if garbled:
                    self.take_upload(body, garbled=True)
                    return
                if broken:
                    self.wfile.write(b'HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: 64\r\n\r\n{"id": "as')
                    self.wfile.flush()
                    raise CutOff()
                self.take_upload(body)
            except CutOff:
                self.hang_up()
            except (BrokenPipeError, ConnectionResetError):
                # The sender stopped waiting for the answer (it was cut off on purpose).
                self.close_connection = True
            finally:
                with lock:
                    in_flight -= 1
            return
        body = self.body()
        if self.path == "/api/login":
            calls["login"] += 1
            try:
                given = json.loads(body or b"{}").get("password")
            except ValueError:
                given = None
            if args.password and given != args.password:
                return self.send_json(401, {"error": "wrong password"})
            return self.send_json(200, {"ok": True}, {"Set-Cookie": SESSION + "; Path=/; HttpOnly; SameSite=Lax; Max-Age=31536000"})
        if self.path == "/api/rescan":
            if args.password and SESSION not in (self.headers.get("Cookie") or ""):
                return self.send_json(401, {"error": "login required"})
            calls["rescan"] += 1
            try:
                rescans.append(json.loads(body or b"null"))
            except ValueError:
                return self.send_json(400, {"error": "bad json"})
            return self.send_json(200, {"ok": True})

        if self.path == "/api/import/checksum" and args.library:
            if args.password and SESSION not in (self.headers.get("Cookie") or ""):
                return self.send_json(401, {"error": "login required"})
            return self.checksum(body)

        if not self.path.startswith("/api/assets"):
            return self.send_json(404, {"message": "not found"})
        if not self.key_ok():
            return self.send_json(401, {"message": "Invalid API key"})
        if args.read_only_key:
            return self.send_json(403, {"message": "Missing required permission: asset.upload"})

        if self.path == "/api/assets/bulk-upload-check":
            calls["check"] += 1
            asked = json.loads(body)["assets"]
            if not asked:
                # As the real server does: its query is `checksum in ()` for an empty list,
                # which the database refuses (seen on a real Immich, Dec 2026).
                calls["empty_check"] += 1
                return self.send_json(500, {"message": "Failed to check bulk upload", "error": "Internal Server Error", "statusCode": 500})
            results = []
            with lock:
                for a in asked:
                    found = assets.get(hex_checksum(a["checksum"]))
                    if found:
                        results.append({"id": a["id"], "action": "reject", "reason": "duplicate", "assetId": found["id"], "isTrashed": False})
                    else:
                        results.append({"id": a["id"], "action": "accept"})
            return self.send_json(200, {"results": results})

        self.send_json(404, {"message": "not found"})

    def take_upload(self, body, garbled=False):
        ct = self.headers.get("Content-Type") or ""
        m = re.match(r"multipart/form-data; boundary=(.+)", ct)
        if not m:
            return self.send_json(400, {"message": "not multipart"})
        fields, files = parse_multipart(body, m.group(1).encode())
        if "assetData" not in files:
            return self.send_json(400, {"message": "assetData is required"})
        for f in ("fileCreatedAt", "fileModifiedAt"):
            if not re.match(r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?(Z|[+-]\d\d:\d\d)$", fields.get(f, "")):
                return self.send_json(400, {"message": [f + " must be a date string"]})
        device = [f for f in ("deviceAssetId", "deviceId") if f in fields]
        if args.immich_version == "3" and len(device) < 2:
            return self.send_json(400, {"message": ["deviceAssetId should not be empty", "deviceId should not be empty"]})
        if args.immich_version == "4-strict" and device:
            return self.send_json(400, {"message": "Unrecognized key(s) in object: " + ", ".join(device)})
        if fields.get("isFavorite", "true") not in ("true", "false"):
            return self.send_json(400, {"message": ["isFavorite must be a boolean value"]})
        name, data = files["assetData"]
        sha1 = hashlib.sha1(data).hexdigest()
        sent = self.headers.get("x-immich-checksum")
        if sent and hex_checksum(sent) != sha1:
            return self.send_json(400, {"message": "checksum mismatch"})
        with lock:
            if sha1 in assets:
                return self.send_json(200, {"id": assets[sha1]["id"], "status": "duplicate"})
            asset = {"id": "asset-%d" % (len(assets) + 1), "name": name, "size": len(data), "sha1": sha1, "fields": fields}
            if not args.lose_uploads:
                assets[sha1] = asset
                with open(os.path.join(args.store, sha1 + "-" + os.path.basename(name)), "wb") as f:
                    f.write(data)
                with open(INDEX + ".new", "w") as f:
                    json.dump(assets, f)
                os.replace(INDEX + ".new", INDEX)
        if garbled:
            calls["cut"] += 1
            half = b'{"id": "as'
            self.send_response(201)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(half)))
            self.end_headers()
            self.wfile.write(half)
            return
        return self.send_json(201, {"id": asset["id"], "status": "created"})


server = ThreadingHTTPServer(("127.0.0.1", args.port), Handler)
print(server.server_address[1], flush=True)
try:
    server.serve_forever()
except KeyboardInterrupt:
    sys.exit(0)
