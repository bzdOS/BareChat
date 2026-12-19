# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Behaviour tests of unread_restart_core.check_unread_survives_restart: the probe raising the
#   unread count and the restart keeping it passes; a probe that never raises it fails; a restart that
#   loses it fails; a row missing before the probe fails; a row that comes back late passes; the
#   unread field is read strictly; the canonical step is listed in core_steps.json.
import json
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import unread_restart_core as U  # noqa: E402

RID = "!r:localhost"


class Clock:
    def __init__(self):
        self.t = 0.0

    def sleep(self, s):
        self.t += s

    def now(self):
        return self.t


def run(rows_seq, secs=5.0):
    clock = Clock()
    rows = iter(rows_seq)
    last = [[]]
    sent, restarted = [], []

    def read_rows():
        try:
            last[0] = next(rows)
        except StopIteration:
            pass
        return last[0]

    def send_probe():
        sent.append(1)

    def restart():
        restarted.append(1)

    r = U.check_unread_survives_restart(read_rows, send_probe, restart, RID, secs=secs,
                                       sleep=clock.sleep, now=clock.now)
    return r, sent, restarted


def row(**kw):
    return {"room_id": RID, **kw}


def test_probe_raises_unread_and_restart_keeps_it_passes():
    r, sent, restarted = run([[row(unread=0)], [row(unread=1)], [row(unread=1)]], secs=100)
    assert r == {"before": 0, "after_send": 1, "after_restart": 1, "polls": 2}
    assert sent == [1] and restarted == [1]


def test_a_probe_that_never_shows_as_unread_fails():
    with pytest.raises(U.UnreadRestartFail) as e:
        run([[row(unread=1)], [row(unread=1)]], secs=2)
    assert "did not show as unread" in str(e.value)


def test_a_restart_that_loses_the_unread_count_fails():
    with pytest.raises(U.UnreadRestartFail) as e:
        run([[row(unread=0)], [row(unread=2)], [row(unread=0)]], secs=2)
    assert "did not survive the restart" in str(e.value)


def test_a_room_row_missing_before_the_probe_fails_at_once():
    with pytest.raises(U.UnreadRestartFail) as e:
        run([[]], secs=100)
    assert "before the probe" in str(e.value)


def test_a_row_that_comes_back_after_the_restart_passes():
    r, _, _ = run([[row(unread=0)], [row(unread=1)], [], [row(unread=1)]], secs=10)
    assert r["after_restart"] == 1 and r["polls"] == 3


def test_a_growing_count_after_the_restart_is_not_a_loss():
    r, _, _ = run([[row(unread=0)], [row(unread=1)], [row(unread=3)]], secs=10)
    assert r["after_send"] == 1 and r["after_restart"] == 3


def test_unread_of_reads_only_a_real_number():
    assert U.unread_of(row(unread=4)) == 4
    assert U.unread_of(row()) == 0
    assert U.unread_of(row(unread="4")) == 0
    assert U.unread_of(row(unread=True)) == 0
    assert U.unread_of(None) == 0


def test_room_row_matches_the_id_key_the_core_uses():
    assert U.room_row([{"id": RID, "unread": 2}], RID)["unread"] == 2
    assert U.room_row([{"room_id": "!other:x"}], RID) is None


def test_step_is_canonical():
    shared = json.load(open(os.path.join(HERE, "core_steps.json"), encoding="utf-8"))
    assert [s["name"] for s in shared["steps"]].count("unread_before_restart") == 1
