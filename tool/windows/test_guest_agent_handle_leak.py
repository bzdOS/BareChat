# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_AGENT_HANDLE_LEAK_MODULE
# MODULE: test_guest_agent_handle_leak.py
# purpose: Offline test of handle reclaim in guest_agent.py. qemu-ga keeps a
#   file locked while a handle is open and numbers handles with a rising
#   counter; a guest-file-open whose answer was lost, or a close that failed
#   twice, leaves a handle nobody knows to close, and every later write to
#   the same path fails as "in use". reclaim_handles() closes those.
# input: none (pytest); subprocess.run is faked with a guest model that has
#   per-file locks, a rising handle counter and fault injection; time.sleep
#   is recorded so nothing sleeps
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_AGENT_HANDLE_LEAK_MODULE
import json
import os
import sys
from types import SimpleNamespace

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
from test_guest_agent_retry import FakeGuest, TRANSIENT  # noqa: E402

BUSY = ("internal error: unable to execute QEMU agent command "
        "'guest-file-open': failed to open file: the process cannot access "
        "the file because it is being used by another process")
MISSING = ("internal error: unable to execute QEMU agent command "
           "'guest-file-close': handle not found")
TARGET = "E:\\bc-gb\\test\\x_test.dart"


class LockingGuest(FakeGuest):
    """FakeGuest plus: a file with an open handle refuses another open, a
    close of an unknown handle is an error, an open can 'lose its answer'
    (takes effect, then reports a transient miss), a close can fail."""

    def __init__(self):
        super().__init__()
        self.lose_open_answers = 0   # next N opens take effect, answer lost
        self.close_failures = 0      # next N closes fail, handle stays
        self.close_calls = []

    def run(self, argv, capture_output=False, text=False, timeout=None):
        cmd = json.loads(argv[4])
        name, args = cmd["execute"], cmd.get("arguments", {})
        if name == "guest-file-open":
            if any(p == args["path"] for p, _ in self.handles.values()):
                self.log.append(name)
                return SimpleNamespace(returncode=1, stdout="",
                                       stderr=BUSY + "\n")
            if self.lose_open_answers:
                self.lose_open_answers -= 1
                super().run(argv)   # effect happens, handle is held
                return SimpleNamespace(returncode=1, stdout="",
                                       stderr=TRANSIENT + "\n")
        if name == "guest-file-close":
            self.close_calls.append(args["handle"])
            if self.close_failures:
                self.close_failures -= 1
                self.log.append(name)
                return SimpleNamespace(returncode=1, stdout="",
                                       stderr=HARD_CLOSE + "\n")
            if args["handle"] not in self.handles:
                self.log.append(name)
                return SimpleNamespace(returncode=1, stdout="",
                                       stderr=MISSING + "\n")
        return super().run(argv, capture_output, text, timeout)


HARD_CLOSE = "internal error: close failed"


@pytest.fixture
def guest(monkeypatch):
    monkeypatch.setenv("BC_GUEST_DOMAIN", "test-guest")
    sleeps = []
    monkeypatch.setattr(G.time, "sleep", sleeps.append)
    f = LockingGuest()
    monkeypatch.setattr(G.subprocess, "run", f.run)
    monkeypatch.setattr(G, "_max_handle", None)
    monkeypatch.setattr(G, "_unclosed", set())
    monkeypatch.setattr(G, "_open_lost", False)
    return f, sleeps


def test_lost_open_answer_is_reclaimed_by_the_next_attempt(guest):
    f, sleeps = guest
    G.guest_write("E:\\bc-gb\\warm.txt", b"x")   # the process has seen handles
    f.lose_open_answers = 1
    G.guest_write(TARGET, b"content-ok", retries=3)
    assert bytes(f.files[TARGET]) == b"content-ok"
    assert f.handles == {}   # nothing is left open in the guest


def test_failed_write_names_the_reclaimed_handles(guest):
    f, sleeps = guest
    G.guest_write("E:\\bc-gb\\warm.txt", b"x")
    f.lose_open_answers = 1
    leaked = f.next_handle + 1
    f.fail_once(("guest-file-write",))   # the retry itself fails again
    with pytest.raises(G.GuestError) as ex:
        G.guest_write(TARGET, b"data", retries=2)
    assert f"reclaimed handles: [{leaked}]" in str(ex.value)
    assert TARGET in str(ex.value)


def test_close_failing_twice_lands_in_unclosed_and_is_closed_by_reclaim(guest):
    f, sleeps = guest
    f.close_failures = 2
    h = G.agent({"execute": "guest-file-open",
                 "arguments": {"path": TARGET, "mode": "w"}})
    assert G._close_handle(h) is not None
    assert G._unclosed == {h}
    assert h in f.handles   # still open in the guest
    assert G.reclaim_handles() == [h]
    assert G._unclosed == set()
    assert f.handles == {}


def test_no_sweep_when_nothing_was_lost(guest):
    f, sleeps = guest
    G.guest_write(TARGET, b"abc")
    closes = len(f.close_calls)
    opens = f.log.count("guest-file-open")
    assert G.reclaim_handles() == []
    assert len(f.close_calls) == closes          # no close issued
    assert f.log.count("guest-file-open") == opens   # no probe either


def test_a_plain_retry_without_a_leak_does_not_sweep(guest):
    f, sleeps = guest
    f.fail_once(("guest-file-write",))
    G.guest_write(TARGET, b"abc", retries=3)
    # two writes' handles (write, read-back) per good attempt plus the failed
    # one: every close is for a handle a path really opened; no sweep
    assert len(f.close_calls) == len(set(f.close_calls)) == 3
    assert G._unclosed == set()


def test_missing_handle_close_error_is_ignored(guest):
    f, sleeps = guest
    f.next_handle = 200
    G._max_handle = 197    # 198, 199 were never open handles: close errors
    G._open_lost = True
    assert G.reclaim_handles() == []   # no exception, nothing closed
    assert f.close_calls == [201, 198, 199, 200]   # probe, then the window
    assert G._open_lost is False
    assert G._max_handle == 201


def test_unknown_max_handle_sweeps_a_bounded_window(guest):
    f, sleeps = guest
    f.next_handle = 1000
    G._open_lost = True   # an open was lost before any answer was seen
    assert G._max_handle is None
    got = G.reclaim_handles()
    # probe is 1001; the sweep reaches back at most 16 handles, never 0
    assert f.close_calls[0] == 1001
    assert len(f.close_calls) - 1 <= 16
    assert got == []


def test_unclosed_handle_is_retried_before_a_retry_attempt(guest):
    f, sleeps = guest
    f.close_failures = 2
    h = G.agent({"execute": "guest-file-open",
                 "arguments": {"path": TARGET, "mode": "w"}})
    G._close_handle(h)
    # the file is locked by the unclosed handle; the first attempt fails and
    # the retry reclaims it and succeeds
    G.guest_write(TARGET, b"after-leak", retries=3)
    assert bytes(f.files[TARGET]) == b"after-leak"
    assert f.handles == {}
