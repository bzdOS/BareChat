#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_UNREAD_RESTART_CORE
# MODULE: unread_restart_core.py
# purpose: The console twin of the GUI unread-before-restart steps (windows unread_before_restart ->
#   restart -> e2ee_preview_after_restart in tool/windows/stand_scenario.py). The peer sends one probe
#   while the account is not reading the room; the account's room row must carry an unread count;
#   after a restart of the core the row must still carry it. Reads the core's own room rows, so a
#   logic defect is caught without a GUI; a rendering-only failure stays in the GUI scenario and is
#   explicitly out of this step's reach.
# API: unread_of(row); room_row(rows, room_id); check_unread_survives_restart(read_rows, send_probe,
#   restart, room_id, secs, interval, sleep, now); class UnreadRestartFail(RuntimeError)
# input: read_rows() -> list of room-row dicts as bc_console `rooms` reports them (each has "room_id"
#   and an "unread" count); send_probe() -> sends the peer's probe into the room; restart() -> restarts
#   the client (for the console: the next bc_console process on the same store).
# usedBy: tool/scenario/test_unread_restart_core.py, tool/scenario/headless_runner.py (ConsoleDriver.do).
# END_UNREAD_RESTART_CORE
import time


class UnreadRestartFail(RuntimeError):
    """The unread count of the room row was never set by the probe, or was lost by the restart."""


def room_row(rows, room_id):
    """The row of `room_id` in the core's room list, or None."""
    for r in rows or []:
        if isinstance(r, dict) and (r.get("room_id") or r.get("id")) == room_id:
            return r
    return None


def unread_of(row):
    """The row's unread count; a row without the field or with a non-number counts 0."""
    v = row.get("unread") if isinstance(row, dict) else None
    return v if isinstance(v, int) and not isinstance(v, bool) else 0


def _wait(read_rows, room_id, pred, secs, interval, sleep, now, what):
    """Poll the room row until pred(unread) holds; fail with `what` and the last count at the deadline."""
    deadline = now() + secs
    polls = 0
    while True:
        polls += 1
        row = room_row(read_rows(), room_id)
        n = unread_of(row)
        if row is not None and pred(n):
            return n, polls
        if now() >= deadline:
            raise UnreadRestartFail("%s: room %s unread=%s after %d poll(s)"
                                    % (what, room_id, n if row is not None else "no row", polls))
        sleep(interval)


def check_unread_survives_restart(read_rows, send_probe, restart, room_id, secs=20.0, interval=1.0,
                                  sleep=time.sleep, now=time.time):
    """The peer's probe must raise the room's unread count and a restart must keep it.

    Read the row (it must be there), send the probe, wait until unread is above the baseline,
    restart, then wait until the row is back with at least the count it had. Return
    {"before", "after_send", "after_restart", "polls"}. A restart that drops the row or lowers
    the count fails: that is the logic the GUI step's badge check stands on."""
    row = room_row(read_rows(), room_id)
    if row is None:
        raise UnreadRestartFail("room %s is not in the core's rows before the probe" % room_id)
    before = unread_of(row)
    send_probe()
    after_send, first = _wait(read_rows, room_id, lambda n: n > before, secs, interval, sleep, now,
                             "the peer's probe did not show as unread (before %d)" % before)
    restart()
    after_restart, second = _wait(read_rows, room_id, lambda n: n >= after_send, secs, interval,
                                 sleep, now, "the unread count did not survive the restart (was %d)"
                                 % after_send)
    return {"before": before, "after_send": after_send, "after_restart": after_restart,
            "polls": first + second}
