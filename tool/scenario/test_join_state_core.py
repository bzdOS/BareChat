# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Behaviour tests of join_state_core.check_join_encryption: a row with is_encrypted false for a room
#   the server holds encrypted fails (also when it comes after absent rows), absent or true rows pass, a room
#   the server does not hold encrypted is not checked, and the step is listed in core_steps.json.
import json
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import join_state_core as J  # noqa: E402

RID = "!r:localhost"
ENC = [{"type": "m.room.create"}, {"type": "m.room.encryption", "content": {"algorithm": "m.megolm.v1.aes-sha2"}}]
PLAIN = [{"type": "m.room.create"}]


class Clock:
    def __init__(self):
        self.t = 0.0

    def now(self):
        return self.t

    def sleep(self, s):
        self.t += s


def run(rows_seq, state, secs=5.0):
    c = Clock()
    it = iter(rows_seq)
    last = [[]]

    def read_rows():
        try:
            last[0] = next(it)
        except StopIteration:
            pass
        return last[0]
    return J.check_join_encryption(read_rows, lambda: state, RID, secs=secs, sleep=c.sleep, now=c.now)


def row(**kw):
    return {"id": RID, **kw}


def test_false_row_for_a_server_encrypted_room_fails():
    with pytest.raises(J.JoinStateFail) as e:
        run([[row(is_encrypted=False)]], ENC)
    assert RID in str(e.value)


def test_false_after_absent_rows_fails():
    with pytest.raises(J.JoinStateFail):
        run([[row()], [row()], [row(is_encrypted=False)]], ENC)


def test_false_in_another_room_is_ignored():
    r = run([[{"id": "!other:localhost", "is_encrypted": False}, row(is_encrypted=True)]], ENC)
    assert r["final"] is True


def test_absent_then_true_passes_and_stops_early():
    r = run([[row()], [row()], [row(is_encrypted=True)]], ENC, secs=100)
    assert r["final"] is True and r["polls"] == 3 and r["rows_seen"] == 3


def test_only_absent_rows_pass_until_the_deadline():
    r = run([[row()]], ENC, secs=3)
    assert r["final"] is None and r["polls"] >= 2


def test_no_row_at_all_passes_but_reports_zero_rows():
    r = run([[]], ENC, secs=2)
    assert r["rows_seen"] == 0


def test_a_room_the_server_holds_plain_is_not_checked():
    r = run([[row(is_encrypted=False)]], PLAIN)
    assert r["server_encrypted"] is False and r["polls"] == 0


def test_server_says_encrypted_reads_the_event_type_only():
    assert J.server_says_encrypted(ENC)
    assert not J.server_says_encrypted(PLAIN)
    assert not J.server_says_encrypted(None)
    assert not J.server_says_encrypted([{"type": "m.room.name", "content": {"name": "m.room.encryption"}}])


def test_step_is_listed_once_in_the_shared_step_list():
    shared = json.load(open(os.path.join(HERE, "core_steps.json"), encoding="utf-8"))
    assert [s["name"] for s in shared["steps"]].count("join_encryption_state") == 1
