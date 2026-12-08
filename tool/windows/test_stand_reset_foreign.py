# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_STAND_RESET_FOREIGN_MODULE
# MODULE: test_stand_reset_foreign.py
# purpose: Test Scenario.reset_app's foreign-window sweep with a fake guest:
#   order of the calls, the env line in the log and the REACH file, and the
#   env: failure when a foreign window cannot be closed.
# input: none (pytest)
# output: pass/fail
# sideEffects: writes only under pytest's tmp_path
# usedBy: [pytest]
# END_TEST_STAND_RESET_FOREIGN_MODULE
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import pytest  # noqa: E402

import stand_scenario as S  # noqa: E402
from test_stand_scenario import ENV  # noqa: E402


def _sc(tmp_path, gi_close_foreign):
    sc = S.Scenario({**ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    calls, said = [], []
    sc.ps = lambda script: (0, "rules=0\n")
    sc.say = said.append
    sc.tool = lambda script, *a, **k: calls.append(("tool", script)) or "OK"

    def gi(*args, **k):
        calls.append(("gi",) + args)
        if args == ("close-foreign",):
            return gi_close_foreign()
        return "OK"
    sc.gi = gi
    return sc, calls, said


@pytest.fixture(autouse=True)
def _no_sleep(monkeypatch):
    monkeypatch.setattr(S.time, "sleep", lambda s: None)


def test_close_foreign_runs_after_reset_and_before_any_launch(tmp_path):
    sc, calls, said = _sc(tmp_path, lambda: "OK guest_input: no foreign windows")
    sc.reset_app()
    assert calls == [("gi", "close", "barechat"),
                     ("tool", "guest_reset_app.py"), ("gi", "close-foreign")]
    assert ("tool", "guest_launch.py") not in calls


def test_verdict_lands_in_log_and_reach_file(tmp_path):
    sc, calls, said = _sc(tmp_path, lambda: (
        "OK guest_input: closed foreign windows: notepad:4884:killed"))
    sc.reset_app()
    line = "env: closed foreign windows: notepad:4884:killed"
    assert line in said
    with open(os.path.join(sc.out, S.REACH_FILE), encoding="utf-8") as fh:
        text = fh.read()
    assert text.rstrip().endswith(line)
    assert text[:4].isdigit() and "T" in text[:20] and "Z " in text[:22]


def test_stepfail_from_close_foreign_is_an_env_failure(tmp_path):
    def boom():
        raise S.StepFail("guest_input.py: FAIL guest_input: foreign "
                         "window(s) still open: notepad:4884:left")
    sc, calls, said = _sc(tmp_path, boom)
    with pytest.raises(S.StepFail) as ei:
        sc.reset_app()
    assert str(ei.value).startswith("env: foreign window still open")
    assert "notepad:4884:left" in str(ei.value)
    assert ("tool", "guest_reset_app.py") in calls   # ran before the sweep
    assert not any(c[0] == "tool" and c[1] == "guest_launch.py"
                   for c in calls)
