# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_STEP_METER_ANDROID
# purpose: the Android harness meters each step through run_core.StepMeter: every host adb call is counted
#   by kind (input / uia / other) in adb_run, the step's wall ms and counts land in the last columns of
#   steps.tsv (ms, execs), the total line sums them, and a reader of the old 5/6-column table still parses.
# input: none. output: pytest result. sideEffects: none (fake subprocess.run, fake clock, no adb).
# END_TEST_STEP_METER_ANDROID

import os
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scenario"))
import run_core  # noqa: E402
import scenario as scn  # noqa: E402
import scenario_lib as lib  # noqa: E402


class Clock:
    def __init__(self):
        self.t = 100.0

    def now(self):
        return self.t

    def sleep(self, s):
        self.t += s


def fake_adb(monkeypatch, clock, seen):
    def run(argv, capture_output=True, timeout=None, input=None):
        seen.append(list(argv))
        clock.t += 0.5   # every device call costs 500 ms of fake time
        return subprocess.CompletedProcess(argv, 0, b"", b"")
    monkeypatch.setattr(scn.subprocess, "run", run)


class Dev:
    serial = "S"

    def __init__(self):
        self.made, self.flat, self.dump_failures = [], [], []
        self.seq = 0
        self.outdir = "/nonexistent"

    def adb(self, *a):
        scn.adb_run(["adb", "-s", self.serial] + list(a), 5)
        return ""

    def adb_full(self, *a):
        return 0, "", ""

    def evidence(self, label):
        self.made.append("00-" + label)
        return label, []

    def save_accept_logcat(self, *a, **k):
        pass


def make_runner(monkeypatch, clock):
    r = scn.Runner(Dev(), {})
    r.clock = clock.now
    return r


def test_two_steps_count_adb_calls_by_kind_and_ms(monkeypatch):
    clock, seen = Clock(), []
    fake_adb(monkeypatch, clock, seen)
    r = make_runner(monkeypatch, clock)
    d = r.dev

    def step_a():   # 2 input, 1 uia dump + its cat, 1 other
        for a in (("shell", "input", "tap", "1", "2"), ("shell", "input", "text", "x"),
                  ("shell", "uiautomator", "dump", "/sdcard/scn.xml"), ("exec-out", "cat", "/sdcard/scn.xml"),
                  ("shell", "dumpsys", "package", "x")):
            d.adb(*a)
        return True, "", ""

    def step_b():   # 1 input only
        d.adb("shell", "input", "keyevent", "4")
        return False, "", "boom"

    # step() itself issues one `shell date` (other) before running the step
    assert r.step("a", step_a) is True
    assert r.step("b", step_b) is False
    r.skip("c", "why")
    assert r.row_execs == ["execs input=2 other=2 uia=2 calls=6", "execs input=1 other=1 calls=2", "-"]
    assert all(isinstance(m, int) and m >= 0 for m in r.row_ms) and r.row_ms[2] == 0
    # fake clock: 6 calls * 500 ms in a, 2 calls * 500 ms in b
    assert r.row_ms[:2] == [3000, 1000]
    text = lib.steps_table(r.rows, "release", "sha", r.row_ms, r.row_execs)
    rows = [l.split("\t") for l in text.splitlines()[2:]]
    assert text.splitlines()[1] == "step\tresult\tmethod\tevidence\treason\tms\texecs"
    assert [(c[0], c[-2], c[-1]) for c in rows] == [
        ("a", "3000", "execs input=2 other=2 uia=2 calls=6"),
        ("b", "1000", "execs input=1 other=1 calls=2"), ("c", "0", "-")]
    assert r.meter.total_line() == "total wall_ms=4000 execs input=3 other=3 uia=2 calls=8"
    assert seen[0][3:5] == ["shell", "date"]   # the one `shell date` before step a


def test_old_format_reader_still_parses_rows():
    rows = [("a", True, ["1.png"], ""), ("b", False, [], "boom")]
    for text, width in ((lib.steps_table(rows, "release", "x"), 5),
                        (lib.steps_table(rows, "release", "x", [5, 7]), 6),
                        (lib.steps_table(rows, "release", "x", [5, 7], ["execs uia=1 calls=1", "-"]), 7)):
        got = run_core.parse_table("android", text)
        assert [g["step"] for g in got] == ["a", "b"] and got[1]["reason"] == "boom"
        assert all(len(l.split("\t")) == width for l in text.splitlines()[1:])
        # the positional old reader: first five columns are unchanged
        assert text.splitlines()[2].split("\t")[:5] == ["a", "OK", lib.evidence_method("release"), "1.png", ""]
