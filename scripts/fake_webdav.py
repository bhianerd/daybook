#!/usr/bin/env python3
"""A tiny stand-in for the NAS's WebDAV folder, for the iPhone UI tests only.

Serves /daybook/ from a local folder: PROPFIND (207), MKCOL (201, or 405 if it's there),
PUT, HEAD (with Content-Length), GET and DELETE, all behind the test login tester /
right-pass (401 otherwise). Listens on 127.0.0.1 only. Usage: fake_webdav.py PORT FOLDER

Test switches, written by the UI tests as small files:
  test-short-head.txt "on"      HEAD reports one byte short (an upload that didn't finish)
  test-fail-puts-after.txt "N [.ext]"  accept N more uploads (of files ending .ext), then 507
  test-wipe.txt (any)           empty the folder, for a test that starts from nothing
"""
import base64
import shutil
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import unquote

GOOD = "Basic " + base64.b64encode(b"tester:right-pass").decode()
ROOT = Path(sys.argv[2] if len(sys.argv) > 2 else "/tmp/fake-nas").resolve()


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("fake-nas: " + fmt % args + "\n")

    def _reply(self, code, body=b"", ctype="application/octet-stream", length=None):
        self.send_response(code)
        if code == 401:
            self.send_header("WWW-Authenticate", 'Basic realm="test"')
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body) if length is None else length))
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

    def _target(self):
        if self.headers.get("Authorization") != GOOD:
            self._reply(401)
            return None
        path = unquote(self.path.split("?")[0])
        if not (path == "/daybook" or path.startswith("/daybook/")):
            self._reply(404)
            return None
        t = (ROOT / path[len("/daybook"):].lstrip("/")).resolve()
        if ROOT not in t.parents and t != ROOT:
            self._reply(403)
            return None
        return t

    def do_PROPFIND(self):
        t = self._target()
        if t is None:
            return
        if not t.exists():
            return self._reply(404)

        def entry(p):
            rel = "/daybook/" + str(p.relative_to(ROOT)).replace("\\", "/") if p != ROOT else "/daybook/"
            if p.is_dir() and not rel.endswith("/"):
                rel += "/"
            size = "" if p.is_dir() else f"<d:getcontentlength>{p.stat().st_size}</d:getcontentlength>"
            return f"<d:response><d:href>{rel}</d:href><d:propstat><d:prop>{size}</d:prop></d:propstat></d:response>"

        items = [t]
        if self.headers.get("Depth", "1") != "0" and t.is_dir():
            items += sorted(t.iterdir())
        body = ('<?xml version="1.0"?><d:multistatus xmlns:d="DAV:">' + "".join(entry(p) for p in items)
                + "</d:multistatus>").encode()
        self._reply(207, body, "application/xml")

    def do_MKCOL(self):
        t = self._target()
        if t is None:
            return
        if t.exists():
            return self._reply(405)
        t.mkdir()
        self._reply(201)

    def do_PUT(self):
        t = self._target()
        if t is None:
            return
        n = int(self.headers.get("Content-Length", "0"))
        data = self.rfile.read(n)
        if t.name == "test-wipe.txt":
            for p in ROOT.iterdir():
                shutil.rmtree(p) if p.is_dir() else p.unlink()
            return self._reply(201)
        if not t.parent.exists():
            return self._reply(409)
        budget = ROOT / "test-fail-puts-after.txt"
        if not t.name.startswith("test-") and budget.exists():
            parts = budget.read_text().split()  # "N" or "N .m4a": count only files ending so
            if parts and parts[0].isdigit() and (len(parts) < 2 or t.name.endswith(parts[1])):
                left = int(parts[0])
                if left <= 0:
                    return self._reply(507)
                budget.write_text(" ".join([str(left - 1)] + parts[1:]))
        t.write_bytes(data)
        self._reply(201)

    def do_DELETE(self):
        t = self._target()
        if t is None:
            return
        if not t.exists():
            return self._reply(404)
        shutil.rmtree(t) if t.is_dir() else t.unlink()
        self._reply(204)

    def do_HEAD(self):
        t = self._target()
        if t is None:
            return
        if not t.is_file():
            return self._reply(404)
        size = t.stat().st_size
        # The UI test turns this on to check the app keeps its copy when the NAS is short.
        toggle = ROOT / "test-short-head.txt"
        if not t.name.startswith("test-") and toggle.exists() and toggle.read_text().strip() == "on":
            size -= 1
        self._reply(200, length=size)

    def do_GET(self):
        t = self._target()
        if t is None:
            return
        if not t.is_file():
            return self._reply(404)
        self._reply(200, t.read_bytes())


if __name__ == "__main__":
    ROOT.mkdir(parents=True, exist_ok=True)
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8089
    ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
