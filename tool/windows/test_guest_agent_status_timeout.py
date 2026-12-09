# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_AGENT_STATUS_TIMEOUT_MODULE
# MODULE: test_guest_agent_status_timeout.py
# purpose: Offline test that a host-side virsh timeout (TimeoutExpired) does
#   not kill a guest operation: guest-exec-status is retried, guest-exec is
#   never resent, and a caller deadline stops further attempts.
# input: none (pytest); subprocess.run and time.sleep are faked
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_AGENT_STATUS_TIMEOUT_MODULE
import json
import os
import subprocess
import sys
import time
from types import SimpleNamespace

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402


def install(monkeypatch, script):
    """script: name -> list of outcomes (an exception instance or a return
    value), consumed in order; the last one repeats."""
    monkeypatch.setenv("BC_GUEST_DOMAIN", "test-guest")
    monkeypatch.setattr(G.time, "sleep", lambda s: None)
    log = []

    def run(argv, capture_output=False, text=False, timeout=None):
        name = json.loads(argv[4])["execute"]
        log.append(name)
        outs = script[name]
        o = outs.pop(0) if len(outs) > 1 else outs[0]
        if isinstance(o, Exception):
            raise o
        return SimpleNamespace(returncode=0, stdout=json.dumps({"return": o}),
                               stderr="")
    monkeypatch.setattr(G.subprocess, "run", run)
    return log


def expired():
    return subprocess.TimeoutExpired("virsh", 1)


def test_status_poll_survives_one_host_timeout(monkeypatch):
    log = install(monkeypatch, {
        "guest-exec": [{"pid": 7}],
        "guest-exec-status": [expired(), {"exited": True, "exitcode": 0}]})
    assert G._exec("x.exe", [], 60) == 0
    assert log.count("guest-exec") == 1
    assert log.count("guest-exec-status") == 2


def test_exec_host_timeout_is_never_resent(monkeypatch):
    log = install(monkeypatch, {"guest-exec": [expired()], "guest-ping": [{}]})
    with pytest.raises(G.GuestError, match="host timeout"):
        G.agent({"execute": "guest-exec", "arguments": {}}, pause=0)
    assert log == ["guest-exec", "guest-ping"]


def test_status_always_timing_out_is_bounded_by_deadline(monkeypatch):
    log = install(monkeypatch, {"guest-exec": [{"pid": 7}],
                                "guest-exec-status": [expired()]})
    with pytest.raises(G.GuestError):
        G.agent({"execute": "guest-exec-status", "arguments": {"pid": 7}},
                attempts=50, pause=0, deadline=time.time() - 1)
    assert log == []
    # via _exec: the deadline is its own; attempts stop once it has passed
    t = [1000.0]
    monkeypatch.setattr(G.time, "time", lambda: t[0])
    n = []

    def run(argv, capture_output=False, text=False, timeout=None):
        name = json.loads(argv[4])["execute"]
        if name == "guest-exec":
            return SimpleNamespace(returncode=0, stderr="", stdout=json.dumps(
                {"return": {"pid": 7}}))
        n.append(timeout)
        t[0] += timeout          # each hung call burns its whole timeout
        raise expired()
    monkeypatch.setattr(G.subprocess, "run", run)
    with pytest.raises(G.GuestError):
        G._exec("x.exe", [], 5)
    assert len(n) <= 6 and all(1 <= x <= 5 for x in n)
