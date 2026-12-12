# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_COST_MODULE
# MODULE: test_stand_cost.py
# purpose: Offline tests of the guest-call and pause cost of the Windows scenario's hot paths (the agent steps
#   and the input helpers), on a fake guest: a wait takes ONE evidence frame, not one per poll; an input waits for
#   its focus / value with a read at once and pauses only while the read does not show the state; the app
#   relaunch has no fixed pause after a proven exit; a step's reads of the stub log and of the tree stay at
#   the counts below. Each test also holds the check itself: the miss, the lost focus, the wrong value still fail.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_STAND_COST_MODULE
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stand_agent as A  # noqa: E402
import stand_scenario as S  # noqa: E402
from test_stand_agent import _make, _run_agent_steps  # noqa: E402


class Sleeps:
    def __init__(self, monkeypatch):
        self.log = []
        monkeypatch.setattr(S.time, "sleep", self.log.append)
        monkeypatch.setattr(A.time, "sleep", self.log.append)

    @property
    def total(self):
        return sum(self.log)


# -- a wait: one frame, the same reads --------------------------------------------------------
def _scripted(sc, answers):
    """sc.uia_nodes returns the next answer of the list (the list's last one repeats)."""
    reads, frames = [], []
    sc.uia_nodes = lambda step: reads.append(step) or answers[min(len(reads), len(answers)) - 1]
    sc.frame_a = lambda name: frames.append(name) or name
    return reads, frames


def test_wait_takes_one_frame_however_many_polls(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    reads, frames = _scripted(sc, ["no", "no", "yes"])
    got = A.wait(sc, "w-frame", "s", lambda n: n == "yes", "the thing")
    assert got == "yes"                      # the nodes of the read that held, for the caller
    assert len(reads) == 3 and sl.log == [A.POLL, A.POLL]
    assert frames == ["w-frame"]             # was three: one screenshot of the guest per poll


def test_wait_miss_still_fails_with_the_same_text_and_one_frame(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    reads, frames = _scripted(sc, ["no"])
    with pytest.raises(S.StepFail, match=r"^the thing after 6s$"):
        A.wait(sc, "w-miss", "s", lambda n: n == "yes", "the thing", timeout=6)
    assert len(reads) == 6 // A.POLL + 1     # the polls of the old wait, none dropped
    assert sum(sl.log) == 6                  # the ceiling of the pauses is the old one
    assert frames == ["w-miss"]


def test_wait_that_raises_keeps_its_frame_and_its_failure(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    Sleeps(monkeypatch)
    reads, frames = _scripted(sc, ["no"])

    def ok(n):
        raise S.StepFail("the sign-in form after the relaunch")
    with pytest.raises(S.StepFail, match="sign-in form"):
        A.wait(sc, "w-raise", "s", ok, "x")
    assert frames == ["w-raise"]


def test_wait_failure_is_not_hidden_by_a_frame_that_cannot_be_taken(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    Sleeps(monkeypatch)
    sc.uia_nodes = lambda step: "no"

    def boom(name):
        raise S.StepFail("no frame")
    sc.frame_a = boom
    with pytest.raises(S.StepFail, match=r"^the thing after 0s$"):
        A.wait(sc, "w", "s", lambda n: False, "the thing", timeout=0)


# -- the input helpers: a read at once, a pause only while the state is not there -----------------
def _field(sc, monkeypatch, values):
    """sc.uia_pick returns the next node of `values`; clicks are counted."""
    clicks, reads = [], []
    monkeypatch.setattr(sc, "click_in_window", lambda *a, **k: clicks.append(1) or (1, 1))
    sc.uia_pick = lambda label, locate: reads.append(1) or values[min(len(reads), len(values)) - 1]
    sc.gi = lambda *a, **k: "OK"
    return clicks, reads


def test_focus_taken_at_once_has_no_pause(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    clicks, reads = _field(sc, monkeypatch, [{"focus": True, "value": ""}])
    sc.verify_focus("f", None)
    assert (len(clicks), len(reads), sl.log) == (1, 1, [])      # was one pause of FIELD_FOCUS_SETTLE per click


def test_focus_that_lags_is_read_again_after_one_pause(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    clicks, reads = _field(sc, monkeypatch, [{"focus": False, "value": ""}, {"focus": True, "value": ""}])
    sc.verify_focus("f", None)
    assert (len(clicks), len(reads), sl.log) == (1, 2, [S.FIELD_FOCUS_SETTLE])


def test_focus_never_taken_still_fails_after_the_same_clicks(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    clicks, reads = _field(sc, monkeypatch, [{"focus": False, "value": ""}])
    with pytest.raises(S.StepFail, match="did not take focus after 3 clicks"):
        sc.verify_focus("f", None)
    assert len(clicks) == S.FOCUS_TRIES
    assert sl.total <= S.FIELD_FOCUS_SETTLE * S.FOCUS_TRIES     # never more pause than the old code made


def test_typed_text_read_at_once_has_no_pause(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    clicks, reads = _field(sc, monkeypatch, [{"focus": True, "value": "hello"}])
    sc.type_and_verify("f", None, "hello", "mismatch")
    assert sl.log == []                                         # was FIELD_FOCUS_SETTLE twice (focus, typing)


def test_wrong_text_still_fails_and_is_retyped(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    typed = []
    clicks, reads = _field(sc, monkeypatch, [{"focus": True, "value": "wrong"}])
    sc.type_a = typed.append
    sc.clear_field = lambda *a, **k: None
    with pytest.raises(S.StepFail, match="mismatch"):
        sc.type_and_verify("f", None, "hello", "mismatch")
    assert typed == ["hello", "hello"]                          # TYPE_TRIES rounds as before
    assert sl.total <= S.FIELD_FOCUS_SETTLE * (S.TYPE_TRIES * 2 + 1)


def test_clear_field_that_leaves_text_still_fails(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    Sleeps(monkeypatch)
    clicks, reads = _field(sc, monkeypatch, [{"focus": True, "value": "left over"}])
    sc.foreground_layout = lambda: "0409 (en-US)"
    with pytest.raises(S.StepFail, match="select-all had no effect: field holds 'left over'"):
        sc.clear_field("f", None)


def test_replace_field_text_read_at_once_has_no_pause(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    # focus read, cleared read, typed read
    clicks, reads = _field(sc, monkeypatch, [{"focus": True, "value": ""}, {"focus": True, "value": ""},
                                             {"focus": True, "value": "abc"}])
    sc.type_a = lambda t: None
    sc.replace_field_text("f", None, "abc")
    assert sl.log == []


# -- relaunch: no fixed pause after a proven exit ----------------------------------------------------
def test_start_app_has_no_pause_after_the_close(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    calls = []
    sc.gi = lambda *a, **k: calls.append(a) or "OK"
    sc.tool = lambda *a, **k: calls.append(a) or "OK"
    S.Scenario.start_app(sc)
    assert calls[0] == ("close", "barechat") and calls[1][0] == "guest_launch.py"
    assert sl.log == []                                          # was 3 s


def test_start_app_after_nothing_running_still_launches(tmp_path, monkeypatch):
    sc, app, guest = _make(tmp_path, monkeypatch)
    Sleeps(monkeypatch)
    launched = []

    def gi(*a, **k):
        raise S.StepFail("no running process with that name")
    sc.gi = gi
    sc.tool = lambda *a, **k: launched.append(a) or "OK"
    S.Scenario.start_app(sc)
    assert launched and launched[0][0] == "guest_launch.py"


# -- the steps: guest calls on a fake guest -----------------------------------------------------------
def _counts(tmp_path, monkeypatch, name):
    sc, app, guest = _make(tmp_path, monkeypatch)
    sl = Sleeps(monkeypatch)
    n = {"uia": 0, "ps": 0}
    ps1, ps = sc.ps1, sc.ps
    sc.ps1 = lambda s: n.__setitem__("uia", n["uia"] + 1) or ps1(s)
    sc.ps = lambda s: n.__setitem__("ps", n["ps"] + 1) or ps(s)
    res = _run_agent_steps(sc, A.STEP_NAMES[:A.STEP_NAMES.index(name)])   # the steps before: the state it needs
    assert res[0], res
    n["uia"] = n["ps"] = 0
    del sl.log[:]
    res = _run_agent_steps(sc, (name,))
    assert res[0], res
    return n, sl.total


# measured on the fake guest, old -> new: agent_restart reads 22 -> 21, agent_pick_model 8 -> 7,
# agent_search 15 -> 13, agent_two_chats stub-log reads 4 -> 2, pauses of the input helpers 85 s -> 57 s in all
@pytest.mark.parametrize("name,reads,ps_calls", [
    ("agent_restart", 21, 0), ("agent_pick_model", 7, 1), ("agent_search", 13, 3), ("agent_two_chats", 16, 2)])
def test_step_guest_calls_do_not_exceed(tmp_path, monkeypatch, name, reads, ps_calls):
    n, _ = _counts(tmp_path, monkeypatch, name)
    assert n["uia"] <= reads and n["ps"] <= ps_calls, n


def test_agent_steps_pause_only_in_the_tree_read_retries(tmp_path, monkeypatch):
    """No step of the agent run pauses for a focus or a typed value any more: what is left is the empty-read retries
    of uia_reader.read_tree after a launch (1, 2, 2, 4 s) and the one pause after the base URL's Enter."""
    n, total = _counts(tmp_path, monkeypatch, "agent_reply")
    assert total == 0
