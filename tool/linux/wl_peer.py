#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_PEER
# purpose: Console Matrix client for the second side of the wayland scenario: sign in,
#   create a room, send, wait for a message, read the room's encryption state.
# intent: Passwords come on stdin only; the access token is written to a 600 file, never
#   printed. Every command prints one short line and exits 0 on success, 1 otherwise.
# context: Env WL_HS_URL (homeserver base URL). Used by wl_scenario.sh.
# END_WL_PEER
import os
import re
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario"))
import peer_core as P  # noqa: E402  (the http verbs and their one fetch / sender-match layer live there)

BASE = os.environ.get("WL_HS_URL", "").rstrip("/")
LIST_NAME = re.compile(r"^(scen|scn)-")
STALE_NAME = re.compile(r"^(scn|lite)-[0-9]+$")


def token_of(path):
    with open(path) as f:
        return f.read().strip()


def _emit(res):
    """(rc, stdout text, stderr text) -> print and return the exit code."""
    rc, out, err = res
    if err:
        print(err, file=sys.stderr)
    print(out)
    return rc


def cmd_login(user, tokfile):
    return _emit(P.http_login(BASE, user, sys.stdin.read().strip(), tokfile))


def cmd_logout(tokfile):
    if not os.path.isfile(tokfile):
        print("no token")
        return 0
    return _emit(P.http_logout(BASE, token_of(tokfile)))


def cmd_leave(tokfile, room):
    if not os.path.isfile(tokfile):
        print("no token")
        return 1
    return _emit(P.http_leave(BASE, token_of(tokfile), room))


def cmd_list_stale(tokfile, label="?"):
    return _emit(P.http_list_stale(BASE, token_of(tokfile), label, LIST_NAME))


def cmd_create(tokfile, name, invitee="", enc=""):
    return _emit(P.http_create(BASE, token_of(tokfile), name, invitee, enc))


def cmd_send(tokfile, room, body):
    return _emit(P.http_send(BASE, token_of(tokfile), room, body))


def cmd_wait(tokfile, room, needle, secs, sender_part=""):
    return _emit(P.http_wait(BASE, token_of(tokfile), room, needle, secs, sender_part))


def cmd_ids(tokfile, room, sender_part):
    return _emit(P.http_ids(BASE, token_of(tokfile), room, sender_part))


def cmd_newmsg(tokfile, room, needle, secs, sender_part, known=""):
    return _emit(P.http_newmsg(BASE, token_of(tokfile), room, needle, secs, sender_part, known))


def cmd_raw(tokfile, room, sender_part):
    return _emit(P.http_raw(BASE, token_of(tokfile), room, sender_part))


def cmd_redact(tokfile, room, sender_part):
    return _emit(P.http_redact(BASE, token_of(tokfile), room, sender_part))


def cmd_enc(tokfile, room):
    return _emit(P.http_enc(BASE, token_of(tokfile), room))


def cmd_joined(tokfile, room, user, secs):
    return _emit(P.http_joined(BASE, token_of(tokfile), room, user, secs))


def cmd_select_stale(keep):
    """Test hook: tab-separated room_id, name, membership lines on stdin; prints the room ids to decline."""
    rows = [tuple((ln.rstrip("\n").split("\t") + ["", ""])[:3]) for ln in sys.stdin if ln.strip()]
    for rid, _name in P.select_stale(rows, keep, STALE_NAME):
        print(rid)
    return 0


def cmd_decline_old(tokfile, keep):
    return _emit(P.http_decline_old(BASE, token_of(tokfile), keep, STALE_NAME))


def cmd_uploadlimit(tokfile):
    return _emit(P.http_uploadlimit(BASE, token_of(tokfile)))


def main(argv):
    if len(argv) == 3 and argv[1] == "select-stale":
        return cmd_select_stale(argv[2])
    if not BASE or len(argv) < 2:
        print("usage: WL_HS_URL=<url> wl_peer.py login|create|send|wait|enc|joined|raw|redact|decline-old|leave ...")
        return 2
    c, a = argv[1], argv[2:]
    table = {"login": (cmd_login, 2), "create": (cmd_create, 2), "send": (cmd_send, 3),
             "wait": (cmd_wait, 4), "enc": (cmd_enc, 2), "joined": (cmd_joined, 4),
             "raw": (cmd_raw, 3), "redact": (cmd_redact, 3), "decline-old": (cmd_decline_old, 2),
             "ids": (cmd_ids, 3), "newmsg": (cmd_newmsg, 5), "logout": (cmd_logout, 1), "leave": (cmd_leave, 2), "list-stale": (cmd_list_stale, 1),
             "uploadlimit": (cmd_uploadlimit, 1)}
    if c not in table or len(a) < table[c][1]:
        print("bad command")
        return 2
    return table[c][0](*a)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
