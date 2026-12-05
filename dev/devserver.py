#!/usr/bin/env python3
"""Development link between this Mac and the jailbroken Kindle.

The Kindle polls this server (it only makes outgoing connections, so no ports
are opened on the Kindle). Commands queued with kctl.py are handed to the
Kindle, which runs them and posts the output back.

Endpoints (all require ?t=<token>):
  GET  /cmd            long-poll: returns the next queued shell script (X-Id header) or 204
  POST /result?id=ID   the Kindle posts the output of command ID
  GET  /files/<name>   serves files from ../kindle/ (to deploy scripts to the Kindle)
"""
import os
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
QUEUE = os.path.join(HERE, "queue")
RESULTS = os.path.join(HERE, "results")
FILES = os.path.normpath(os.path.join(HERE, "..", "kindle"))
TOKEN_FILE = os.path.join(HERE, "token")  # never committed (see .gitignore)
if not os.path.exists(TOKEN_FILE):
    import secrets
    with os.fdopen(os.open(TOKEN_FILE, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
        f.write(secrets.token_hex(12))
TOKEN = open(TOKEN_FILE).read().strip()
PORT = int(os.environ.get("KINDLE_DEV_PORT", "8765"))
LONG_POLL_SECONDS = 25


def log(msg):
    print(time.strftime("%H:%M:%S"), msg, flush=True)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        # Log every request except routine long-polls, with the token hidden.
        line = (fmt % args).replace(TOKEN, "<token>")
        if '"GET /cmd' in line and (" 204 " in line or " 200 " in line):
            return
        log(f"{self.client_address[0]} {line}")

    def _parse(self):
        url = urllib.parse.urlparse(self.path)
        return url.path, urllib.parse.parse_qs(url.query)

    def _authorized(self, qs):
        if qs.get("t", [""])[0] != TOKEN:
            self.send_response(403)
            self.end_headers()
            return False
        return True

    def _send(self, code, body=b"", headers=None):
        self.send_response(code)
        for k, v in (headers or {}).items():
            self.send_header(k, v)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body:
            self.wfile.write(body)

    def do_GET(self):
        path, qs = self._parse()
        if not self._authorized(qs):
            return
        if path == "/cmd":
            with open(os.path.join(HERE, "last_seen"), "w") as f:
                f.write(str(time.time()))
            deadline = time.time() + LONG_POLL_SECONDS
            while time.time() < deadline:
                jobs = sorted(j for j in os.listdir(QUEUE) if j.endswith(".sh"))
                if jobs:
                    job = jobs[0]
                    src = os.path.join(QUEUE, job)
                    body = open(src, "rb").read()
                    os.rename(src, src + ".sent")
                    job_id = job[:-3]
                    log(f"sent {job_id}")
                    self._send(200, body, {"X-Id": job_id})
                    return
                time.sleep(0.2)
            self._send(204)
        elif path.startswith("/files/"):
            name = os.path.normpath(urllib.parse.unquote(path[len("/files/"):]))
            full = os.path.normpath(os.path.join(FILES, name))
            if not full.startswith(FILES + os.sep) or not os.path.isfile(full):
                self._send(404)
                return
            self._send(200, open(full, "rb").read())
        else:
            self._send(404)

    def do_POST(self):
        path, qs = self._parse()
        if not self._authorized(qs):
            return
        if path == "/result":
            job_id = os.path.basename(qs.get("id", [""])[0])
            length = int(self.headers.get("Content-Length", "0"))
            data = self.rfile.read(length) if length else b""
            tmp = os.path.join(RESULTS, job_id + ".tmp")
            with open(tmp, "wb") as f:
                f.write(data)
            os.rename(tmp, os.path.join(RESULTS, job_id + ".out"))
            log(f"result {job_id} ({len(data)} bytes)")
            self._send(200)
        else:
            self._send(404)


if __name__ == "__main__":
    os.makedirs(QUEUE, exist_ok=True)
    os.makedirs(RESULTS, exist_ok=True)
    log(f"dev server listening on 0.0.0.0:{PORT}")
    ThreadingHTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
