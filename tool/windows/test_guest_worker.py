# SPDX-License-Identifier: AGPL-3.0-or-later
"""The run's long-lived guest worker (guest_worker.py), host side, against a
Python stand-in for the guest side: the same file protocol (request with an end
line and a sha256, answer with a BC-RC line, heartbeat file). The PowerShell
worker itself is NOT run here; only the real guest can prove it."""
import os
import re
import sys
import types

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_worker as W  # noqa: E402

TMP = "E:\\bc-guest\\tmp"
RUN = "t1"


class FakeGuest:
    """Files of the guest and a worker that serves requests when the host sleeps."""

    def __init__(self, mode="alive"):
        self.files = {}
        self.t = 1000.0
        self.mode = mode      # alive | dead | corrupt | none (no worker yet)
        self.starts = []
        self.tick = 0
        self.token = None
        self.ran = []         # scripts the worker ran

    # -- the clock the host code sees
    def time(self):
        return self.t

    def sleep(self, s):
        self.t += s
        self.step()

    # -- the worker's loop body
    def step(self):
        if self.mode == "dead" or self.token is None:
            return
        self.tick += 1
        state = "idle"
        for name in sorted(n for n in self.files if n.endswith(".req")):
            m = re.search(r"bcw-%s-(.+)-L(\d+)\.req$" % RUN, name)
            raw = self.files.pop(name).decode("utf-8")
            body, _, sha = raw.rpartition(W.END_MARK)
            import hashlib
            if self.mode == "corrupt" or hashlib.sha256(body.encode()).hexdigest() != sha:
                text, rc = "BC-WORKER request corrupted in transit", 253
            else:
                self.ran.append(body)
                text, rc = self.run(body)
            rep = name[:-len(m.group(0))] + "bcw-%s-%s.rep" % (RUN, m.group(1))
            self.files[rep] = (text + "\r\nBC-RC %d\r\n" % rc).encode()
        self.files[f"{TMP}\\bcw-{RUN}.hb"] = f"{self.token} 99 {self.tick} {state}".encode()

    def run(self, body):
        m = re.search(r"\$global:BCRC = (\d+); return", body)
        return "out of: " + body.splitlines()[0], int(m.group(1)) if m else 0

    # -- what the host calls
    def agent(self, cmd, **kw):
        assert cmd["execute"] == "guest-exec"
        self.starts.append(cmd["arguments"]["arg"])
        args = cmd["arguments"]["arg"]
        self.token = args[args.index("-Token") + 1]
        self.tick = 0
        self.step()
        return {"pid": 5}

    def write(self, path, blob, retries=3, verify=True):
        self.files[path] = blob
        assert path.endswith((".req", ".stop", ".ps1"))
        if path.endswith(".req"):
            assert verify is False   # the worker checks the sha itself

    def read_once(self, path):
        return self.files.get(path)


@pytest.fixture
def guest(monkeypatch):
    g = FakeGuest()
    monkeypatch.setattr(G, "guest_tmp", lambda: TMP)
    monkeypatch.setattr(G, "guest_mkdirs", lambda *d: None)
    monkeypatch.setattr(G, "guest_write", g.write)
    monkeypatch.setattr(G, "guest_read_once", g.read_once)
    monkeypatch.setattr(G, "agent", g.agent)
    monkeypatch.setattr(W, "time", types.SimpleNamespace(time=g.time, sleep=g.sleep))

    def no_guest_ps(*a, **k):
        raise AssertionError("fell back to guest_ps")
    monkeypatch.setattr(G, "guest_ps", no_guest_ps)
    monkeypatch.delenv(W.RUN_ENV, raising=False)
    return g


def test_request_is_answered_and_exit_code_comes_back(guest):
    guest.mode = "alive"
    guest.token = "tok"            # a worker of this run is already there
    guest.files[f"{TMP}\\bcw-{RUN}.hb"] = b"tok 99 1 idle"
    rc, text = W.worker_ps("Write-Output 'x'\nexit 7\n", 90, run=RUN)
    assert rc == 7 and text.startswith("out of: Write-Output")
    assert "exit 7" not in guest.ran[0]          # the only change made to the script
    assert guest.starts == []                    # nothing started: it was there


def test_exit_rewrite_only_touches_exit_with_a_number():
    assert W.rewrite_exit("if (-not $ok) { exit 4 }\n$exitstage = 1\n") == \
        "if (-not $ok) { $global:BCRC = 4; return }\n$exitstage = 1\n"


def test_first_request_starts_the_worker_once_for_the_run(guest):
    assert W.worker_ps("'a'\n", 90, run=RUN)[0] == 0
    assert len(guest.starts) == 1
    assert "-Run" in guest.starts[0] and RUN in guest.starts[0]
    assert W.worker_ps("'b'\n", 90, run=RUN)[0] == 0
    assert len(guest.starts) == 1                # the second call paid no start


def test_worker_that_ended_on_idle_is_started_again(guest):
    W.worker_ps("'a'\n", 90, run=RUN)
    guest.files[f"{TMP}\\bcw-{RUN}.hb"] = f"{guest.token} 99 5 stopped".encode()
    guest.token = None                           # the process is gone
    W.worker_ps("'b'\n", 90, run=RUN)
    assert len(guest.starts) == 2


def test_dead_worker_is_a_loud_fail_naming_the_heartbeat(guest):
    W.worker_ps("'a'\n", 90, run=RUN)            # started, served
    guest.mode = "dead"                          # it dies; heartbeat frozen
    with pytest.raises(G.GuestError, match=r"guest worker t1 died: heartbeat frozen at tick \d+"):
        W.worker_ps("'b'\n", 90, run=RUN)
    assert len(guest.starts) == 1                # never quietly started a second one


def test_worker_that_never_shows_a_heartbeat_after_start_fails(guest, monkeypatch):
    monkeypatch.setattr(G, "agent", lambda cmd, **kw: {"pid": 5})   # exec accepted, nothing runs
    with pytest.raises(G.GuestError, match="did not start"):
        W.worker_ps("'a'\n", 90, run=RUN)


def test_corrupted_request_is_a_fail(guest):
    W.worker_ps("'a'\n", 90, run=RUN)
    guest.mode = "corrupt"
    with pytest.raises(G.GuestError, match="corrupted in transit"):
        W.worker_ps("'b'\n", 90, run=RUN)


def test_off_without_a_run_name_uses_guest_ps(guest, monkeypatch):
    monkeypatch.setattr(G, "guest_ps", lambda s, timeout=0: (0, "classic"))
    assert W.ps("x", 30) == (0, "classic")
    monkeypatch.setenv(W.RUN_ENV, RUN)
    guest.token = "t"
    rc, text = W.ps("'q'\n", 30)
    assert text.startswith("out of: ") and guest.ran


def test_run_name_is_validated(monkeypatch):
    monkeypatch.setenv(W.RUN_ENV, "a b")
    with pytest.raises(G.GuestError):
        W.run_name()


def test_stop_writes_the_stop_marker(guest, monkeypatch):
    monkeypatch.setenv(W.RUN_ENV, RUN)
    W.stop_worker()
    assert f"{TMP}\\bcw-{RUN}.stop" in guest.files


def test_reply_parsing():
    assert W.parse_reply("a\r\nb\r\nBC-RC 4\r\n") == (4, "a\r\nb\n")
    assert W.parse_reply("half an answer") is None
    assert W.parse_reply("BC-RC 0\r\n") == (0, "")
    assert W.parse_reply("x\r\nBC-RC 2\r\n")[0] == 2


def test_worker_script_has_no_c_drive_and_no_network():
    assert "C:\\" not in W.WORKER_PS.replace("C:\\Windows", "")
    for bad in ("TcpListener", "HttpListener", "New-NetFirewallRule", "Invoke-WebRequest"):
        assert bad not in W.WORKER_PS


# -- the guest_input callers: START and the scrub fast path go through the worker --------------------
def test_session_report_start_and_scrub_use_the_worker_not_guest_ps(guest, monkeypatch):
    import guest_input as I
    monkeypatch.setenv(W.RUN_ENV, RUN)
    guest.token = "t"
    monkeypatch.setattr(G, "guest_read", lambda p: b"session=1\r\nEND\r\n")
    monkeypatch.setattr(I.time, "sleep", lambda s: None)
    seen = []
    orig = W.worker_ps
    monkeypatch.setattr(W, "worker_ps", lambda s, t=90, run=None: seen.append(t) or orig(s, t, run))
    guest.run = lambda body: ((("CHECKED" if "CHECKED" in body else "ok") + "\n"), 0)
    # fast=False: the step-by-step path (START and cleanup on the worker, the
    # report polled by the host); the single-request path is covered in
    # test_guest_input_fast.py
    rep = I.session_report("Write-Output 'start'\n", "E:\\o", "E:\\o.ps1", blob=None,
                           fast=False)
    assert rep.rstrip().endswith("END")
    assert seen == [120, 90]    # the same two timeouts guest_ps had
