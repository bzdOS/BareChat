# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""The Windows net steps take their texts, waits and verdicts from expect_core (behaviour through a fake)."""
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402


def _sc(shown):
    sc = S.Scenario.__new__(S.Scenario)
    sc.cfg = {"sync_wait": 7}
    sc.calls = []
    sc.send_b = lambda text, *a, **k: sc.calls.append(("send_b", text))
    sc.frame_a = lambda *a, **k: None
    sc.a_text = lambda *a, **k: shown
    sc.wait_text = lambda name, needle, secs, *a, **k: (sc.calls.append(("wait", needle, secs)), shown_ok[0])[1]
    return sc


shown_ok = [True]


def test_offline_leak_raises_the_pinned_verdict(monkeypatch):
    slept = []
    monkeypatch.setattr(S.time, "sleep", slept.append)
    sc = _sc("... offline from B ...")
    with pytest.raises(S.StepFail) as e:
        sc.b_send_offline()
    assert str(e.value) == "A got B's message during the cut: the block does not work"
    assert sc.calls == [("send_b", "offline from B")] and slept == [7]


def test_no_leak_passes(monkeypatch):
    monkeypatch.setattr(S.time, "sleep", lambda s: None)
    _sc("nothing here").b_send_offline()


def test_reconnect_wait_is_four_sync_waits_and_verdict_pinned():
    shown_ok[0] = False
    sc = _sc("")
    with pytest.raises(S.StepFail) as e:
        sc.recv_after_restore()
    assert str(e.value) == "A did not show B's message after the network came back"
    assert sc.calls == [("wait", "offline from b", 28)]
    shown_ok[0] = True
