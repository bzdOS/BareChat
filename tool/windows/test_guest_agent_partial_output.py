# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_AGENT_PARTIAL_MODULE
# MODULE: test_guest_agent_partial_output.py
# purpose: A guest script that hangs reports what it printed (decoded, bounded)
#   in the timeout error; guest output in cp866/cp1251 is decoded, not garbled.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_AGENT_PARTIAL_MODULE
import base64
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
from test_guest_agent import FakeAgent  # noqa: E402

RU = "Сборка упала: нет файла"


class HangingAgent(FakeAgent):
    """The script's own guest-exec never exits; its .out holds `partial`."""

    def __init__(self, partial):
        super().__init__()
        self.partial = partial

    def __call__(self, cmd, timeout=120):
        name, args = cmd["execute"], cmd.get("arguments", {})
        if name == "guest-exec":
            if any("Bypass" in a for a in args.get("arg", [])):
                self.cmds.append(cmd)
                return {"pid": 99}   # the script itself: never finishes
        if name == "guest-exec-status" and args["pid"] == 99:
            self.cmds.append(cmd)
            return {"exited": False}
        if name == "guest-file-read" and \
                self.handles[args["handle"]][0].endswith(".out"):
            self.cmds.append(cmd)
            return {"buf-b64": base64.b64encode(self.partial).decode(),
                    "eof": True}
        return super().__call__(cmd, timeout)


@pytest.fixture
def clock(monkeypatch):
    c = [0.0]
    monkeypatch.setattr(G.time, "time", lambda: c[0])
    monkeypatch.setattr(G.time, "sleep", lambda s: c.__setitem__(0, c[0] + s))
    monkeypatch.setenv("BC_GUEST_TMP", "C:\\scratch")


def test_timeout_error_carries_decoded_partial_cp866(clock, monkeypatch):
    monkeypatch.setattr(G, "agent", HangingAgent(RU.encode("cp866")))
    with pytest.raises(G.GuestError) as ex:
        G.guest_ps("x", timeout=5)
    assert "did not finish in 5s" in str(ex.value)
    assert RU in str(ex.value)
    assert ex.value.partial == RU


def test_timeout_partial_is_bounded_to_the_tail(clock, monkeypatch):
    big = b"A" * (G.PARTIAL_TAIL * 2) + b"END"
    monkeypatch.setattr(G, "agent", HangingAgent(big))
    with pytest.raises(G.GuestError) as ex:
        G.guest_ps("x", timeout=5)
    assert len(ex.value.partial) == G.PARTIAL_TAIL
    assert ex.value.partial.endswith("END")


def test_timeout_with_unreadable_output_still_raises_timeout(clock, monkeypatch):
    f = HangingAgent(b"")
    f.busy = 10 ** 6
    monkeypatch.setattr(G, "agent", f)
    with pytest.raises(G.GuestError, match="did not finish in 5s"):
        G.guest_ps("x", timeout=5)


@pytest.mark.parametrize("enc", ["cp866", "utf-8"])
def test_normal_guest_ps_output_is_decoded(clock, monkeypatch, enc):
    class F(FakeAgent):
        def __call__(self, cmd, timeout=120):
            a = cmd.get("arguments", {})
            if cmd["execute"] == "guest-file-read" and \
                    self.handles[a["handle"]][0].endswith(".out"):
                return {"buf-b64": base64.b64encode(RU.encode(enc)).decode(),
                        "eof": True}
            return super().__call__(cmd, timeout)
    monkeypatch.setattr(G, "agent", F())
    assert G.guest_ps("x") == (0, RU)


@pytest.mark.parametrize("enc", ["cp866", "utf-8"])
def test_run_encoded_ps_output_is_decoded(enc):
    def agent_fn(cmd, timeout=120):
        if cmd["execute"] == "guest-exec":
            return {"pid": 7}
        return {"exited": True, "exitcode": 0,
                "out-data": base64.b64encode(RU.encode(enc)).decode()}
    assert G.run_encoded_ps("x", "ps.exe", 5, agent_fn=agent_fn) == (0, RU)
