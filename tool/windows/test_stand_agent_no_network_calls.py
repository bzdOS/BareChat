# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# purpose: Guest-call budget of the agent_no_network step (each guest call costs ~5 s): the stub
#   stop and restart are one guest script each (the pid poll runs INSIDE the script, never as
#   separate calls), so the step makes exactly MAX_PS guest scripts; a stub that survives the
#   stop fails the step with a clear reason. Falsified with the old per-poll loop (see last test).
import os
import sys

import pytest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import stand_agent  # noqa: E402
from stand_scenario import StepFail  # noqa: E402

MAX_PS = 2          # before: 2 as well for the stop/start; the log reads after it went 3 -> 1 each


class CountSc:
    def __init__(self, listed_after=None, survive=False):
        self.calls = []
        self.survive = survive
        self.said = []
        self.port = 50123
        self.run = "r1"

    def ps(self, script):
        self.calls.append(script)
        if "Invoke-CimMethod" in script:
            return 0, "PORT 50123\n"
        return 0, ("LEFT\n" if self.survive else "STOPPED\n")

    def say(self, t):
        self.said.append(t)


def make_run(sc):
    run = stand_agent.Run.__new__(stand_agent.Run)
    run.sc = sc
    run.port = 50123
    run.up = True
    run.g = {k: "C:\\t\\" + k for k in ("stub", "key", "log", "port", "pid", "deny", "detail")}
    return run


@pytest.fixture
def no_ui(monkeypatch):
    for name in ("send", "expect_error", "wait_reply"):
        monkeypatch.setattr(stand_agent.WindowsDriver, name, lambda *a, **k: None)


def test_step_makes_at_most_max_ps_guest_calls(no_ui):
    sc = CountSc()
    stand_agent.agent_no_network(sc, make_run(sc))
    assert len(sc.calls) <= MAX_PS
    assert len(sc.calls) == 2


def test_surviving_stub_fails_the_step_with_a_reason(no_ui):
    sc = CountSc(survive=True)
    with pytest.raises(StepFail) as e:
        stand_agent.agent_no_network(sc, make_run(sc))
    assert "could not be stopped" in str(e.value) and "LEFT" in str(e.value)
    assert len(sc.calls) == 1          # the step stops there, no restart, no retry


def test_old_per_poll_loop_breaks_the_count(no_ui, monkeypatch):
    """Falsification: halt as a loop of separate guest calls (one per poll) exceeds the budget."""
    def old_halt(self):
        for _ in range(3):
            self.sc.ps("Get-Process")
        rc, out = self.sc.ps(stand_agent.STOP_STUB_PS)
    monkeypatch.setattr(stand_agent.Run, "halt", old_halt)
    sc = CountSc()
    stand_agent.agent_no_network(sc, make_run(sc))
    assert len(sc.calls) > MAX_PS
