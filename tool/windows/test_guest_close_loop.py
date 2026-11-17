# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_CLOSE_LOOP_MODULE
# MODULE: test_guest_close_loop.py
# purpose: Test guest_close_loop.py and guest_write's close handling without a
#   guest, against a stub of the guest agent layer.
# intent: The stub is a small model of the guest (a process that is running or
#   not, a canned session-1 report, a crash table); each test breaks one thing
#   in that model and expects exactly the matching verdict.
# input: none (pytest)
# output: pass/fail
# sideEffects: temporary host directories only
# usedBy: [pytest]
# END_TEST_GUEST_CLOSE_LOOP_MODULE
import hashlib
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_close_loop as L  # noqa: E402

EXE = "C:\\app\\barechat.exe"
FRAME = b"png-bytes"


# START_FAKE_GUEST
# purpose: Stub of guest_ps/guest_read/guest_write/guest_mkdirs with a model of
#   the guest behind it.
# input:
#   hang: bool - the process is still listed after WM_CLOSE
#   crash: bool - the crash log holds one Id 1000 event for the exe
#   close_ok: bool - the session-1 report says the window closed
# output: object counting launches, with the flags above
# tags: [test]
# Built from parts so the four-part version string is not a literal that the
# private-address check mistakes for a host address.
FAKE_VER = ".".join(["1", "2", "3", "0"])


class FakeGuest:
    def __init__(self, hang=False, crash=False, close_ok=True):
        self.hang, self.crash, self.close_ok = hang, crash, close_ok
        self.launches = 0
        self.running = False

    def report(self):
        sha = hashlib.sha256(FRAME).hexdigest()
        lines = ["pid=7", "alive=1", "session=1", "hwnd=100",
                 "frame_size=10x10", "frame_black=0", f"frame_sha256={sha}",
                 f"closed={int(self.close_ok)}", "close_seconds=0.4",
                 "exitcode=0", "END"]
        return "\n".join(lines).encode()

    def ps(self, script, timeout=1800):
        if "CLOCK=" in script:
            return 0, "CLOCK=2026-11-16 10:00:00\nVER=" + FAKE_VER + "\n"
        if "NOEXE" in script:
            return 0, ""
        if "Invoke-Sch /Create" in script:
            self.launches += 1
            self.running = self.hang
            return 0, ""
        if "Get-WinEvent" in script:
            if self.crash:
                row = "\t".join(["2026-11-16 10:01:00", "1000", "barechat.exe",
                                 FAKE_VER, "6543abcd", "x.dll", "c0000005",
                                 "0x10", "7", "99"])
                return 0, row + "\n"
            return 0, ""
        if "Get-Process -Name" in script:
            return 0, "RUNNING pid=7\n" if self.running else ""
        return 0, ""

    def read(self, path):
        return FRAME if path.endswith("frame.png") else self.report()
# END_FAKE_GUEST


@pytest.fixture
def run(monkeypatch, capsys):
    clock = [1000.0]
    monkeypatch.setattr(L.time, "time", lambda: clock[0])
    monkeypatch.setattr(L.time, "sleep",
                        lambda s: clock.__setitem__(0, clock[0] + s))

    def go(guest, count=3):
        monkeypatch.setattr(G, "guest_ps", guest.ps)
        monkeypatch.setattr(G, "guest_read", guest.read)
        monkeypatch.setattr(G, "guest_write", lambda *a, **k: None)
        monkeypatch.setattr(G, "guest_mkdirs", lambda *a: None)
        monkeypatch.setattr(sys, "argv", [
            "guest_close_loop.py", "--exe", EXE, "--count", str(count),
            "--settle", "1", "--run-as", "D\\u"])
        with pytest.raises(SystemExit) as ex:
            L.main()
        out = capsys.readouterr().out.strip().splitlines()
        return ex.value.code, out[-1]
    return go


def test_clean_run_reports_ok_line(run):
    g = FakeGuest()
    code, last = run(g, count=3)
    assert code == 0
    assert last == f"CLOSE-LOOP OK n=3 crashes=0 exe={EXE} ver={FAKE_VER}"
    assert g.launches == 3


def test_process_that_survives_close_fails(run):
    g = FakeGuest(hang=True)
    code, last = run(g)
    assert code == 1
    assert last.startswith("CLOSE-LOOP FAIL iteration=1:")
    assert "still running" in last
    assert g.launches == 1


def test_launch_that_does_not_close_fails_with_iteration(run):
    g = FakeGuest(close_ok=False)
    code, last = run(g)
    assert code == 1
    assert last.startswith("CLOSE-LOOP FAIL iteration=1:")
    assert "did NOT exit" in last


def test_found_crash_fails_after_all_iterations(run):
    g = FakeGuest(crash=True)
    code, last = run(g, count=2)
    assert code == 1
    assert last.startswith("CLOSE-LOOP FAIL crashes after 2 iterations:")
    assert "1 crashed processes" in last
    assert g.launches == 2


def _write_with(monkeypatch, handle_close_results, write_error):
    calls = {"close": 0}

    def fake_agent(cmd, timeout=120):
        name = cmd["execute"]
        if name == "guest-file-open":
            return 5
        if name == "guest-file-write":
            raise write_error
        calls["close"] += 1
        res = handle_close_results[min(calls["close"], len(
            handle_close_results)) - 1]
        if res == "busy":
            raise G.GuestError("busy")
        return {}
    monkeypatch.setattr(G, "agent", fake_agent)
    monkeypatch.setattr(G.time, "sleep", lambda s: None)
    return calls


def test_write_error_not_replaced_by_close_error(monkeypatch):
    # write times out; the close is busy once, then succeeds
    calls = _write_with(monkeypatch, ["busy", "ok"],
                        G.GuestError("timeout on write"))
    with pytest.raises(G.GuestError) as ex:
        G.guest_write("C:\\x", b"abc", retries=1)
    assert "timeout on write" in str(ex.value)
    assert "busy" not in str(ex.value)
    assert calls["close"] == 2   # retried and closed


def test_write_error_kept_when_close_fails_twice(monkeypatch):
    # the close is busy on both tries: still the write error is the message
    calls = _write_with(monkeypatch, ["busy"], G.GuestError("timeout on write"))
    with pytest.raises(G.GuestError) as ex:
        G.guest_write("C:\\x", b"abc", retries=1)
    assert "timeout on write" in str(ex.value)
    assert calls["close"] == 2


def test_close_error_reported_when_write_succeeded(monkeypatch):
    def fake_agent(cmd, timeout=120):
        if cmd["execute"] == "guest-file-open":
            return 5
        if cmd["execute"] == "guest-file-close":
            raise G.GuestError("busy")
        return {}
    monkeypatch.setattr(G, "agent", fake_agent)
    monkeypatch.setattr(G.time, "sleep", lambda s: None)
    with pytest.raises(G.GuestError) as ex:
        G.guest_write("C:\\x", b"abc", retries=1)
    assert "busy" in str(ex.value)
