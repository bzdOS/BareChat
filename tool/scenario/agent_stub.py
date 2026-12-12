#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""A local OpenAI-compatible stub for the agent steps of the stand scenarios (stdlib only).

  agent_stub.py --port N --key-file F --log L [--gone-model M] [--deny-file D] [--detail-log T] [--hang]

GET  /v1/models            -> {"data":[{"id":"stub-free-a"},{"id":"stub-free-b"}]} (a bad key is 401 as well)
POST /v1/chat/completions  -> `Authorization: Bearer <key>` must equal the content of --key-file (401 otherwise);
                              the reply is a chat.completion whose content is
                              "STUB-REPLY <model> <sha8 of the last user message>", sha8 = the first 8 hex digits of
                              the SHA-256 of that message's text (UTF-8), so a scenario can check which model the
                              app sent and that the reply belongs to the message it typed.
Optional behaviour, all off unless asked for (the contract above is unchanged without these flags):
  --gone-model M   M is ALSO listed by /v1/models, but chat/completions for it is 404 {"error":{"message":"model not found"}}.
  --deny-file D    while the file D exists every request is 401 (bad key), also for the right key; remove D and the stub
                   behaves normally again. The file's content is never read: no key is ever put in it.
  --detail-log T   one more line per chat/completions request into T: `model=<m> effort=<reasoning_effort|-> status=<code>`
                   (the main log's line format is not touched).
  --hang           chat/completions with the right key is accepted and logged (`status=0`, the request arrived) but never
                   answered: the connection stays open until the stub stops. /v1/models and bad-key requests behave as usual.
One log line per request: `<method> <path> model=<model|-> status=<code>`. The key is never logged.
The stub always ends within about a second after the process that started it has died (also by SIGKILL), so a
killed or crashed run cannot leave it behind: every harness starts it as a direct child of the run itself, and a stub
of a run that is gone serves nobody (one left by a killed Android run lived for four days). --exit-with-parent is
still accepted and changes nothing.
SIGTERM ends the stub at once in every state (idle keep-alive connections, a --hang handler, a SIGTERM that was
inherited as ignored): the handler is installed explicitly and leaves the process without waiting for any thread.
Binds 127.0.0.1 only. --port 0 picks a free port; the line `PORT <n>` is printed on stdout once it listens.
"""
import argparse
import hashlib
import hmac
import json
import os
import signal
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

MODELS = ["stub-free-a", "stub-free-b"]


def sha8(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()[:8]


def _text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(p.get("text", "") for p in content if isinstance(p, dict))
    return ""


def last_user_text(messages):
    for m in reversed(messages if isinstance(messages, list) else []):
        if isinstance(m, dict) and m.get("role") == "user":
            return _text_of(m.get("content"))
    return ""


def make_handler(key, log_path, gone_model=None, deny_file=None, detail_log=None, hang=False):
    class H(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"

        def log_message(self, *a):  # the default stderr log would carry nothing secret, but is not wanted
            pass

        def _log(self, model, status):
            with open(log_path, "a", encoding="utf-8") as f:
                f.write("%s %s model=%s status=%d\n" % (self.command, self.path, model or "-", status))

        def _authed(self):
            if deny_file and os.path.exists(deny_file):
                return False
            got = self.headers.get("Authorization", "")
            return got.startswith("Bearer ") and hmac.compare_digest(got[7:].encode(), key.encode())

        def _send(self, status, obj, model=None):
            body = json.dumps(obj).encode()
            self._log(model, status)
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _detail(self, req, model, status):
            if not detail_log:
                return
            eff = req.get("reasoning_effort") if isinstance(req, dict) else None
            with open(detail_log, "a", encoding="utf-8") as f:
                f.write("model=%s effort=%s status=%d\n" % (model or "-", eff or "-", status))

        def do_GET(self):
            if self.path.split("?")[0] != "/v1/models":
                return self._send(404, {"error": {"message": "not found"}})
            if not self._authed():
                return self._send(401, {"error": {"message": "bad key"}})
            ids = MODELS + ([gone_model] if gone_model else [])
            self._send(200, {"object": "list", "data": [{"id": m, "object": "model"} for m in ids]})

        def do_POST(self):
            n = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(n) if n else b""
            try:
                req = json.loads(raw or b"{}")
            except ValueError:
                req = {}
            model = req.get("model") if isinstance(req, dict) else None
            if self.path.split("?")[0] != "/v1/chat/completions":
                return self._send(404, {"error": {"message": "not found"}}, model)
            if not self._authed():
                self._detail(req, model, 401)
                return self._send(401, {"error": {"message": "bad key"}}, model)
            if gone_model and model == gone_model:
                self._detail(req, model, 404)
                return self._send(404, {"error": {"message": "model not found"}}, model)
            if hang:
                self._log(model, 0)
                threading.Event().wait()  # never answers; ends with the process (daemon thread)
                return
            self._detail(req, model, 200)
            text = "STUB-REPLY %s %s" % (model, sha8(last_user_text(req.get("messages"))))
            self._send(200, {
                "id": "chatcmpl-stub", "object": "chat.completion", "model": model,
                "choices": [{"index": 0, "finish_reason": "stop",
                             "message": {"role": "assistant", "content": text}}],
            }, model)

    return H


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, required=True)
    ap.add_argument("--key-file", required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--gone-model")
    ap.add_argument("--deny-file")
    ap.add_argument("--detail-log")
    ap.add_argument("--hang", action="store_true")
    ap.add_argument("--exit-with-parent", action="store_true")  # always on now; kept so old callers still parse
    a = ap.parse_args(argv)
    with open(a.key_file, encoding="utf-8") as f:
        key = f.read().strip()
    if not key:
        print("empty key file", file=sys.stderr)
        return 2
    srv = ThreadingHTTPServer(("127.0.0.1", a.port), make_handler(key, a.log, a.gone_model, a.deny_file, a.detail_log, a.hang))
    srv.daemon_threads = True
    # SIGTERM: leave at once. Nothing is buffered (every log line is its own open/append/close), so there is nothing
    # to flush, and waiting for a handler thread (a --hang one never returns) is what must not happen.
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    parent = os.getppid()

    def watch():
        while os.getppid() == parent:
            time.sleep(0.5)
        os._exit(0)
    threading.Thread(target=watch, daemon=True).start()
    print("PORT %d" % srv.server_address[1], flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
