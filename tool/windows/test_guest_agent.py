# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_AGENT_MODULE
# MODULE: test_guest_agent.py
# purpose: Test guest_ps against a stub of agent(): a busy output file is waited
#   for within a limit, names never repeat, and the files are deleted.
# input: none (pytest)
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_AGENT_MODULE
import base64
import os
import sys

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402


@pytest.fixture(autouse=True)
def _fresh_mkdirs_cache():
    G._MKDIRS_DONE.clear()
    yield
    G._MKDIRS_DONE.clear()


class FakeAgent:
    """agent() stub: the .out file is busy for the first `busy` opens; files
    written through guest-file-write are stored and returned by reads, so
    guest_write's sha256 read-back sees what was sent. The wrapper's .done
    marker exists from fake time `done_at` on (None: always there, as the
    real wrapper writes it the moment the tree finishes)."""

    def __init__(self, busy=0, done_at=None):
        self.busy = busy
        self.done_at = done_at
        self.cmds = []
        self.out_names = set()
        self.files = {}      # path -> bytearray
        self.handles = {}    # handle -> [path, cursor]
        self.next_handle = 0

    def __call__(self, cmd, timeout=120):
        self.cmds.append(cmd)
        name, args = cmd["execute"], cmd.get("arguments", {})
        if name == "guest-exec":
            for a in args.get("arg", []):
                if ".out" in a and "Bypass" in a:
                    self.out_names.add(a.split("> ")[1].split(" ")[0])
            return {"pid": 5}
        if name == "guest-exec-status":
            return {"exited": True, "exitcode": 0}
        if name == "guest-file-open":
            if args["path"].endswith(".done") and self.done_at is not None \
                    and G.time.time() < self.done_at:
                raise G.GuestError(
                    "guest-file-open failed: Failed to open file")
            if args["path"].endswith(".out") and self.busy > 0:
                self.busy -= 1
                raise G.GuestError("guest-file-open failed: file is busy")
            self.next_handle += 1
            self.handles[self.next_handle] = [args["path"], 0]
            return self.next_handle
        if name == "guest-file-write":
            path, pos = self.handles[args["handle"]]
            data = base64.b64decode(args["buf-b64"])
            self.files.setdefault(path, bytearray())[pos:pos] = data
            self.handles[args["handle"]][1] += len(data)
            return {}
        if name == "guest-file-read":
            path, pos = self.handles[args["handle"]]
            if path.endswith(".out"):
                return {"buf-b64": base64.b64encode(b"hello").decode(),
                        "eof": True}
            if path.endswith(".done"):
                return {"buf-b64": "", "eof": True}
            data = bytes(self.files[path])[pos:pos + 65536]
            self.handles[args["handle"]][1] += len(data)
            return {"buf-b64": base64.b64encode(data).decode(),
                    "eof": pos + len(data) >= len(self.files[path])}
        return {}


@pytest.fixture
def fake(monkeypatch):
    clock = [0.0]
    monkeypatch.setattr(G.time, "time", lambda: clock[0])
    monkeypatch.setattr(G.time, "sleep",
                        lambda s: clock.__setitem__(0, clock[0] + s))
    monkeypatch.setenv("BC_GUEST_TMP", "C:\\scratch")

    def make(busy=0, done_at=None):
        f = FakeAgent(busy, done_at)
        monkeypatch.setattr(G, "agent", f)
        return f
    return make


def test_busy_output_file_is_waited_for(fake):
    f = fake(busy=3)
    assert G.guest_ps("x") == (0, "hello")


def test_file_that_stays_busy_fails_with_file_and_wait(fake):
    f = fake(busy=10 ** 6)
    with pytest.raises(G.GuestError) as ex:
        G.guest_ps("x")
    msg = str(ex.value)
    assert ".out" in msg and "stayed busy for" in msg and "60s" in msg


def test_wrapper_exits_early_child_holds_file_beyond_free_wait(fake, monkeypatch):
    """Tree still running (no .done marker) while the file is busy for 300 s
    of fake time: that is a build in progress, not a stuck file."""
    f = fake(done_at=300)
    clock_start = G.time.time()
    tree_done_at = clock_start + 300
    real = G._exec

    def exec_(path, args, timeout):
        if any("if exist" in a and ".done" in a for a in args):
            return 0 if G.time.time() >= tree_done_at else 1
        return real(path, args, timeout)
    monkeypatch.setattr(G, "_exec", exec_)
    real_agent = G.agent

    def agent_(cmd, timeout=120):
        if (cmd["execute"] == "guest-file-open"
                and cmd["arguments"]["path"].endswith(".out")
                and G.time.time() < tree_done_at):
            raise G.GuestError("guest-file-open failed: file is busy")
        return real_agent(cmd, timeout)
    monkeypatch.setattr(G, "agent", agent_)
    assert G.guest_ps("x", timeout=1800) == (0, "hello")


def test_early_exitcode_lie_does_not_end_the_tree_wait(fake, monkeypatch):
    """The tree-done probe was answered with exit code 0 while the tree was
    still running (the 29.11 build stage: the probe returned 0 ~80 s before
    .done existed, the read started early and burned its whole 60 s on a busy
    .out). A zero probe must be confirmed by opening the marker as a file —
    the read begins only when the marker truly exists."""
    fake(done_at=96)   # status answers exited/exitcode 0 for everything
    real = G._exec

    def exec_(path, args, timeout):
        if any("if exist" in a and ".done" in a for a in args):
            return 0   # the lie: the tree is running, .done does not exist
        return real(path, args, timeout)
    monkeypatch.setattr(G, "_exec", exec_)
    real_agent = G.agent

    def agent_(cmd, timeout=120):
        if (cmd["execute"] == "guest-file-open"
                and cmd["arguments"]["path"].endswith(".out")
                and G.time.time() < 96):
            raise G.GuestError("guest-file-open failed: file is busy")
        return real_agent(cmd, timeout)
    monkeypatch.setattr(G, "agent", agent_)
    assert G.guest_ps("x", timeout=1800) == (0, "hello")


def test_marker_present_but_file_stuck_keeps_old_failure(fake, monkeypatch):
    f = fake(busy=10 ** 6)   # _exec says exit 0 for the marker check
    with pytest.raises(G.GuestError, match="stayed busy for 60s"):
        G.guest_ps("x", timeout=1800)


def test_output_names_differ_between_calls_and_are_deleted(fake):
    f = fake()
    G._seq[0] = 0
    G.guest_ps("a")
    G._seq[0] = 0   # a new process with the same counter must not collide
    G.guest_ps("b")
    assert len(f.out_names) == 2
    dels = [c for c in f.cmds if c["execute"] == "guest-exec"
            and any(a.startswith("del ") or " del " in a
                    for a in c["arguments"].get("arg", []))]
    assert len(dels) == 4


def test_failed_del_does_not_hide_the_result(fake, monkeypatch):
    f = fake()
    real = G._exec

    def exec_(path, args, timeout):
        if any("del " in a for a in args):
            raise G.GuestError("del failed")
        return real(path, args, timeout)
    monkeypatch.setattr(G, "_exec", exec_)
    assert G.guest_ps("x") == (0, "hello")


def test_mkdirs_existing_dir_after_failed_mkdir_is_success(monkeypatch):
    """Two guest commands at once: one mkdir fails 'already exists'."""
    calls = []

    def fake_exec(path, args, timeout):
        calls.append(args[-1])
        return 1 if "mkdir" in args[-1] else 0   # cd /d finds the directory
    monkeypatch.setattr(G, "_exec", fake_exec)
    G.guest_mkdirs("C:\\x\\y")
    assert any(c.startswith("cd /d") for c in calls)


def test_mkdirs_really_missing_dir_still_fails(monkeypatch):
    monkeypatch.setattr(G, "_exec", lambda path, args, timeout: 1)
    with pytest.raises(G.GuestError, match="mkdir"):
        G.guest_mkdirs("C:\\x\\y")


def test_wrapper_ignores_processes_older_than_their_recorded_parent():
    # a child cannot predate its parent: a long-lived process whose recorded
    # parent pid was reused by the wrapper must not be waited for
    ps = G._wrapper_script("C:\\g\\run1")
    assert "function Get-Desc($p, $t)" in ps
    assert "Where-Object { $_.CreationDate -ge $t }" in ps
    assert "Get-Desc $_.ProcessId $_.CreationDate" in ps
    assert "$me = (Get-CimInstance Win32_Process -Filter \"ProcessId=$PID\").CreationDate" in ps
    assert "@(Get-Desc $PID $me)" in ps


# --- round-trip overhead: _exec backoff and the mkdir cache ----------------
def test_exec_backoff_returns_on_third_check_with_little_sleep(monkeypatch):
    sleeps, checks = [], []

    def fake_agent(cmd, *a, **k):
        if cmd["execute"] == "guest-exec":
            return {"pid": 5}
        checks.append(1)
        return {"exited": len(checks) >= 3, "exitcode": 7}
    monkeypatch.setattr(G, "agent", fake_agent)
    monkeypatch.setattr(G.time, "sleep", sleeps.append)
    assert G._exec("p", [], 30) == 7
    assert len(checks) == 3 and sum(sleeps) < 0.5 and sleeps == [0.05, 0.1]


def test_exec_backoff_settles_at_one_second(monkeypatch):
    sleeps, checks = [], []

    def fake_agent(cmd, *a, **k):
        if cmd["execute"] == "guest-exec":
            return {"pid": 5}
        checks.append(1)
        return {"exited": len(checks) >= 8, "exitcode": 0}
    monkeypatch.setattr(G, "agent", fake_agent)
    monkeypatch.setattr(G.time, "sleep", sleeps.append)
    G._exec("p", [], 30)
    assert sleeps == [0.05, 0.1, 0.2, 0.4, 1, 1, 1]


def test_exec_never_exiting_raises_the_same_error(monkeypatch):
    t = [0.0]

    def sleep(s):
        t[0] += s
    monkeypatch.setattr(G.time, "time", lambda: t[0])
    monkeypatch.setattr(G.time, "sleep", sleep)
    monkeypatch.setattr(G, "agent", lambda cmd, *a, **k:
                        {"pid": 9} if cmd["execute"] == "guest-exec"
                        else {"exited": False})
    with pytest.raises(G.GuestError) as err:
        G._exec("p", [], 3)
    assert str(err.value) == "guest process 9 did not finish in 3s"


def test_mkdirs_same_dir_twice_runs_one_guest_exec(monkeypatch):
    calls = []
    monkeypatch.setattr(G, "_exec", lambda p, a, t: calls.append(a) or 0)
    G.guest_mkdirs("C:\\once\\d")
    G.guest_mkdirs("C:\\once\\d")
    assert len(calls) == 1


def test_mkdirs_failure_is_not_cached(monkeypatch):
    calls = []
    monkeypatch.setattr(G, "_exec", lambda p, a, t: calls.append(a) or 1)
    for _ in range(2):
        with pytest.raises(G.GuestError, match="mkdir"):
            G.guest_mkdirs("C:\\bad\\d")
    # each attempt: the mkdir and the existence check
    assert len(calls) == 4
    monkeypatch.setattr(G, "_exec", lambda p, a, t: calls.append(a) or 0)
    G.guest_mkdirs("C:\\bad\\d")
    assert len(calls) == 5


# -- the per-process guest call counters read by the step meter ---------------------------------------
def test_agent_counts_guest_exec_by_kind_and_every_call(monkeypatch):
    class R:
        returncode, stdout, stderr = 0, '{"return": {"pid": 1}}', ""
    monkeypatch.setattr(G.subprocess, "run", lambda *a, **k: R)
    monkeypatch.setattr(G, "domain", lambda: "d")
    monkeypatch.setattr(G, "EXEC_COUNTS", {})
    monkeypatch.setattr(G, "AGENT_CALLS", [0])
    snap = G.exec_snapshot()
    G.agent({"execute": "guest-exec"})
    with G.exec_kind("uia"):
        G.agent({"execute": "guest-exec"})
        G.agent({"execute": "guest-exec"})
    G.agent({"execute": "guest-file-open"})
    assert G.exec_since(snap) == ({"other": 1, "uia": 2}, 4)
    assert G.exec_line() == "execs: other=1 uia=2 calls=4"


def test_guest_read_once_missing_is_none_other_errors_raise(monkeypatch):
    def agent(cmd, **kw):
        raise G.GuestError(MSG[0])
    MSG = ["failed to open file 'E:\\x': The system cannot find the file specified."]
    monkeypatch.setattr(G, "agent", agent)
    assert G.guest_read_once("E:\\x") is None
    # the stand guest is a Russian Windows: qemu-ga gives its localized text
    MSG[0] = "failed to open file 'E:\\x': Не удается найти указанный файл."
    assert G.guest_read_once("E:\\x") is None
    MSG[0] = "failed to open file 'E:\\x': Системе не удается найти указанный путь."
    assert G.guest_read_once("E:\\x") is None
    MSG[0] = "file is busy"
    with pytest.raises(G.GuestError):
        G.guest_read_once("E:\\x")
