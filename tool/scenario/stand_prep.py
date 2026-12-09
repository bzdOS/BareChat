#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_MODULE_STAND_PREP
# MODULE: stand_prep.py
# purpose: Shared preparation of the stand accounts for every scenario (Android, Windows, Linux): delete the
#   devices and rooms earlier runs left on each account through `bc_console prune-devices` and `prune-rooms` (unseen for STAND_DEVICE_STALE_HOURS,
#   default 24; the console's own device is signed out again). Dead devices have no one-time keys left and put an
#   encrypted send into the key-claim back-off.
# input: CLI `stand_prep.py prune <user>...` (full user names). Env: STAND_ACCOUNTS_FILE (lines user=password, the
#   password is read here and goes to the console on stdin only, never argv or output), STAND_HOMESERVER, the console
#   binary from BC_CONSOLE_BIN, STAND_CONSOLE_BIN, PB_CONSOLE_BIN or WL_CONSOLE_BIN, optional STAND_DEVICE_STALE_HOURS.
# output: per account `peer prune <label>: deleted N of M listed|<reason>` (devices), then
#   `peer prune-rooms <label>: left N of M joined, K invites, F failed|<reason>` (rooms the account or its peers created,
#   bc_console prune-rooms --peer <the run's other accounts>). Exit code is always 0: a failed
#   prune is a note, never a verdict.
# sideEffects: runs bc_console against the homeserver with a throw-away store dir.
# END_MODULE_STAND_PREP
import base64
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile

CONSOLE_VARS = ("BC_CONSOLE_BIN", "STAND_CONSOLE_BIN", "PB_CONSOLE_BIN", "WL_CONSOLE_BIN")


def console_binary(environ):
    for name in CONSOLE_VARS:
        p = environ.get(name, "")
        if p:
            return p if os.path.isfile(p) and os.access(p, os.X_OK) else ""
    return ""


def password_of(user, path):
    """Last `user=password` line of the accounts file, or ''."""
    pw = ""
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                if line.startswith(user + "="):
                    pw = line[len(user) + 1:].rstrip("\n")
    except OSError:
        return ""
    return pw


def console_call(verb, user, extra, label, binpath, hs, accounts_file, run=subprocess.run):
    """One bc_console call as `user` with the password on stdin -> (note, answer dict or None); never raises."""
    pw = ""
    d = tempfile.mkdtemp(prefix="stand-prep-")
    try:
        pw = password_of(user, accounts_file)
        if not pw:
            return "peer %s %s: no password in the accounts file" % (verb, label), None
        key = base64.b64encode(hashlib.sha256(("stand-prep-" + user).encode()).digest()).decode()
        env = {k: v for k, v in os.environ.items() if k not in
               ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy")}
        env.update(BARECHAT_DB_PATH=d, BARECHAT_STORE_KEY=key, BARECHAT_HS=hs)
        r = run([binpath, verb, user, "-"] + extra + ["--logout-self"],
                input=pw + "\n", capture_output=True, text=True, env=env, timeout=300)
        last = (r.stdout or "").strip().splitlines()
        try:
            ans = json.loads(last[-1]) if last else {}
        except ValueError:
            ans = {}
        if r.returncode == 0 and ans.get("ok"):
            return "", ans
        why = ans.get("error") or ((r.stderr or "").strip().splitlines() or ["no answer"])[-1]
        return ("peer %s %s: failed rc=%s %s" % (verb, label, r.returncode, str(why)[:200])).replace(pw, "<pw>"), None
    except Exception as ex:  # noqa: BLE001 - hygiene must never change a run
        return "peer %s %s: %s" % (verb, label, type(ex).__name__), None
    finally:
        shutil.rmtree(d, ignore_errors=True)


def prune_one(user, label, binpath, hs, accounts_file, hours, run=subprocess.run, peers=()):
    """-> note lines (devices, then rooms); never raises, never contains the password.
    `peers`: the run's other accounts; rooms they created count as this account's own."""
    note, ans = console_call("prune-devices", user, ["--older-than-hours", str(hours)], label, binpath, hs, accounts_file, run)
    lines = ["peer prune %s: deleted %s of %s listed" % (label, ans.get("deleted"), ans.get("listed"))] if ans else [note.replace("peer prune-devices", "peer prune")]
    extra = ["--older-than-hours", str(hours)]
    for p in peers:
        extra += ["--peer", p]
    note, ans = console_call("prune-rooms", user, extra, label, binpath, hs, accounts_file, run)
    lines.append("peer prune-rooms %s: left %s of %s joined, %s invites, %s failed" % (
        label, ans.get("left"), ans.get("joined"), ans.get("invited"), ans.get("failed")) if ans else note)
    return lines


def prune_accounts(users, labels=None, environ=None, run=subprocess.run):
    """-> note lines, one per account; never raises. labels default to the user names."""
    environ = os.environ if environ is None else environ
    labels = labels or users
    try:
        binpath = console_binary(environ)
        if not binpath:
            return ["peer prune: skipped, no executable console in %s" % "/".join(CONSOLE_VARS)]
        hs = environ.get("STAND_HOMESERVER", "").rstrip("/")
        path = environ.get("STAND_ACCOUNTS_FILE", "")
        hours = environ.get("STAND_DEVICE_STALE_HOURS", "24")
        lines = []
        for u, lab in zip(users, labels):
            lines += prune_one(u, lab, binpath, hs, path, hours, run, [x for x in users if x != u])
        return lines
    except Exception as ex:  # noqa: BLE001
        return ["peer prune: %s" % type(ex).__name__]


def main(argv):
    if len(argv) < 3 or argv[1] != "prune":
        print("usage: stand_prep.py prune <user>...")
        return 0
    users = argv[2:]
    # the log of a published run names no login: the CLI labels by position
    for line in prune_accounts(users, ["account%d" % (i + 1) for i in range(len(users))]):
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
