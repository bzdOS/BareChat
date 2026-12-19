#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_INVITE_JOIN_CORE
# MODULE: invite_join_core.py
# purpose: The console twin of the GUI invite/accept/join steps (linux join_a, android accept_invite,
#   windows b_join). After an invite to a room is accepted and the joining client joins, the server's
#   joined-member list must contain that user AND the core's own room rows must list the room. The check
#   reads core and server data, so a logic defect is caught without a GUI; a rendering-only failure stays
#   in the GUI scenario and is explicitly out of this step's reach.
# API: joined_has(joined, user_id); check_join_membership(read_joined, read_rows, user_id, room_id, secs,
#   interval, sleep, now); class InviteJoinFail(RuntimeError)
# input: read_joined(room_id) -> list of full user ids in the room's joined_members map (peer_core HTTP);
#   read_rows() -> list of room-row dicts as bc_console `rooms` reports them (each has "room_id").
# usedBy: tool/scenario/test_invite_join_core.py, tool/scenario/headless_runner.py (ConsoleDriver.do).
# END_INVITE_JOIN_CORE
import time


class InviteJoinFail(RuntimeError):
    """The core and the server disagree about a membership after an invite was accepted."""


def _localpart(user_id):
    """'@alice:example.org' and 'alice' are the same account for this check."""
    return (user_id or "").lstrip("@").split(":", 1)[0]


def joined_has(joined, user_id):
    """True when the server's joined-member list holds this user."""
    want = _localpart(user_id)
    return bool(want) and any(_localpart(u) == want for u in (joined or []))


def _row_of(rows, room_id):
    for r in rows or []:
        if isinstance(r, dict) and (r.get("room_id") or r.get("id")) == room_id:
            return r
    return None


def check_join_membership(read_joined, read_rows, user_id, room_id, secs=20.0, interval=1.0,
                          sleep=time.sleep, now=time.time):
    """Poll server and core for `room_id` for `secs` seconds (at least once). Fail when the server
    never shows `user_id` as joined, or when the server shows it joined but the core's room list
    never lists the room (a core-side defect). Return {"polls", "joined", "core_row", "final"}.
    A room/core row that still labels membership "invite"/"pending" while the server says joined
    is a state disagreement and fails at once."""
    deadline = now() + secs
    polls = 0
    while True:
        polls += 1
        joined = read_joined(room_id) or []
        joined_ok = joined_has(joined, user_id)
        row = _row_of(read_rows(), room_id)
        membership = (row.get("membership") or row.get("state")) if isinstance(row, dict) else None
        if joined_ok and membership in ("invite", "pending"):
            raise InviteJoinFail("server has %s joined in %s but the core still labels it %r "
                                 "(poll %d)" % (user_id, room_id, membership, polls))
        if joined_ok and row is not None:
            return {"polls": polls, "joined": True, "core_row": True,
                    "membership": membership, "final": True}
        if now() >= deadline:
            if not joined_ok:
                raise InviteJoinFail("%s is not among the joined members of %s after %d poll(s)"
                                     % (user_id, room_id, polls))
            raise InviteJoinFail("server has %s joined in %s but the core's room list has no row "
                                 "for it after %d poll(s)" % (user_id, room_id, polls))
        sleep(interval)
