# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_DESKTOP_EXIT_GUARD_MODULE
# MODULE: test_desktop_exit_guard.py
# purpose: Behaviour of tool/scenario/desktop_exit_guard.py with fake guest seams: a relaunch that exits
#   in time is green and its slowest round is reported, a relaunch whose process survives its window is red
#   with the round number, and a failed launch is red.
# input: none. output: pass/fail. sideEffects: temp files only.
# usedBy: [pytest]
# END_TEST_DESKTOP_EXIT_GUARD_MODULE
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(HERE, "..", "windows"))
import desktop_exit_guard as guard  # noqa: E402
import guest_agent as G  # noqa: E402


class seams:
    """Replace the guest seams for the duration of a test, restore them after."""

    def __init__(self, launch, gone, ticks):
        self.launch, self.gone, self.ticks = launch, gone, list(ticks)

    def __enter__(self):
        guard.launch, guard.gone = self.launch, self.gone
        guard.clock = lambda: self.ticks.pop(0)
        return self

    def __exit__(self, *exc):
        guard.launch = guard.gone = None
        guard.clock = time.monotonic


def test_relaunch_that_exits_is_green_and_reports_the_slowest_round():
    launched = []

    def launch(argv):
        launched.append(argv)
        return 0, "LAUNCH OK"

    # two clock reads per round: prime 0.0->1.5, round 1 2.0->4.0, round 2 5.0->8.0
    with seams(launch, lambda stem, timeout: None, [0.0, 1.5, 2.0, 4.0, 5.0, 8.0]):
        ok, lines, max_s = guard.run(r"C:\x\barechat.exe", rounds=2)

    assert ok, lines
    assert len(launched) == 3  # priming launch + two guarded relaunches
    assert launched[1] == launched[2]  # the guarded rounds are relaunches of the same setup
    assert max_s == 3.0
    assert lines[-1] == "EXIT-GUARD round=2 exit_s=3.0"


def test_relaunch_whose_process_survives_is_red_with_its_round():
    calls = {"n": 0}

    def gone(stem, timeout):
        calls["n"] += 1
        if calls["n"] > 3:  # pre-check, prime and round 1 pass; round 2 hangs
            raise G.GuestError("process still running 30s after WM_CLOSE (RUNNING pid=7)")

    with seams(lambda argv: (0, "LAUNCH OK"), gone, [float(i) for i in range(20)]):
        ok, lines, _ = guard.run("barechat.exe", rounds=2)

    assert not ok
    assert lines == ["EXIT-GUARD FAIL round=2: process still running 30s "
                     "after WM_CLOSE (RUNNING pid=7)"]


def test_a_failed_launch_is_red():
    with seams(lambda argv: (1, "boom\nFAIL guest_launch: no such exe"),
               lambda stem, timeout: None, [float(i) for i in range(20)]):
        ok, lines, _ = guard.run("barechat.exe", rounds=1)

    assert not ok
    assert lines[-1] == "EXIT-GUARD FAIL round=0: launch FAIL guest_launch: no such exe"
