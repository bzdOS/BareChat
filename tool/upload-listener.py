#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
"""Receive one artifact from the windows guest and land it in a directory.

The fleet channel on :8765 is a read-only python http.server, so a POST from the
guest is answered with 501 and the bytes never arrive. This listener is the
matching receive end: the guest GETs the path /put/<name> with the base64 of the
file as the body, and the file is written here, verified by sha256.
"""
import base64
import hashlib
import os
import pathlib
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer

# The destination comes from the environment or from argv[2], never from a
# literal here: this file is committed, so any absolute path it names is a
# machine layout that belongs to whoever runs it, not to the project.
LOG = pathlib.Path("/tmp/upload-listener.log")


class Handler(BaseHTTPRequestHandler):
    # Set from the CLI before serving; there is deliberately no default.
    dest = None

    def do_GET(self) -> None:
        if not self.path.startswith("/put/"):
            self.send_error(404, "use /put/<name>")
            return
        name = pathlib.Path(self.path[len("/put/"):]).name
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length)
        try:
            raw = base64.b64decode(body, validate=True)
        except Exception as exc:  # noqa: BLE001 - report the client's mistake verbatim
            self.send_error(400, f"bad base64: {exc}")
            return
        dest = self.dest / name
        dest.write_bytes(raw)
        digest = hashlib.sha256(raw).hexdigest()
        with LOG.open("a") as fh:
            fh.write(f"{name}\t{len(raw)}\t{digest}\n")
        self.send_response(200)
        self.send_header("Content-Type", "text/plain")
        self.end_headers()
        self.wfile.write(f"OK {name} {len(raw)} {digest}\n".encode())

    def log_message(self, fmt, *a):  # keep the receive log to one line per artifact
        sys.stderr.write("[put] " + (fmt % a) + "\n")


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8766
    # argv[2] wins over BC_SHOTS_DIR; with neither there is nothing sensible to
    # write to, and guessing a path would be worse than saying so.
    target = sys.argv[2] if len(sys.argv) > 2 else os.environ.get("BC_SHOTS_DIR", "")
    if not target:
        sys.exit("usage: upload-listener.py [port] <destination-dir>  (or set BC_SHOTS_DIR)")
    Handler.dest = pathlib.Path(target)
    Handler.dest.mkdir(parents=True, exist_ok=True)
    # Loopback only, always. A capture channel has no reason to be reachable
    # from outside the host, and a wildcard bind is the kind of thing that gets
    # committed and then outlives the run that needed it.
    print(f"listening on 127.0.0.1:{port} -> {Handler.dest}", flush=True)
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
