# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
"""net_cut returns only after app A shows the offline composer line; b_send_offline follows it (behaviour through a fake)."""
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import stand_scenario as S  # noqa: E402


def _sc(polls_until_offline):
    """A fake whose A shows the offline line from poll number polls_until_offline (None: never). Side B is the
    Linux bundle outside the guest firewall: its tree never shows the offline line, and net_cut must not read it."""
    sc = S.Scenario.__new__(S.Scenario)
    sc.cfg = {"sync_wait": 7}
    sc.calls = []
    sc.polls = 0
    sc.fw_block = lambda: sc.calls.append("fw_block")
    sc.send_b = lambda text, *a, **k: sc.calls.append("send_b")
    sc.frame_a = lambda *a, **k: None

    def a_text(*a, **k):
        sc.polls += 1
        sc.calls.append("read")
        if polls_until_offline is not None and sc.polls >= polls_until_offline:
            return "composer: Sending disabled · offline"
        return "composer: type a message"
    sc.a_text = a_text

    def b_text(*a, **k):
        sc.calls.append("read_b")
        return "composer: type a message"
    sc.b_text = b_text
    return sc


@pytest.fixture()
def clock(monkeypatch):
    now = [0.0]
    sleep = lambda s: now.__setitem__(0, now[0] + s)   # noqa: E731
    real = S.poll   # poll binds time.time/sleep as defaults at definition: pass the fake clock explicitly
    monkeypatch.setattr(S, "poll", lambda check, timeout, interval=5: real(check, timeout, interval, lambda: now[0], sleep))
    monkeypatch.setattr(S.time, "sleep", sleep)
    return now


def test_send_b_only_after_the_offline_line_appears(clock):
    sc = _sc(3)
    sc.net_cut()
    assert sc.polls == 3
    try:
        sc.b_send_offline()
    except S.StepFail:
        pass
    assert sc.calls[:5] == ["fw_block", "read", "read", "read", "send_b"]


def test_net_cut_passes_with_b_never_offline_and_never_reads_b(clock):
    # B (Linux, outside the guest firewall) shows no offline line: waiting for it failed the 402aedbd run
    sc = _sc(2)
    sc.net_cut()
    assert "read_b" not in sc.calls


def test_never_offline_fails_with_reason_and_no_send(clock):
    sc = _sc(None)
    with pytest.raises(S.StepFail) as e:
        sc.net_cut()
    assert str(e.value) == "app A did not go offline within 50s (net_cut_offline) after the block"
    assert "send_b" not in sc.calls


def test_indicator_inside_45s_passes(clock):
    sc = _sc(15)   # polls at 0, 3, 6 ... 42 s: the 15th read is at 42 s
    sc.net_cut()
    assert sc.polls == 15 and clock[0] <= 45


def test_limit_is_50s_not_the_25s_settle(clock):
    sc = _sc(None)
    with pytest.raises(S.StepFail):
        sc.net_cut()
    assert 50 <= clock[0] < 50 + S.STEP_POLL
