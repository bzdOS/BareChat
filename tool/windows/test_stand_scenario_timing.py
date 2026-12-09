#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The Windows scenario log splits a run's time: each step's line carries its wall time and
each guest tool call its round trip, while the stdout step line stays bare."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402

ENV = {**{k: "x" for k in S.REQUIRED_ENV}, "STAND_PAIR_SUFFIX": "p1"}


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


def _sc(tmp_path, monkeypatch):
    clock = Clock()
    monkeypatch.setattr(S.time, "monotonic", clock)
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    return sc, clock


def _log(sc):
    with open(sc.log, encoding="utf-8") as fh:
        return fh.read().splitlines()


def test_step_line_in_the_log_carries_its_wall_time(tmp_path, monkeypatch, capsys):
    sc, clock = _sc(tmp_path, monkeypatch)

    def step():
        clock.t += 2.5
        sc.last_frame = "f.png"
    sc.wrapped(1, "chat_open", step)()
    assert "OK chat_open wall_ms=2500" in _log(sc)
    assert capsys.readouterr().out.splitlines()[-1] == "OK chat_open"


def test_failed_step_line_carries_its_wall_time(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)
    sc.frame_a = lambda name: "fail.png"

    def step():
        clock.t += 4.0
        raise S.StepFail("no row")
    try:
        sc.wrapped(2, "chat_list", step)()
    except S.StepFail:
        pass
    assert "FAIL chat_list no row wall_ms=4000" in _log(sc)


def test_tool_call_logs_its_round_trip(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)

    def run(cmd, **kw):
        clock.t += 1.2
        return type("R", (), {"returncode": 0, "stdout": "OK clicked\n", "stderr": ""})()
    monkeypatch.setattr(S.subprocess, "run", run)
    assert sc.tool("guest_input.py", "click", 5, 6) == "OK clicked"
    assert "guest_input.py click -> OK clicked ms=1200" in _log(sc)


def _run_with_stderr(monkeypatch, stderr):
    def run(cmd, **kw):
        return type("R", (), {"returncode": 0, "stdout": "OK clicked\n", "stderr": stderr})()
    monkeypatch.setattr(S.subprocess, "run", run)


def test_tool_call_logs_the_guest_phases_line(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)
    _run_with_stderr(monkeypatch, "noise\nphases: write=0 start=0 wait=0 polls=0 scrub=0\n"
                     "phases: write=1 start=2 wait=3 polls=1 scrub=4\n")
    assert sc.tool("guest_input.py", "click", 5, 6) == "OK clicked"
    assert "  guest_input.py: phases: write=1 start=2 wait=3 polls=1 scrub=4" in _log(sc)


def test_tool_call_without_phases_logs_no_extra_line(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)
    _run_with_stderr(monkeypatch, "just noise\n")
    sc.tool("guest_input.py", "click", 5, 6)
    assert not any("phases:" in ln for ln in _log(sc))


# -- the ms column of steps.tsv and the guest-call counts of a step ---------------------------------
def _rows(sc):
    import run_core
    with open(sc.write_table(), encoding="utf-8") as fh:
        return run_core.parse_table("windows", fh.read())


def test_ms_column_is_filled_with_the_step_wall_time(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)

    def step():
        clock.t += 2.5
        sc.last_frame = "f.png"
    sc.wrapped(1, "chat_open", step)()
    assert _rows(sc)[0]["ms"] == "2500"


def test_a_step_that_measured_its_own_ms_keeps_it(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)

    def step():
        clock.t += 9
        sc.ms["restart"] = 777
        sc.last_frame = "f.png"
    sc.wrapped(1, "restart", step)()
    assert _rows(sc)[0]["ms"] == "777"


def test_skipped_step_has_ms_zero_not_the_previous_steps_time(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)

    def step():
        clock.t += 3
        sc.last_frame = "f.png"
    sc.wrapped(1, "a", step)()
    clock.t += 50
    sc.skip_row("b", "needs a")
    assert [r["ms"] for r in _rows(sc)] == ["3000", "0"]


def test_tool_call_counts_input_execs_into_the_step(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)
    _run_with_stderr(monkeypatch, "execs: input=6 other=1 calls=50\n")

    def step():
        sc.tool("guest_input.py", "click", 5, 6)
        sc.tool("guest_input.py", "click", 7, 8)
        sc.last_frame = "f.png"
    sc.wrapped(1, "chat_open", step)()
    assert any(ln.endswith("OK chat_open wall_ms=0 execs input=12 other=2 calls=100") for ln in _log(sc))


def test_in_process_uia_reads_count_as_uia(tmp_path, monkeypatch):
    sc, clock = _sc(tmp_path, monkeypatch)
    G = S._guest_agent
    monkeypatch.setattr(G, "EXEC_COUNTS", {})
    monkeypatch.setattr(G, "AGENT_CALLS", [0])

    def step():
        with G.exec_kind("uia"):
            G.EXEC_COUNTS["uia"] = G.EXEC_COUNTS.get("uia", 0) + 3
            G.AGENT_CALLS[0] += 30
        sc.last_frame = "f.png"
    sc.wrapped(1, "chat_list", step)()
    assert any("execs uia=3 calls=30" in ln for ln in _log(sc))
