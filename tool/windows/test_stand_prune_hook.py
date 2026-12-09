# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: Scenario.execute prunes stale devices (shared stand_prep, stubbed) before run_steps, and a prune
#   that fails or raises changes no verdict.
import os
import sys
import types

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402


class Fake:
    prune_devices = S.Scenario.prune_devices
    env = {"STAND_ACCOUNTS_FILE": "x"}
    cfg = {"STAND_HOMESERVER": "http://hs.invalid"}
    ua, ub = "wa1", "wb1"

    def __init__(self):
        self.said = []

    def user(self, s):
        return "bc_win_" + s

    def say(self, t):
        self.said.append(t)


def stub_prep(monkeypatch, fn):
    mod = types.ModuleType("stand_prep")
    mod.prune_accounts = fn
    monkeypatch.setitem(sys.modules, "stand_prep", mod)


def test_notes_go_to_the_log_for_both_accounts(monkeypatch):
    got = []
    stub_prep(monkeypatch, lambda users, labels, environ: got.append((users, labels, environ["STAND_HOMESERVER"])) or ["n1", "n2"])
    f = Fake()
    f.prune_devices()
    assert got == [(["bc_win_wa1", "bc_win_wb1"], ["a", "b"], "http://hs.invalid")]
    assert f.said == ["n1", "n2"]


def test_raise_is_a_note_not_an_exception(monkeypatch):
    def boom(*a, **k):
        raise RuntimeError("x")
    stub_prep(monkeypatch, boom)
    f = Fake()
    f.prune_devices()
    assert f.said == ["peer prune: helper failed: RuntimeError"]


def make_run(order, prune):
    sc = S.Scenario.__new__(S.Scenario)
    sc.prune_devices = prune
    sc.guest_now = lambda: 0
    sc.leftover = lambda *a: (0, "ok")
    sc.steps = lambda: order.append("steps") or []
    sc.skip_row = lambda *a: None
    sc.reset_to_known = lambda *a: None
    for n in ("cleanup", "end_check", "room_cleanup", "b_api_logout", "fetch_app_log"):
        setattr(sc, n, lambda *a: None)
    sc.check_password_absent = lambda: ("", "")
    sc.write_table = lambda: "t"
    sc.say = lambda t: None
    sc.rows, sc.skipped, sc.cleanup_left, sc.snap = [], [], "", "snap"
    return sc


def test_execute_prunes_before_the_steps(monkeypatch):
    order = []
    monkeypatch.setattr(S, "run_steps", lambda *a, **k: order.append("run") or S.RunResult((True, 3, "", "")))
    line, rc = make_run(order, lambda: order.append("prune")).execute()
    assert order == ["prune", "steps", "run"]
    assert rc == 0 and line.startswith("SCENARIO: OK")


def test_failing_prune_keeps_the_verdict(monkeypatch):
    stub_prep(monkeypatch, lambda *a, **k: (_ for _ in ()).throw(RuntimeError("x")))
    order = []
    monkeypatch.setattr(S, "run_steps", lambda *a, **k: order.append("run") or S.RunResult((True, 3, "", "")))
    sc = make_run(order, None)
    sc.prune_devices = S.Scenario.prune_devices.__get__(sc)
    sc.env, sc.cfg, sc.ua, sc.ub = {}, {}, "a", "b"
    sc.user = lambda s: s
    line, rc = sc.execute()
    assert order == ["steps", "run"]
    assert rc == 0 and line.startswith("SCENARIO: OK")
