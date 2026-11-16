#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_SCENARIO_PEER
# purpose: Second-party chat participant for the device scenario, run as its
#   own host process (the console client of the core) logged in as a second
#   sandbox user: sets up the shared rooms, waits for and decrypts the
#   phone's messages, and replies.
# input: env STAND_HOMESERVER, STAND_ACCOUNTS_FILE, BC_CONSOLE_BIN, SCENARIO_DIR;
#   argv: setup | wait ROOM_KEY SENDER_SHORT TEXT [SECONDS] | reply ROOM_KEY TEXT
# output: one summary line per call, e.g. `peer wait ok room=enc got=1`;
#   rc 0 ok, 1 not ok, 2 usage.
# sideEffects: runs the console client (HTTP to the homeserver, per-user
#   store under SCENARIO_DIR/peer-store); setup creates two rooms; writes
#   SCENARIO_DIR/rooms.json (room ids only, no secrets).
# END_SCENARIO_PEER

import hashlib
import base64
import json
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenario_lib as lib  # noqa: E402


def env(name):
    v = os.environ.get(name, "")
    if not v:
        print("peer: env %s is not set" % name, file=sys.stderr)
        sys.exit(2)
    return v


# purpose: One console-tool call as `user`; returns the parsed JSON dict.
def console(user, pw, args, store_name):
    d = os.path.join(env("SCENARIO_DIR"), "peer-store", store_name)
    os.makedirs(d, exist_ok=True)
    key = base64.b64encode(hashlib.sha256(("bc_and-store-" + store_name).encode()).digest()).decode()
    e = dict(os.environ, BARECHAT_DB_PATH=d, BARECHAT_STORE_KEY=key)
    for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"):
        e.pop(k, None)
    # Password goes on argv of a short-lived child (console tool's own contract).
    r = subprocess.run([env("BC_CONSOLE_BIN"), args[0], user, pw] + args[1:], env=e,
                       capture_output=True, text=True, timeout=180)
    return lib.parse_console(r.stdout)


class Accounts:
    # Lazy name -> password map backed by the shared stand script.
    def __contains__(self, user):
        try:
            lib.password(user)
            return True
        except RuntimeError:
            return False

    def __getitem__(self, user):
        return lib.password(user)


def accounts():
    env("STAND_ACCOUNTS_FILE")
    return Accounts()


def rooms_path():
    return os.path.join(env("SCENARIO_DIR"), "rooms.json")


def main(argv):
    if not argv:
        print("usage: peer.py setup | wait ROOM SENDER TEXT [SECS] | reply ROOM TEXT", file=sys.stderr)
        return 2
    a = accounts()
    peer_u = lib.full_name(os.environ.get("SCENARIO_PEER", "peer"))
    phone_u = lib.full_name(os.environ.get("SCENARIO_PHONE", "phone"))
    if peer_u not in a or phone_u not in a:
        print("peer: accounts missing; run the scenario account step first")
        return 1
    cmd = argv[0]
    if cmd == "setup":
        # The peer creates the rooms and invites the phone user; the phone accepts in its own
        # UI. The phone user is never logged in from the host, so the device's keys stay
        # the ones the app uploaded itself.
        stamp = time.strftime("%H%M%S")
        rooms = {}
        # The server part of a user id is the homeserver's own name, not the URL's host:port,
        # so take it from the peer's own session (an invite to a wrong name is silently lost).
        me = console(peer_u, a[peer_u], ["login"], peer_u)
        uid = ((me.get("session") or {}).get("user_id")) or ""
        if not me.get("ok") or ":" not in uid:
            print("peer setup failed: login: %s" % me.get("error"))
            return 1
        domain = uid.split(":", 1)[1]
        for key, enc in (("plain", False), ("enc", True)):
            args = ["create-room", "bc_and %s %s" % (key, stamp)] + (["--encrypt"] if enc else [])
            r = console(peer_u, a[peer_u], args, peer_u)
            if not r.get("ok"):
                print("peer setup failed: create %s: %s" % (key, r.get("error")))
                return 1
            rid = r["room_id"]
            inv = console(peer_u, a[peer_u], ["invite", rid, "@%s:%s" % (phone_u, domain)], peer_u)
            if not inv.get("ok"):
                print("peer setup failed: invite %s: %s" % (key, inv.get("error")))
                return 1
            rooms[key] = rid
        rooms["names"] = {"plain": "bc_and plain %s" % stamp, "enc": "bc_and enc %s" % stamp}
        with open(rooms_path(), "w") as f:
            json.dump(rooms, f)
        print("peer setup ok rooms=2")
        return 0
    rooms = json.load(open(rooms_path()))
    if cmd == "wait" and len(argv) >= 4:
        key, sender, text = argv[1], lib.full_name(argv[2]), argv[3]
        secs = int(argv[4]) if len(argv) > 4 else 90
        deadline = time.time() + secs
        events = []
        while True:
            r = console(peer_u, a[peer_u], ["timeline", rooms[key], "30"], peer_u)
            events = r.get("events", [])
            uid = [e["sender"] for e in events if e.get("sender", "").startswith("@" + sender + ":")]
            full = uid[0] if uid else ""
            if full and lib.message_received(events, full, text):
                print("peer wait ok room=%s got=1 undecryptable=%d" % (key, lib.undecryptable(events)))
                return 0
            if time.time() > deadline:
                print("peer wait FAIL room=%s got=0 undecryptable=%d" % (key, lib.undecryptable(events)))
                return 1
    if cmd == "reply" and len(argv) >= 3:
        r = console(peer_u, a[peer_u], ["send", rooms[argv[1]], argv[2]], peer_u)
        print("peer reply %s room=%s" % ("ok" if r.get("ok") else "FAIL", argv[1]))
        return 0 if r.get("ok") else 1
    print("peer: bad arguments", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
