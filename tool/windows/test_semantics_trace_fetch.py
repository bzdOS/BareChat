# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_SEMANTICS_TRACE_FETCH_MODULE
# MODULE: test_semantics_trace_fetch.py
# purpose: the semantics trace is switched on in the launch script and fetched
#   into the run directory with a one-line summary in scenario.log.
# input: none (pytest)
# output: pass/fail
# sideEffects: temp files only
# usedBy: [pytest]
# END_TEST_SEMANTICS_TRACE_FETCH_MODULE
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_launch as L  # noqa: E402
import stand_scenario as S  # noqa: E402

TRACE = ("SEMTRACE v1 start pid=42\\n".replace("\\n", "\n")
         + "U 1 5 n=3\nN 1 ch=0 ht=0 fl=0 ac=0 r=0,0,1,1 id=- lb=0 tt=0\n"
         + "U 2 9 n=3\nV 2 parent-before-child node 7 " + "x" * 400 + "\n"
         + "U 3 11 n=4\nV 3 dup-id 9\n")


def test_summary_counts_updates_and_violations():
    line, viols = S.semtrace_summary(TRACE, "semtrace-r_1.txt")
    assert line.startswith(
        "semantics trace: semtrace-r_1.txt updates=3 violations=2 first=V 2 parent")
    assert len(line.split("first=")[1]) == 300
    assert len(viols) == 2
    assert viols[1] == "semantics violation: V 3 dup-id 9"
    assert all(len(v) <= len("semantics violation: ") + 300 for v in viols)


def test_summary_without_violations_and_cap_of_five():
    line, viols = S.semtrace_summary("U 1 1 n=1\n", "f.txt")
    assert line == "semantics trace: f.txt updates=1 violations=0 first=-"
    assert viols == []
    many = "".join(f"V {i} c d\n" for i in range(9))
    line, viols = S.semtrace_summary(many, "f.txt")
    assert "violations=9" in line and len(viols) == 5


def test_launch_script_sets_env_and_path_for_tag():
    lines = L.semantics_trace_lines(True).replace(
        "@LOGTAG@", L.log_tag_part("run7_2"))
    assert "$env:BARECHAT_SEMANTICS_TRACE = $semF" in lines
    assert "barechat-app-run7_2-semtrace.txt" in lines
    assert "Split-Path $out -Parent" in lines
    assert "Rep ('semantics_trace='" in lines
    built = L.LAUNCH.replace("@SEMTRACE@", lines)
    assert built.index("BARECHAT_SEMANTICS_TRACE") < built.index("Start-Process")


def test_disabled_leaves_variable_unset():
    assert L.semantics_trace_lines(False) == ""
    built = L.LAUNCH.replace("@SEMTRACE@", L.semantics_trace_lines(False))
    assert "BARECHAT_SEMANTICS_TRACE" not in built


def _launch_script(monkeypatch, extra):
    written = []

    def guest_ps(script, timeout=1800):
        return 1, "stop"

    monkeypatch.setattr(G, "guest_ps", guest_ps)
    monkeypatch.setattr(G, "guest_write", lambda p, b: written.append(b))
    monkeypatch.setattr(G, "guest_mkdirs", lambda p: None)
    monkeypatch.setattr(G, "guest_tmp", lambda: "E:\\t")
    monkeypatch.setattr(sys, "argv", ["guest_launch.py", "--exe", "E:\\a\\x.exe",
                        "--frame", "/dev/null", "--run-as", "D\\u",
                        "--log-tag", "r_1"] + extra)
    with pytest.raises(SystemExit):
        L.main()
    return b"".join(written).decode("utf-8", "replace")


def test_main_default_on_and_flag_off(monkeypatch):
    on = _launch_script(monkeypatch, [])
    assert "$env:BARECHAT_SEMANTICS_TRACE" in on
    assert "barechat-app-r_1-semtrace.txt" in on
    off = _launch_script(monkeypatch, ["--no-semantics-trace"])
    assert "BARECHAT_SEMANTICS_TRACE" not in off
    assert "@SEMTRACE@" not in on and "@SEMTRACE@" not in off


def test_default_scratch_is_not_c():
    assert not G.DEFAULT_TMP.lower().startswith("c:")
    assert G.DEFAULT_TMP.lower().startswith("e:")


def _sc(tmp_path, monkeypatch):
    sc = S.Scenario.__new__(S.Scenario)
    sc.out = str(tmp_path)
    sc.log = str(tmp_path / "scenario.log")
    sc.run = "r"
    sc.launches = 2
    monkeypatch.setattr(G, "guest_tmp", lambda: "E:\\t")
    return sc


def _log(tmp_path):
    return (tmp_path / "scenario.log").read_text(encoding="utf-8")


def test_fetch_writes_file_and_summary(tmp_path, monkeypatch):
    sc = _sc(tmp_path, monkeypatch)
    sc.read_guest = lambda p: (TRACE if p.endswith("r_1-semtrace.txt")
                               else "U 1 1 n=1\n").encode()
    sc.fetch_semtrace()
    assert (tmp_path / "semtrace-r_1.txt").read_text().startswith("SEMTRACE v1")
    assert (tmp_path / "semtrace-r_2.txt").exists()
    log = _log(tmp_path)
    assert "semantics trace: semtrace-r_1.txt updates=3 violations=2 first=V 2" in log
    assert "semantics trace: semtrace-r_2.txt updates=1 violations=0 first=-" in log
    assert log.count("semantics violation: ") == 2


def test_fetch_failure_says_not_available_and_does_not_raise(tmp_path, monkeypatch):
    sc = _sc(tmp_path, monkeypatch)

    def boom(p):
        raise RuntimeError("no such file")

    sc.read_guest = boom
    sc.read_shared_copy = boom
    sc.fetch_semtrace()
    log = _log(tmp_path)
    assert "semantics trace: semtrace-r_1.txt not available: no such file" in log
    assert "semtrace-r_2.txt not available" in log


def test_fetch_uses_shared_copy_when_file_is_held_open(tmp_path, monkeypatch):
    sc = _sc(tmp_path, monkeypatch)

    def held(p):
        raise OSError("sharing violation")

    sc.read_guest = held
    sc.read_shared_copy = lambda p: b"U 1 1 n=1\nV 1 c d\n"
    sc.fetch_semtrace()
    assert "updates=1 violations=1 first=V 1 c d" in _log(tmp_path)
