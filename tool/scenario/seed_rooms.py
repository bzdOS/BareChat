#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Fill a throwaway matrix server on this machine with a large account: --rooms rooms of --members members
#   each, one message per room, and write the two accounts that are in all of them to a credentials file.
# intent: The freeze on switching accounts shows only on a big account; the performance run needs one made to order.
# context: Loopback servers only. The server closes registration behind a one-time token (fresh_accounts.register).
#   Passwords never reach argv, stdout or stderr; the file holds two `user=password` lines, mode 600.
# PUBLIC_API: require_loopback(hs), seed(hs, token_file, out, rooms, members, workers, history, spaces), main(argv)
# END_AI_HEADER
"""Run: python3 tool/scenario/seed_rooms.py --hs http://127.0.0.1:PORT --token-file F --accounts F"""
import argparse
import os
import secrets
import sys
import urllib.parse
from concurrent.futures import ThreadPoolExecutor

import fresh_accounts
import peer_core


# START_REQUIRE_LOOPBACK
# purpose: Refuse any server that is not on this machine: seeding writes thousands of events.
# input: hs — base URL. output: hs without a trailing slash; SystemExit otherwise.
# END_REQUIRE_LOOPBACK
def require_loopback(hs):
    host = urllib.parse.urlsplit(hs).hostname
    if host not in ("127.0.0.1", "localhost", "::1"):
        raise SystemExit("seed_rooms: the server must be on 127.0.0.1")
    return hs.rstrip("/")


# START_CALL
# purpose: One client-API request that must succeed. input: hs, method, endpoint path, token, body.
# output: parsed JSON; SystemExit naming the path and the status.
# END_CALL
def _call(hs, method, rel, token=None, body=None):
    status, reply = peer_core.http_call(hs, method, peer_core.API + rel, token, body, timeout=60)
    if status != 200:
        raise SystemExit("seed_rooms: %s %s: HTTP %s %s" % (method, rel.split("/")[1], status, reply.get("errcode", "")))
    return reply


# START_SEED
# purpose: Register the members, create the rooms as the first one, join the rest, post `history` messages per
#   room and group the rooms into `spaces` spaces.
# input: hs, token_file (the server's registration-token file), out (credentials file), rooms, members, workers,
#   history (messages per room, by members in turn), spaces.
# output: (member access tokens, room ids), for a caller that keeps the rooms talking. sideEffects: accounts,
#   rooms, spaces and messages on the server; the credentials file (first two members).
# END_SEED
def seed(hs, token_file, out, rooms, members, workers=16, history=1, spaces=0):
    accounts = []
    for _ in range(members):
        user, password = "perf_" + secrets.token_hex(4), secrets.token_urlsafe(18)
        fresh_accounts.register(hs, token_file, user, password)
        reply = _call(hs, "POST", peer_core.path("login"), body=peer_core.login_body(user, password))
        accounts.append((user, password, reply["user_id"], reply["access_token"]))
    owner, second = accounts[0], accounts[1]
    others = accounts[1:]

    def one_room(i):
        room = _call(hs, "POST", peer_core.path("create_room"), owner[3],
                     {"name": "perf room %d" % i, "preset": "private_chat", "invite": [a[2] for a in others]})["room_id"]
        for a in others:
            _call(hs, "POST", "/rooms/%s/join" % urllib.parse.quote(room, safe=""), a[3], {})
        for n in range(history):
            _call(hs, "PUT", peer_core.path("send", room, "perf%d_%d" % (i, n)), accounts[(1 + n) % len(accounts)][3],
                  {"msgtype": "m.text", "body": "message %d in room %d" % (n, i)})
        return room

    with ThreadPoolExecutor(workers) as pool:
        ids = list(pool.map(one_room, range(rooms)))
    for n in range(spaces):
        space = _call(hs, "POST", peer_core.path("create_room"), owner[3],
                      {"name": "perf space %d" % n, "preset": "private_chat", "invite": [second[2]],
                       "creation_content": {"type": "m.space"}})["room_id"]
        _call(hs, "POST", "/rooms/%s/join" % urllib.parse.quote(space, safe=""), second[3], {})
        # A quarter of the rooms: the rest stay in the flat chat list, which hides what a space holds.
        for room in ids[:len(ids) // 4][n::spaces]:
            _call(hs, "PUT", "/rooms/%s/state/m.space.child/%s"
                  % (urllib.parse.quote(space, safe=""), urllib.parse.quote(room, safe="")), owner[3],
                  {"via": ["localhost"]})
    fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        f.writelines("%s=%s\n" % (a[0], a[1]) for a in (owner, second))
    return [a[3] for a in accounts], ids


# START_MAIN
# purpose: CLI of seed(). input: argv. output: rc 0 and a one-line summary without any credential.
# END_MAIN
def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--hs", required=True)
    ap.add_argument("--token-file", required=True)
    ap.add_argument("--accounts", required=True)
    ap.add_argument("--rooms", type=int, default=210)
    ap.add_argument("--members", type=int, default=20)
    ap.add_argument("--workers", type=int, default=16)
    ap.add_argument("--history", type=int, default=1)
    ap.add_argument("--spaces", type=int, default=0)
    a = ap.parse_args(argv)
    if a.members < 2:
        ap.error("--members must be at least 2")
    seed(require_loopback(a.hs), a.token_file, a.accounts, a.rooms, a.members, a.workers, a.history, a.spaces)
    print("seeded rooms=%d members=%d" % (a.rooms, a.members))
    return 0


if __name__ == "__main__":
    sys.exit(main())
