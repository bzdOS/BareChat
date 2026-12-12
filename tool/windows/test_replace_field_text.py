#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# Scenario.replace_field_text / clear_field: the one place the Windows harness sends Ctrl+A. The 09.12 agent_search
# red (Ctrl+A selected nothing under the RU layout) must stay red with the field text and the layout as evidence.
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402
import test_stand_agent as TA  # noqa: E402
import test_stand_scenario as TS  # noqa: E402
from uia_fake import FakeUia  # noqa: E402


def _field(tmp_path, monkeypatch, value="agent-two-152047"):
    sc = S.Scenario({**TS.ENV, "STAND_OUT": str(tmp_path / "o"), "sync_wait": 1})
    sc.notes = []
    sc.say = sc.notes.append
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    fu = FakeUia()
    fu.edit("f", "Search", (0, 0, 100, 40), value=value)
    fu.attach(sc)
    pick = lambda nodes: ([n for n in nodes if n["id"] == "f"][0], None)  # noqa: E731
    return sc, fu, pick


def test_cleared_field_passes(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch)
    sc.replace_field_text("search field", pick, "")
    assert fu.nodes[0]["value"] == ""
    assert [a for a, _ in fu.calls if a[0] == "key"] == [("key", "Ctrl+A"), ("key", "Backspace")]


def test_replaced_text_is_read_back(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch)
    sc.replace_field_text("search field", pick, "new text")
    assert fu.nodes[0]["value"] == "new text"


def test_select_all_without_effect_fails_with_text_and_layout(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch)
    fu.ctrl_a_noop = True
    with pytest.raises(S.StepFail) as e:
        sc.replace_field_text("search field", pick, "")
    msg = str(e.value)
    assert "select-all had no effect" in msg
    assert "agent-two-15204" in msg          # Backspace took the char before the caret only
    assert "foreground layout 0419 (ru-RU)" in msg
    # no fallback, no retry: Ctrl+A was sent once, nothing typed
    assert len(fu.ctrl_a_stacks) == 1
    assert not [a for a, _ in fu.calls if a[0] == "type"]


def test_wrong_text_after_typing_fails(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch)
    fu.drop_typing = 1
    with pytest.raises(S.StepFail, match="the typed text is gone"):
        sc.replace_field_text("search field", pick, "abc", mismatch="the typed text is gone")


def test_layout_read_is_the_user32_call_of_the_foreground_window(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch)
    seen = []
    sc.ps1 = lambda script: seen.append(script) or (0, "0409 (en-US)\n")
    assert sc.foreground_layout() == "0409 (en-US)"
    assert "GetForegroundWindow" in seen[0] and "GetWindowThreadProcessId" in seen[0] \
        and "GetKeyboardLayout" in seen[0]


def test_layout_read_failure_is_named_not_hidden(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch)
    sc.ps1 = lambda script: (1, "")
    assert sc.foreground_layout().startswith("unknown")


# -- guard: Ctrl+A is only ever sent from inside clear_field ------------------------------------------------
def _assert_only_in_clear_field(stacks, at_least):
    assert len(stacks) >= at_least, stacks
    for names in stacks:
        assert "clear_field" in names, "Ctrl+A sent outside Scenario.clear_field: " + " < ".join(names[:6])


def test_guard_agent_steps_send_ctrl_a_only_from_clear_field(tmp_path, monkeypatch):
    sc, app, guest = TA._make(tmp_path, monkeypatch)
    stacks = []
    orig = sc.gi

    def gi(*args, **k):
        if args[:2] == ("key", "Ctrl+A"):
            import sys as _s
            f, names = _s._getframe(1), []
            while f is not None:
                names.append(f.f_code.co_name)
                f = f.f_back
            stacks.append(names)
        return orig(*args, **k)
    sc.gi = gi
    res = TA._run_agent_steps(sc)
    assert res[0], res
    _assert_only_in_clear_field(stacks, 3)      # base field, API key, search clear


def test_guard_login_sends_ctrl_a_only_from_clear_field(tmp_path, monkeypatch):
    sc, calls = TS._a_login(tmp_path, monkeypatch, ("barechat http://x", "chat"))
    sc.login()
    _assert_only_in_clear_field(sc.fu.ctrl_a_stacks, 1)


def test_guard_typing_retry_sends_ctrl_a_only_from_clear_field(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch, value="")
    fu.drop_typing = 1
    sc.type_and_verify("search field", pick, "abc", "lost")
    _assert_only_in_clear_field(fu.ctrl_a_stacks, 1)


def test_layout_read_skips_the_report_framing_lines(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch)
    sc.ps1 = lambda script: (0, "0419 (ru-RU)\nEND")
    assert sc.foreground_layout() == "0419 (ru-RU)"
    sc.ps1 = lambda script: (0, "0419 (ru-RU)\nsession=1\nusersession=1\nEND")
    assert sc.foreground_layout() == "0419 (ru-RU)"


def test_layout_read_with_only_framing_is_unknown_not_END(tmp_path, monkeypatch):
    sc, fu, pick = _field(tmp_path, monkeypatch)
    sc.ps1 = lambda script: (0, "END")
    got = sc.foreground_layout()
    assert got.startswith("unknown (") and got != "END"
