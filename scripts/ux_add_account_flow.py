#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Walk the "add a second account" flow through the release inspect server.

Drives a running BareChat build compiled with
`--dart-define=BARECHAT_INSPECT=true` over its localhost-only HTTP channel
(lib/barechat/features/dev_inspect_server.dart, the inspect port from the schema): presses what
is on screen by its semantics label, fills fields by node id, and saves an
in-app screenshot (no OS screen-recording permission needed) plus the visible
labels after every step, with the time each step took.

The password is never taken from the command line: it is read from the
environment variable named by --password-env, so it does not land in shell
history or process listings. Without it the walk stops at the password field.

    python3 scripts/ux_add_account_flow.py --out build/ux-add-account \
        --server http://127.0.0.1:18080 --user tester2 --password-env BC_PW
"""

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.request

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tool", "scenario", "generated"))
from inspect_g import (  # noqa: E402
    INSPECT_ACTIVATE, INSPECT_BASE, INSPECT_SCREENSHOT, INSPECT_SEMANTICS, INSPECT_SET_TEXT)

BASE = INSPECT_BASE
APP = None  # macOS .app to bring to the front before each step (see front())


def front():
    """Flutter on macOS draws no frames while its window is covered, so the
    semantics tree and screenshots go stale; activating the app before each
    step keeps them live. No-op when --app is not given (phone/desktop where
    the window is already visible)."""
    if APP:
        subprocess.run(["open", APP], check=False)
        time.sleep(0.8)


def _get(path, timeout=15):
    with urllib.request.urlopen(BASE + path, timeout=timeout) as r:
        return r.read()


def _post(path, body, timeout=15):
    req = urllib.request.Request(
        BASE + path,
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read() or b"{}")


def nodes():
    return json.loads(_get(INSPECT_SEMANTICS))["nodes"]


def labels():
    out = []
    for n in nodes():
        lab = (n.get("label") or "").strip()
        val = (n.get("value") or "").strip()
        if lab or val:
            kind = "field" if "textField" in (n.get("flags") or []) else (
                "button" if "tap" in (n.get("actions") or []) else "text")
            out.append({"id": n.get("id"), "kind": kind, "label": lab, "value": val})
    return out


def find(pattern, kind=None):
    p = pattern.lower()
    for n in labels():
        if p in n["label"].lower() and (kind is None or n["kind"] == kind):
            return n
    return None


def wait_for(pattern, kind=None, timeout=60.0):
    t0 = time.monotonic()
    while time.monotonic() - t0 < timeout:
        try:
            n = find(pattern, kind)
            if n:
                return n, time.monotonic() - t0
        except Exception:
            pass
        time.sleep(0.25)
    return None, time.monotonic() - t0


class Walk:
    def __init__(self, out):
        self.out = out
        self.step = 0
        self.log = []
        os.makedirs(out, exist_ok=True)
        for f in os.listdir(out):
            if f.endswith((".png", ".labels.txt")) or f == "report.json":
                os.remove(os.path.join(out, f))

    def shot(self, name, note=""):
        front()
        self.step += 1
        base = os.path.join(self.out, f"{self.step:02d}-{name}")
        with open(base + ".png", "wb") as f:
            f.write(_get(INSPECT_SCREENSHOT, timeout=30))
        labs = labels()
        with open(base + ".labels.txt", "w") as f:
            for n in labs:
                f.write(f'{n["id"]}\t{n["kind"]}\t{n["label"]!r}\t{n["value"]!r}\n')
        self.log.append({"step": self.step, "name": name, "note": note})
        print(f"[{self.step:02d}] {name} {note}".rstrip(), flush=True)

    def tap(self, pattern, kind="button"):
        front()
        n = find(pattern, kind) or find(pattern)
        if not n:
            raise SystemExit(f"no on-screen element matching {pattern!r}; see last .labels.txt")
        _post(INSPECT_ACTIVATE, {"label": pattern})
        return n

    def fill(self, pattern, text):
        # Flutter exposes setText only on the focused field: tap it first,
        # retrying, since another field may hold autofocus and a covered
        # window delivers the tap only once it is drawn again.
        n = None
        for _ in range(4):
            self.tap(pattern, kind="field")
            time.sleep(1.0)
            front()
            for c in nodes():
                if (c.get("label") or "").lower().startswith(pattern.lower()) and "setText" in (c.get("actions") or []):
                    n = c
                    break
            if n:
                break
        if not n:
            raise SystemExit(f"field {pattern!r} did not take focus; see last .labels.txt")
        r = _post(INSPECT_SET_TEXT, {"id": n["id"], "text": text})
        if r.get("error"):
            raise SystemExit(f"setText {pattern!r}: {r}")
        return n

    def save(self):
        with open(os.path.join(self.out, "report.json"), "w") as f:
            json.dump(self.log, f, ensure_ascii=False, indent=1)


def until_one_of(patterns, timeout, w, tag):
    """Poll the screen until a label containing one of `patterns` shows up;
    screenshot every distinct intermediate screen on the way."""
    t0 = time.monotonic()
    seen = None
    while time.monotonic() - t0 < timeout:
        front()
        labs = labels()
        key = tuple(sorted(n["label"] for n in labs))
        for p in patterns:
            for n in labs:
                if p.lower() in n["label"].lower():
                    return p, time.monotonic() - t0
        if key != seen:
            seen = key
            w.shot(f"{tag}-waiting", f"t+{time.monotonic() - t0:.1f}s")
        time.sleep(0.5)
    return None, time.monotonic() - t0


def main():
    global APP
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default="build/ux-add-account")
    ap.add_argument("--app", help="macOS BareChat.app to keep in front (needed on macOS)")
    ap.add_argument("--server", required=True)
    ap.add_argument("--user", required=True)
    ap.add_argument("--password-env", help="name of the env var holding the password")
    args = ap.parse_args()
    APP = args.app
    password = os.environ.get(args.password_env) if args.password_env else None

    w = Walk(args.out)
    w.shot("start")

    t0 = time.monotonic()
    w.tap("Add or switch accounts")
    hit, dt = until_one_of(["BareChat Login", "Add account"], 20, w, "open")
    w.shot("after-account-icon", f"{hit!r} in {dt:.1f}s")
    if hit == "Add account":
        w.tap("Add account")
        hit, dt = until_one_of(["BareChat Login"], 20, w, "open-login")
        w.shot("login-screen", f"{hit!r} in {dt:.1f}s")

    w.fill("Homeserver", args.server)
    time.sleep(1.5)
    w.shot("homeserver-filled")
    w.fill("Username", args.user)
    time.sleep(0.5)
    w.shot("username-filled")

    if not password:
        w.save()
        print("no password given: stopped before the password field", flush=True)
        return 0

    w.fill("Password", password)
    time.sleep(0.5)
    w.shot("password-filled")
    w.tap("Sign in")
    t_sign = time.monotonic()
    hit, dt = until_one_of(["Chats (", "error", "failed", "invalid", "incorrect", "could not", "unreachable"], 120, w, "sign-in")
    w.shot("after-sign-in", f"{hit!r} after {dt:.1f}s")
    if hit == "Chats (":
        w.tap("Add or switch accounts")
        hit2, dt2 = until_one_of(["Add account"], 20, w, "switcher")
        w.shot("switcher-with-two", f"{hit2!r} in {dt2:.1f}s")
    w.log.append({"total_s": round(time.monotonic() - t0, 1), "sign_in_s": round(time.monotonic() - t_sign, 1)})
    w.save()
    return 0


if __name__ == "__main__":
    sys.exit(main())
