# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_NEW_DEVICE_E2EE
# purpose: headless two-party E2EE check through the console client: B signs in on a
#   NEW device after A and B1 already talked, then A must reach B2 and B2 must reach A.
# input: argv = output dir [--variant sync|nosync|both|history] [--reset-lost-backup]. env (names only):
#   E2EE_A_USER, E2EE_A_PASSWORD_FILE, E2EE_B_USER, E2EE_B_PASSWORD_FILE,
#   BARECHAT_HS (homeserver), BC_CONSOLE_BIN (console binary). Existing accounts only.
#   optional E2EE_B_RECOVERY_KEY_FILE: recovery key of B's existing backup, used by the
#   history variant when the account already has one (the key is then not returned again).
#   --reset-lost-backup: with no such key file, the history variant resets the account's
#   backup (console reset-backup) instead of stopping; old history only in the old backup is lost.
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
#
# history variant: messages sent BEFORE the new device existed. Order: B1 ensure-backup
# (key to a mode-600 file written by the console, never printed) -> A sends m_hist ->
# B1 syncs (uploads the room key to the backup) -> B2 on a new store -> read m_hist
# without restore (baseline, not required) -> B2 recover-backup with the key file ->
# read m_hist again (required). Not part of "both": it creates a backup on the account.

import argparse
import base64
import hashlib
import json
import os
import re
import subprocess
import sys
import uuid

REQUIRED_ENV = ("E2EE_A_USER", "E2EE_A_PASSWORD_FILE", "E2EE_B_USER",
                "E2EE_B_PASSWORD_FILE", "BARECHAT_HS", "BC_CONSOLE_BIN")
LOGIN_MASK = re.compile(r"b[ce]_[a-z]+_[a-z0-9]+")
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
        for path in (a.pwfile, b.pwfile, os.environ.get("E2EE_B_RECOVERY_KEY_FILE", "")):
            self.add_secret_file(path)

    def scrub(self, text):
        text = str(text)
        for s in self.secrets:
            text = text.replace(s, "?")
        return LOGIN_MASK.sub("<L>", text)

    reset_lost_backup = False

    def log(self, msg):
        self.logf.write(self.scrub(msg) + "\n")
        self.logf.flush()

    def step(self, ident, store, args):
        r = self.call(ident, store, args)
        self.log("%s %s %s -> ok=%s" % (ident.label, store, args[0], r.get("ok")))
        if not r.get("ok"):
            self.log("%s %s %s error: %s" % (ident.label, store, args[0], self.err_text(r)))
        return r

    def err_text(self, r):
        """The console's failure text (state + error), scrubbed, one line, capped."""
        parts = ["state=%s" % r["state"]] if r.get("state") else []
        parts.append(str(r.get("error") or "no error text"))
        return self.scrub(" ".join(parts).replace("\n", " "))[:300]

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

    def history(self):
        v, tag = "history", uuid.uuid4().hex[:8]
        sa, sb1, sb2 = "history-A", "history-B1", "history-B2"
        mh = "e2ee-%s-history-m_hist" % tag
        for args in (["login"], ["sync"]):
            if not self.step(self.a, sa, args).get("ok"):
                return self.row(v, "setup", True, False, "", "setup step failed: " + args[0])
        room = self.step(self.a, sa, ["create-room", "e2ee-check-" + tag, "--encrypt"]).get("room_id")
        lb = self.step(self.b, sb1, ["login"])
        buid = (lb.get("session") or {}).get("user_id")
        if not (room and buid):
            return self.row(v, "setup", True, False, "", "room or B login failed")
        for ident, store, args in [(self.a, sa, ["invite", room, buid]), (self.b, sb1, ["sync"]),
                                   (self.b, sb1, ["join", room]), (self.b, sb1, ["sync"])]:
            if not self.step(ident, store, args).get("ok"):
                return self.row(v, "setup", True, False, "", "setup step failed: " + args[0])
        # 1. B1 makes sure the account has a key backup; the console writes the key to a file.
        keyfile = run_keyfile = os.path.join(self.out, "recovery-key-%s.txt" % tag)
        eb = self.step(self.b, sb1, ["ensure-backup", keyfile])
        if os.path.exists(keyfile):
            self.add_secret_file(keyfile)
        else:
            keyfile = os.environ.get("E2EE_B_RECOVERY_KEY_FILE", "")
            if keyfile and os.path.exists(keyfile):
                self.add_secret_file(keyfile)
            else:
                keyfile = ""
        if eb.get("state") == "needs_recovery_key" and keyfile:
            # The account already has a backup and this fresh device lacks its keys:
            # import them with the supplied recovery key so B1 can back up m_hist.
            eb = self.step(self.b, sb1, ["recover-backup", "@" + keyfile])
            if not eb.get("ok"):
                return self.row(v, "setup", True, False, "", "B1 restore with E2EE_B_RECOVERY_KEY_FILE failed: " + self.err_text(eb))
        elif eb.get("state") == "needs_recovery_key" and self.reset_lost_backup:
            # Nobody holds the key of the existing backup: reset it (the old server backup is
            # deleted, history only that backup held is lost) and carry on with the new key.
            eb = self.step(self.b, sb1, ["reset-backup", run_keyfile])
            if not (eb.get("ok") and os.path.exists(run_keyfile)):
                return self.row(v, "setup", True, False, "", "reset of the lost backup failed: " + self.err_text(eb))
            keyfile = run_keyfile
            self.add_secret_file(keyfile)
        elif eb.get("state") == "needs_recovery_key":
            return self.row(v, "setup", True, False, "", "account B already has a key backup and this device lacks its "
                            "keys: set E2EE_B_RECOVERY_KEY_FILE or pass --reset-lost-backup "
                            "(state=needs_recovery_key, not an error)")
        elif not eb.get("ok") or not keyfile:
            return self.row(v, "setup", True, False, "", "no recovery key (ensure-backup %s)" % self.err_text(eb))
        # 2. A sends m_hist before B has a second device; B1 receives it (and backs the key up).
        sh = self.step(self.a, sa, ["send", room, mh])
        if not sh.get("ok"):
            return self.row(v, "setup", True, False, "", "A send m_hist failed")
        self.step(self.b, sb1, ["sync"])
        ok, eid, why = self.saw(self.b, sb1, room, mh)
        self.row(v, "A->B1 m_hist", True, ok, eid or sh.get("event_id", ""), why)
        # 3. New device, fresh store, no restore yet.
        lb2 = self.step(self.b, sb2, ["login"])
        d1 = (lb.get("session") or {}).get("device_id")
        d2 = (lb2.get("session") or {}).get("device_id")
        if not lb2.get("ok") or (d1 and d1 == d2):
            return self.row(v, "setup", True, False, "", "B2 is not a new device")
        self.step(self.b, sb2, ["sync"])
        ok, eid, why = self.saw(self.b, sb2, room, mh)
        self.row(v, "m_hist on B2 before restore (baseline)", False, ok, eid, why)
        # 4. Restore from the backup, then read again: now it must decrypt.
        rr = self.step(self.b, sb2, ["recover-backup", "@" + keyfile])
        if not rr.get("ok"):
            return self.row(v, "m_hist on B2 after restore", True, False, "",
                            "restore failed: %s" % self.err_text(rr))
        ok, eid, why = self.saw(self.b, sb2, room, mh)
        self.row(v, "m_hist on B2 after restore", True, ok, eid, why)

    def add_secret_file(self, path):
        try:
            key = open(path).read().strip()
        except OSError:
            return
        if key:
            self.secrets.append(key)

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
    ap.add_argument("--variant", choices=("sync", "nosync", "both", "history"), default="both")
    ap.add_argument("--reset-lost-backup", action="store_true",
                    help="history variant: when the account's backup exists and no recovery key is "
                         "supplied, delete that backup and create a new one (old-only history is lost)")
    ns = ap.parse_args(argv)
    missing = [k for k in REQUIRED_ENV if not os.environ.get(k)]
    if missing:
        print("refusing to run: missing env " + ", ".join(missing), file=sys.stderr)
        return 2
    os.makedirs(ns.outdir, exist_ok=True)
    a = Ident("A", os.environ["E2EE_A_USER"], os.environ["E2EE_A_PASSWORD_FILE"])
    b = Ident("B", os.environ["E2EE_B_USER"], os.environ["E2EE_B_PASSWORD_FILE"])
    run = Run(ns.outdir, a, b, call or real_call_factory(ns.outdir))
    run.reset_lost_backup = ns.reset_lost_backup
    for v in (("sync", "nosync") if ns.variant == "both" else (ns.variant,)):
        run.history() if v == "history" else run.variant(v)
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
