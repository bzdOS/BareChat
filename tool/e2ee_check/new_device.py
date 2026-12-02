# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_NEW_DEVICE_E2EE
# purpose: headless two-party E2EE check through the console client: B signs in on a
#   NEW device after A and B1 already talked, then A must reach B2 and B2 must reach A.
# input: argv = output dir [--variant sync|nosync|both]. env (names only):
#   E2EE_A_USER, E2EE_A_PASSWORD_FILE, E2EE_B_USER, E2EE_B_PASSWORD_FILE,
#   BARECHAT_HS (homeserver), BC_CONSOLE_BIN (console binary). Existing accounts only.
# output: results.tsv + results.json + log.txt in the output dir; stdout names only A/B.
#   exit 0 if every required check passed, 1 if one failed, 2 if the env is missing.
# sideEffects: runs the console (network) per step; never registers; writes the out dir.
# END_NEW_DEVICE_E2EE
#
# Console commands are separate processes, so "the same long-running process" cannot
# be modelled exactly: the 60 s re-query TTL is per process. The nosync variant (A
# sends m2 from a new process on the same A store, no sync in between) covers the
# store state plus the re-query path; a fresh process has no TTL entry to hide behind.
# Tokens cannot mint a new device, so accounts are given by password file; the
# password reaches the console as "@file", never on argv or in logs.

import argparse
import base64
import hashlib
import json
import os
import subprocess
import sys
import uuid

REQUIRED_ENV = ("E2EE_A_USER", "E2EE_A_PASSWORD_FILE", "E2EE_B_USER",
                "E2EE_B_PASSWORD_FILE", "BARECHAT_HS", "BC_CONSOLE_BIN")
FIELDS = ("variant", "direction", "required", "decrypted", "event_id", "reason")


class Ident:
    def __init__(self, label, user, pwfile):
        self.label, self.user, self.pwfile = label, user, pwfile


class Run:
    def __init__(self, outdir, a, b, call):
        self.out, self.a, self.b, self.call = outdir, a, b, call
        self.rows, self.logf = [], open(os.path.join(outdir, "log.txt"), "a")
        self.secrets = [s for s in (a.user, b.user, a.user.split(":")[0].lstrip("@"),
                                    b.user.split(":")[0].lstrip("@")) if s]

    def scrub(self, text):
        text = str(text)
        for s in self.secrets:
            text = text.replace(s, "?")
        return text

    def log(self, msg):
        self.logf.write(self.scrub(msg) + "\n")
        self.logf.flush()

    def step(self, ident, store, args):
        r = self.call(ident, store, args)
        self.log("%s %s %s -> ok=%s" % (ident.label, store, args[0], r.get("ok")))
        return r

    def row(self, variant, direction, required, decrypted, event_id, reason):
        row = dict(variant=variant, direction=direction, required=required,
                   decrypted=decrypted, event_id=event_id, reason=self.scrub(reason))
        self.rows.append(row)
        self.log("check " + json.dumps(row))

    def saw(self, ident, store, room, body):
        r = self.step(ident, store, ["timeline", room, "30"])
        if not r.get("ok"):
            return False, "", "timeline failed"
        for ev in r.get("events", []):
            if ev.get("body") == body:
                return True, ev.get("event_id", ""), ""
        return False, "", "body not readable in timeline"

    def variant(self, v):
        tag = uuid.uuid4().hex[:8]
        sa, sb1, sb2 = "%s-A" % v, "%s-B1" % v, "%s-B2" % v
        m1, m2, m3 = ("e2ee-%s-%s-%s" % (tag, v, n) for n in ("m1", "m2", "m3"))
        steps = [(self.a, sa, ["login"]), (self.a, sa, ["sync"])]
        for ident, store, args in steps:
            if not self.step(ident, store, args).get("ok"):
                return self.row(v, "setup", True, False, "", "setup step failed: " + args[0])
        r = self.step(self.a, sa, ["create-room", "e2ee-check-" + tag, "--encrypt"])
        room = r.get("room_id")
        lb = self.step(self.b, sb1, ["login"])
        buid = (lb.get("session") or {}).get("user_id")
        if not (room and buid):
            return self.row(v, "setup", True, False, "", "room or B login failed")
        for ident, store, args in [(self.a, sa, ["invite", room, buid]), (self.b, sb1, ["sync"]),
                                   (self.b, sb1, ["join", room]), (self.b, sb1, ["sync"])]:
            if not self.step(ident, store, args).get("ok"):
                return self.row(v, "setup", True, False, "", "setup step failed: " + args[0])
        s1 = self.step(self.a, sa, ["send", room, m1])
        ok, eid, why = self.saw(self.b, sb1, room, m1) if s1.get("ok") else (False, "", "send failed")
        self.row(v, "A->B1 m1", True, ok, eid or s1.get("event_id", ""), why)
        # New device: fresh store dir, no --device-id, so the server mints a new device.
        lb2 = self.step(self.b, sb2, ["login"])
        d1 = (lb.get("session") or {}).get("device_id")
        d2 = (lb2.get("session") or {}).get("device_id")
        if not lb2.get("ok") or (d1 and d1 == d2):
            return self.row(v, "setup", True, False, "", "B2 is not a new device")
        self.step(self.b, sb2, ["sync"])
        if v == "sync":
            self.step(self.a, sa, ["sync"])
        s2 = self.step(self.a, sa, ["send", room, m2])
        self.step(self.b, sb2, ["sync"])
        ok, eid, why = self.saw(self.b, sb2, room, m2) if s2.get("ok") else (False, "", "send failed")
        self.row(v, "A->B2 m2", True, ok, eid or s2.get("event_id", ""), why)
        s3 = self.step(self.b, sb2, ["send", room, m3])
        self.step(self.a, sa, ["sync"])
        ok, eid, why = self.saw(self.a, sa, room, m3) if s3.get("ok") else (False, "", "send failed")
        self.row(v, "B2->A m3", True, ok, eid or s3.get("event_id", ""), why)
        ok, eid, why = self.saw(self.b, sb2, room, m1)
        self.row(v, "history m1 on B2 (expected no until backup)", False, ok, eid, why)


def real_call_factory(outdir):
    def call(ident, store, args):
        d = os.path.join(outdir, "stores", store)
        os.makedirs(d, exist_ok=True)
        key = base64.b64encode(hashlib.sha256(("e2ee-check-" + store).encode()).digest()).decode()
        e = dict(os.environ, BARECHAT_DB_PATH=d, BARECHAT_STORE_KEY=key)
        for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"):
            e.pop(k, None)
        e.pop("BC_TOKEN_FILE", None)
        cmd = [os.environ["BC_CONSOLE_BIN"], args[0], ident.user, "@" + ident.pwfile] + args[1:]
        try:
            r = subprocess.run(cmd, env=e, capture_output=True, text=True, timeout=180)
        except subprocess.TimeoutExpired:
            return {"ok": False, "error": "timeout"}
        for line in reversed(r.stdout.splitlines()):
            try:
                return json.loads(line)
            except ValueError:
                continue
        return {"ok": False, "error": "no json from console"}
    return call


def main(argv, call=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("outdir")
    ap.add_argument("--variant", choices=("sync", "nosync", "both"), default="both")
    ns = ap.parse_args(argv)
    missing = [k for k in REQUIRED_ENV if not os.environ.get(k)]
    if missing:
        print("refusing to run: missing env " + ", ".join(missing), file=sys.stderr)
        return 2
    os.makedirs(ns.outdir, exist_ok=True)
    a = Ident("A", os.environ["E2EE_A_USER"], os.environ["E2EE_A_PASSWORD_FILE"])
    b = Ident("B", os.environ["E2EE_B_USER"], os.environ["E2EE_B_PASSWORD_FILE"])
    run = Run(ns.outdir, a, b, call or real_call_factory(ns.outdir))
    for v in (("sync", "nosync") if ns.variant == "both" else (ns.variant,)):
        run.variant(v)
    with open(os.path.join(ns.outdir, "results.tsv"), "w") as f:
        f.write("\t".join(FIELDS) + "\n")
        for r in run.rows:
            f.write("\t".join(str(r[k]) for k in FIELDS) + "\n")
    with open(os.path.join(ns.outdir, "results.json"), "w") as f:
        json.dump(run.rows, f, indent=1)
    bad = [r for r in run.rows if r["required"] and not r["decrypted"]]
    for r in run.rows:
        print("%s | %s | required=%s | decrypted=%s" % (r["variant"], r["direction"],
              r["required"], "yes" if r["decrypted"] else "no"))
    print("FAIL: %d required check(s) failed" % len(bad) if bad else "PASS")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
