# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_RECOVERY_KEY_CHECK
# purpose: headless check through the console client, on its own server, that the recovery key a user saved
#   stays the key of the account: checking it changes nothing, a later device restores with it, and only the
#   explicit "new key" step replaces it.
# input: argv = output dir. env: BC_CONSOLE_BIN (console binary), MATRIX_HS_BIN (server binary).
# output: one "ok|FAIL <step>" line each, then PASS or FAIL; rc 0, 1 (a step failed) or 2 (env missing).
# sideEffects: starts and stops its own server on a free loopback port; key files (mode 600) and stores in
#   the output dir. No key or password is printed.
# END_RECOVERY_KEY_CHECK

import os
import secrets
import sys
import uuid

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path[:0] = [HERE, os.path.join(HERE, "..", "scenario")]

import fresh_accounts  # noqa: E402
import new_device  # noqa: E402
import perf_switch  # noqa: E402


def read(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


def main(argv):
    missing = [k for k in ("BC_CONSOLE_BIN", "MATRIX_HS_BIN") if not os.environ.get(k)]
    if missing or len(argv) != 1:
        print("usage: recovery_key_check.py <outdir>; env BC_CONSOLE_BIN MATRIX_HS_BIN", file=sys.stderr)
        return 2
    out = os.path.abspath(argv[0])
    os.makedirs(out, exist_ok=True)
    server, hs, token_file = perf_switch.start_server(os.environ["MATRIX_HS_BIN"], out)
    failed = []

    def check(name, good, detail=""):
        print("%s %s%s" % ("ok  " if good else "FAIL", name, "" if good else ": " + detail))
        if not good:
            failed.append(name)

    try:
        os.environ["BARECHAT_HS"] = hs
        call = new_device.real_call_factory(out)

        def account(label):
            user, password = label + uuid.uuid4().hex[:8], secrets.token_urlsafe(18)
            fresh_accounts.register(hs, token_file, user, password)
            pwfile = os.path.join(out, label + ".pw")
            with os.fdopen(os.open(pwfile, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w") as f:
                f.write(password)
            return new_device.Ident(label, user, pwfile)

        me, other = account("me"), account("other")
        key1, key2, foreign = (os.path.join(out, n) for n in ("key1.txt", "key2.txt", "foreign.txt"))

        def step(who, store, *args):
            r = call(who, store, list(args))
            return r, "state=%s error=%s" % (r.get("state"), str(r.get("error"))[:200])

        # the account's first device: the key is given here, once
        r, why = step(me, "d1", "login")
        check("first device signs in", r.get("ok"), why)
        r, why = step(me, "d1", "ensure-backup", key1)
        check("creating the backup gives the key", r.get("state") == "created" and read(key1), why)
        body = "recovery-check-" + uuid.uuid4().hex[:8]
        r, why = step(me, "d1", "create-room", "recovery-check", "--encrypt")
        room = r.get("room_id")
        check("encrypted room", bool(room), why)
        r, why = step(me, "d1", "send", room or "!none", body)
        check("message sent", r.get("ok"), why)
        step(me, "d1", "sync")

        # what the backup page does with a saved key
        r, why = step(me, "d1", "check-key", "@" + key1)
        check("the saved key is confirmed", r.get("state") == "valid", why)
        again = os.path.join(out, "again.txt")
        r, why = step(me, "d1", "ensure-backup", again)
        check("asking again issues no other key", not os.path.exists(again), why)
        r, why = step(me, "d1", "check-key", "@" + key1)
        check("the same key a second time", r.get("state") == "valid", why)
        step(other, "o1", "login")
        step(other, "o1", "ensure-backup", foreign)
        r, why = step(me, "d1", "check-key", "@" + foreign)
        check("another account's key is refused", r.get("state") == "wrong_key", why)

        def reads(store):
            r, _ = step(me, store, "timeline", room or "!none", "30")
            return any(e.get("body") == body for e in r.get("events", []))

        # a later device, after the page was used: the OLD key still restores
        step(me, "d2", "login")
        step(me, "d2", "sync")
        r, why = step(me, "d2", "recover-backup", "@" + key1)
        check("a new device restores with the saved key", r.get("ok"), why)
        check("and reads the earlier message", reads("d2"), "not readable")

        # a device without the secrets must not replace the storage
        step(me, "d3", "login")
        r, why = step(me, "d3", "new-key", os.path.join(out, "never.txt"))
        check("a device without the keys makes no new key", r.get("state") == "needs_recovery_key"
              and not os.path.exists(os.path.join(out, "never.txt")), why)
        r, why = step(me, "d1", "check-key", "@" + key1)
        check("the saved key is still the key", r.get("state") == "valid", why)

        # the explicit new key: the old one stops, the new one restores
        r, why = step(me, "d1", "new-key", key2)
        check("new key on request", r.get("state") == "created" and read(key2) and read(key2) != read(key1), why)
        step(me, "d4", "login")
        step(me, "d4", "sync")
        r, why = step(me, "d4", "check-key", "@" + key1)
        check("the old key is refused", r.get("state") == "wrong_key", why)
        r, why = step(me, "d4", "recover-backup", "@" + key1)
        check("the old key restores nothing", not r.get("ok"), why)
        r, why = step(me, "d4", "recover-backup", "@" + key2)
        check("the new key restores", r.get("ok"), why)
        check("and reads the earlier message with it", reads("d4"), "not readable")
    finally:
        perf_switch.stop(server)
    print("FAIL: %d step(s)" % len(failed) if failed else "PASS")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
