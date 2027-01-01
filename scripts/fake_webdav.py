#!/usr/bin/env python3
"""A tiny stand-in for the NAS's WebDAV folder, for the iPhone UI test only.

Answers PROPFIND on /daybook/ (207 with the right test login, 401 otherwise) and 404
for the PC's key file, like a NAS that's set up but waiting for the PC. Test login:
tester / right-pass. Listens on 127.0.0.1 only.
"""
import base64
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

GOOD = "Basic " + base64.b64encode(b"tester:right-pass").decode()


class Handler(BaseHTTPRequestHandler):
    def _auth(self):
        if self.headers.get("Authorization") != GOOD:
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="test"')
            self.send_header("Content-Length", "0")
            self.end_headers()
            return False
        return True

    def do_PROPFIND(self):
        if not self._auth():
            return
        if self.path.rstrip("/") != "/daybook":
            self.send_response(404); self.send_header("Content-Length", "0"); self.end_headers(); return
        body = b'<?xml version="1.0"?><d:multistatus xmlns:d="DAV:"><d:response><d:href>/daybook/</d:href></d:response></d:multistatus>'
        self.send_response(207)
        self.send_header("Content-Type", "application/xml")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_HEAD(self):
        if not self._auth():
            return
        self.send_response(404); self.send_header("Content-Length", "0"); self.end_headers()

    do_GET = do_HEAD


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8089
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
