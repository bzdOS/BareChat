#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_JOIN_STATE_CORE
# MODULE: join_state_core.py
# purpose: The step "join_encryption_state" for every stand harness: after an invite to an ENCRYPTED room is
#   accepted, the core's room-list rows for that room must never say is_encrypted:false while the server
#   (the m.room.encryption state event, read over HTTP) holds the room encrypted. A row without the field or
#   with true is fine; false is a plain-room claim and the server did not make it. The check is on the core's
#   data, so a defect there is caught without a GUI.
# API: server_says_encrypted(state); check_join_encryption(read_rows, read_server_state, room_id, secs, ...);
#   class JoinStateFail(RuntimeError)
# input: read_rows() -> list of room-row dicts as the core reports them (each has "id" and maybe "is_encrypted");
#   read_server_state() -> the room's full state event list (peer_core.mx_room_state).
# usedBy: tool/scenario/test_join_state_core.py (the console driver call is to be added)
# END_JOIN_STATE_CORE
import time


class JoinStateFail(RuntimeError):
    """A row of the core claimed the room is not encrypted while the server holds it encrypted."""


def server_says_encrypted(state):
    """True when the state event list holds an m.room.encryption event."""
    return any(isinstance(e, dict) and e.get("type") == "m.room.encryption" for e in (state or []))


def _row_of(rows, room_id):
    for r in rows or []:
        if isinstance(r, dict) and r.get("id") == room_id:
            return r
    return None


def check_join_encryption(read_rows, read_server_state, room_id, secs=20.0, interval=1.0,
                          sleep=time.sleep, now=time.time):
    """Poll the core's rows for `room_id` for `secs` seconds (at least once). Fail on the first row with
    is_encrypted false while the server says encrypted. Stop early once a row says true.
    Returns {"polls": n, "rows_seen": n, "final": True|None}. A room the server does not hold encrypted
    is not this step's business and passes."""
    state = read_server_state()
    if not server_says_encrypted(state):
        return {"polls": 0, "rows_seen": 0, "final": None, "server_encrypted": False}
    deadline = now() + secs
    polls = seen = 0
    while True:
        polls += 1
        row = _row_of(read_rows(), room_id)
        if row is not None:
            seen += 1
            flag = row.get("is_encrypted")
            if flag is False:
                raise JoinStateFail("the core's row of %s says is_encrypted:false while the server's "
                                    "m.room.encryption event is there (poll %d)" % (room_id, polls))
            if flag is True:
                return {"polls": polls, "rows_seen": seen, "final": True, "server_encrypted": True}
        if now() >= deadline:
            return {"polls": polls, "rows_seen": seen, "final": None, "server_encrypted": True}
        sleep(interval)
