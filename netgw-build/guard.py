#!/usr/bin/env python3
"""Loopback API guard for netgw.

Blocks selecting DIRECT in any proxy group (including GLOBAL) and blocks
switching the running mode to direct. All other API calls pass through.
"""
import http.client
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LISTEN_HOST = "127.0.0.1"
LISTEN_PORT = int(os.environ.get("GW_GUARD_PORT", "9092"))
UP_HOST = "127.0.0.1"
UP_PORT = int(os.environ.get("GW_CTL_PORT", "9091"))
BLOCKED_NAMES = {"DIRECT"}
BLOCKED_MODES = {"direct"}


def check_block(method, path, body):
    path_only = path.split("?", 1)[0]
    if method in ("PUT", "PATCH") and (
        path_only == "/proxies" or path_only.startswith("/proxies/")
    ):
        try:
            data = json.loads(body.decode("utf-8") or "{}")
        except Exception:
            return None
        name = data.get("name")
        if isinstance(name, str) and name.strip().upper() in BLOCKED_NAMES:
            return "selecting DIRECT is disabled"
    if method in ("PATCH", "PUT") and path_only == "/configs":
        try:
            data = json.loads(body.decode("utf-8") or "{}")
        except Exception:
            return None
        mode = data.get("mode")
        if isinstance(mode, str) and mode.strip().lower() in BLOCKED_MODES:
            return "running mode direct is disabled"
    return None


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "netgw-guard"

    def log_message(self, fmt, *args):
        pass

    def _reply(self, code, payload):
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Connection", "close")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(payload)

    def _handle(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length > 0 else b""
        blocked = check_block(self.command, self.path, body)
        if blocked:
            self._reply(403, json.dumps({"message": blocked}).encode())
            return

        headers = {}
        for key, value in self.headers.items():
            lkey = key.lower()
            if lkey in (
                "host",
                "content-length",
                "connection",
                "upgrade",
                "proxy-connection",
                "transfer-encoding",
            ):
                continue
            headers[key] = value
        headers["Host"] = f"{UP_HOST}:{UP_PORT}"
        if body:
            headers["Content-Length"] = str(len(body))

        conn = http.client.HTTPConnection(UP_HOST, UP_PORT, timeout=30)
        try:
            conn.request(self.command, self.path, body=body or None, headers=headers)
            resp = conn.getresponse()
            data = resp.read()
            self.send_response(resp.status, resp.reason)
            for key, value in resp.getheaders():
                if key.lower() in ("transfer-encoding", "connection", "content-length"):
                    continue
                self.send_header(key, value)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(data)
        except Exception as exc:
            self._reply(502, json.dumps({"message": f"guard upstream error: {exc}"}).encode())
        finally:
            conn.close()
            self.close_connection = True

    do_GET = _handle
    do_POST = _handle
    do_PUT = _handle
    do_PATCH = _handle
    do_DELETE = _handle
    do_HEAD = _handle
    do_OPTIONS = _handle


def main():
    srv = ThreadingHTTPServer((LISTEN_HOST, LISTEN_PORT), Handler)
    srv.daemon_threads = True
    srv.serve_forever()


if __name__ == "__main__":
    main()
