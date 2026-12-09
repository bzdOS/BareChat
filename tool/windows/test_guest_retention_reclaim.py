# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_RETENTION_RECLAIM_MODULE
# MODULE: test_guest_retention_reclaim.py
# purpose: Offline test of the cross-process handle reclaim: a guest file kept
#   locked by an agent handle that a dead host process never closed
#   (09.12: prune=FAIL on every Windows verdict) is freed by
#   guest_agent.reclaim_stale_handles, and guest_retention uses it exactly
#   once, only for a sharing violation, then retries the delete.
# input: none (pytest); subprocess.run is faked with the locking guest model of
#   test_guest_agent_handle_leak.py, run_ps with a delete that refuses a path
#   while an agent handle is open on it
# output: pass/fail
# sideEffects: none (no real guest, no virsh)
# usedBy: [pytest]
# END_TEST_GUEST_RETENTION_RECLAIM_MODULE
import json
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_retention as R  # noqa: E402
from test_guest_agent_handle_leak import LockingGuest  # noqa: E402

LEAKED = "E:\\bc-guest\\tmp\\input1792438-127"
LISTING = f"ITEM|{LEAKED}|31\nITEM|C:\\bc-old1|5\n"
BUSY_RU = ("Не удается удалить элемент " + LEAKED + "\\report.txt: Процесс не "
           "может получить доступ к файлу \"report.txt\", так как этот файл "
           "используется другим процессом.")


class Env:
    """The locking guest plus a powershell stand-in whose delete is refused
    while an agent handle holds LEAKED (the guest keeps the file locked)."""

    def __init__(self, f):
        self.f = f
        self.deletes = []

    def locked(self, path):
        return any(p == path + "\\report.txt" for p, _ in self.f.handles.values())

    def run_ps(self, script, timeout=0):
        if "Remove-Item" not in script:
            return 0, LISTING + "END|\n"
        import re
        out = ""
        paths = re.findall(r"'([^']*)'", script)
        for p in paths:
            if not (p == LEAKED or p == "C:\\bc-old1"):
                continue
            self.deletes.append(p)
            if self.locked(p):
                out += f"LEFT|{p}|{BUSY_RU} hresult=0x80070020\n"
            else:
                out += f"GONE|{p}\n"
        return 0, out


@pytest.fixture
def env(monkeypatch):
    monkeypatch.setenv("BC_GUEST_DOMAIN", "test-guest")
    monkeypatch.setattr(G.time, "sleep", lambda s: None)
    f = LockingGuest()
    f.next_handle = 1000
    monkeypatch.setattr(G.subprocess, "run", f.run)
    monkeypatch.setattr(G, "_max_handle", None)
    monkeypatch.setattr(G, "_unclosed", set())
    monkeypatch.setattr(G, "_open_lost", False)
    e = Env(f)
    monkeypatch.setattr(R, "run_ps", e.run_ps)
    return e


def leak(f, path=LEAKED + "\\report.txt"):
    """A handle opened by a process that then died: nobody will close it."""
    return G.agent({"execute": "guest-file-open",
                    "arguments": {"path": path, "mode": "w"}})


def retention(capsys, *extra):
    with pytest.raises(SystemExit) as e:
        R.main(["--apply", *extra])
    return e.value.code, capsys.readouterr().out


def test_a_dead_process_handle_is_closed_and_the_delete_then_succeeds(
        env, capsys):
    h = leak(env.f)
    for _ in range(30):   # later lanes opened and closed many other handles
        G._close_handle(G.agent({"execute": "guest-file-open", "arguments": {
            "path": "E:\\bc-gb\\x.txt", "mode": "w"}}))
    code, out = retention(capsys)
    assert code == 0, out
    assert "RECLAIM guest_retention: closed 1 stale agent handles" in out
    assert "OK guest_retention" in out
    assert h not in env.f.handles
    assert env.deletes.count(LEAKED) == 2   # refused once, then retried


def test_reclaim_returns_exactly_the_open_handle_and_ignores_the_rest(env):
    h = leak(env.f)
    for _ in range(5):
        G._close_handle(G.agent({"execute": "guest-file-open", "arguments": {
            "path": "E:\\bc-gb\\x.txt", "mode": "w"}}))
    closed = G.reclaim_stale_handles()
    assert closed == [h]                      # closed numbers gave errors
    assert env.f.handles == {}
    assert len(env.f.close_calls) > len(closed)   # the others were tried


def test_window_bound_is_respected(env):
    h = leak(env.f)
    for _ in range(20):
        G._close_handle(G.agent({"execute": "guest-file-open", "arguments": {
            "path": "E:\\bc-gb\\x.txt", "mode": "w"}}))
    env.f.close_calls.clear()
    # probe is about h+21: a window of 10 does not reach h
    assert G.reclaim_stale_handles(window=10) == []
    assert h in env.f.handles
    probe = env.f.close_calls[0]   # the probe's own close comes first
    assert env.f.close_calls[1:] == list(range(probe - 9, probe))
    # a wide enough window finds it
    assert G.reclaim_stale_handles(window=64) == [h]


def test_default_window_calls_are_bounded(env):
    env.f.close_calls.clear()
    G.reclaim_stale_handles()
    assert len([c for c in env.f.close_calls]) <= G.STALE_WINDOW + 1


def test_no_lock_means_no_reclaim(env, capsys, monkeypatch):
    calls = []
    monkeypatch.setattr(G, "reclaim_stale_handles",
                        lambda *a, **k: calls.append(1) or [])
    code, out = retention(capsys)
    assert code == 0, out
    assert calls == []
    assert "RECLAIM" not in out
    assert env.f.close_calls == []   # not a single agent call


def test_still_locked_after_reclaim_fails_with_the_same_text(
        env, capsys, monkeypatch, tmp_path):
    leak(env.f)
    monkeypatch.setattr(G, "reclaim_stale_handles", lambda *a, **k: [])
    state = tmp_path / "s.json"
    state.write_text(json.dumps({LEAKED: R.MAX_LOCK_TICKS}))   # lock is old
    code, out = retention(capsys, "--state", str(state))
    assert code == 1
    assert f"FAIL guest_retention: {LEAKED} left: {BUSY_RU}" in out
    assert env.deletes.count(LEAKED) == 1   # nothing closed: no retry
    assert "RECLAIM" not in out
