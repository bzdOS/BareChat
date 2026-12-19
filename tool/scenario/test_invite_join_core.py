# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Behaviour tests of invite_join_core.check_join_membership: a joined user with a core row passes;
#   a user the server never joins fails; a joined user with no core row fails; a core row that still says
#   invite/pending while the server says joined fails; the canonical step is listed in core_steps.json.
import json
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import invite_join_core as IJ  # noqa: E402

RID = "!r:localhost"
UID = "@alice:localhost"


class Clock:
    def __init__(self):
        self.t = 0.0

    def sleep(self, s):
        self.t += s

    def now(self):
        return self.t


def run(joined_seq, rows_seq, secs=5.0):
    clock = Clock()
    joined = iter(joined_seq)
    rows = iter(rows_seq)
    last_j = [[]]
    last_r = [[]]

    def read_joined(rid):
        assert rid == RID
        try:
            last_j[0] = next(joined)
        except StopIteration:
            pass
        return last_j[0]

    def read_rows():
        try:
            last_r[0] = next(rows)
        except StopIteration:
            pass
        return last_r[0]

    return IJ.check_join_membership(read_joined, read_rows, UID, RID, secs=secs,
                                    sleep=clock.sleep, now=clock.now)


def row(**kw):
    return {"room_id": RID, **kw}


def test_joined_user_with_core_row_passes_and_stops_early():
    r = run([[UID]], [[row()]], secs=100)
    assert r["final"] is True and r["core_row"] is True and r["polls"] == 1


def test_localpart_match_of_full_matrix_id():
    assert IJ.joined_has([UID], "alice")
    assert not IJ.joined_has(["@bob:localhost"], UID)


def test_server_never_joins_fails():
    with pytest.raises(IJ.InviteJoinFail) as e:
        run([[], []], [[row()]], secs=2)
    assert UID in str(e.value)


def test_joined_but_no_core_row_fails():
    with pytest.raises(IJ.InviteJoinFail) as e:
        run([[UID]], [[]], secs=2)
    assert RID in str(e.value)


def test_core_still_says_invite_fails_at_once():
    with pytest.raises(IJ.InviteJoinFail) as e:
        run([[UID]], [[row(membership="invite")]], secs=100)
    assert "invite" in str(e.value)


def test_core_row_arrives_late_passes():
    r = run([[UID], [UID]], [[], [row()]], secs=10)
    assert r["final"] is True and r["polls"] == 2


def test_step_is_canonical():
    shared = json.load(open(os.path.join(HERE, "core_steps.json"), encoding="utf-8"))
    assert [s["name"] for s in shared["steps"]].count("invite_join_membership") == 1
