# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_TEST_GUEST_AGENT_RETRY_MODULE
# MODULE: test_guest_agent_retry.py
# purpose: Offline test of the transient-miss policy in guest_agent.py. A
#   "not available for now" miss is retried on the transport only for
#   repeatable commands (guest-ping, guest-file-open/close, guest-exec-status,
#   guest-get-*); guest-file-write, guest-file-read and guest-exec are never
#   sent twice — the transport pings until the guest answers and raises, and
#   guest_write/guest_read restart the whole operation on a fresh handle,
#   guest_write verifying the result by sha256.
# input: none (pytest); subprocess.run is faked with a model of the guest, so
#   nothing touches virsh or a real guest; the retry pause is a parameter and
#   the tests pass small values, and time.sleep is recorded, so nothing sleeps
# output: pass/fail
# sideEffects: none
# usedBy: [pytest]
# END_TEST_GUEST_AGENT_RETRY_MODULE
import base64
import json
import os
import sys
from types import SimpleNamespace

import pytest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

TRANSIENT = "Guest agent is not responding: Guest agent not available for now"
HARD = "internal error: cannot send command"
POWERSHELL = ("C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\"
              "powershell.exe")


class FakeGuest:
    """Model of the guest behind qemu-agent-command: files with per-handle
    cursors, exec pids, and a queue of one-shot faults (first matching call
    fails with the given stderr text)."""

    def __init__(self):
        self.files = {}        # path -> bytearray
        self.handles = {}      # handle -> [path, cursor]
        self.pids = []
        self.next_handle = 100
        self.log = []          # every command name, in order
        self.faults = []       # (predicate, stderr text)

    def fail_once(self, names, text=TRANSIENT):
        """Fault the next call whose command name is in `names`."""
        names = tuple(names)
        self.faults.append((lambda name: name in names, text))

    def run(self, argv, capture_output=False, text=False, timeout=None):
        cmd = json.loads(argv[4])
        name, args = cmd["execute"], cmd.get("arguments", {})
        self.log.append(name)
        for i, (pred, msg) in enumerate(self.faults):
            if pred(name):
                del self.faults[i]
                return SimpleNamespace(returncode=1, stdout="",
                                       stderr=msg + "\n")
        return SimpleNamespace(returncode=0, stdout=json.dumps(
            {"return": self.dispatch(name, args)}), stderr="")

    def dispatch(self, name, args):
        if name == "guest-ping":
            return {}
        if name == "guest-file-open":
            self.next_handle += 1
            h = self.next_handle
            path = args["path"]
            if args.get("mode") == "w":
                self.files[path] = bytearray()
            else:
                self.files.setdefault(path, bytearray())
            self.handles[h] = [path, 0]
            return h
        if name == "guest-file-write":
            path, pos = self.handles[args["handle"]]
            data = base64.b64decode(args["buf-b64"])
            self.files[path][pos:pos] = data
            self.handles[args["handle"]][1] += len(data)
            return {}
        if name == "guest-file-read":
            path, pos = self.handles[args["handle"]]
            data = getattr(self, "corrupt_next_read", None)
            if data is None:
                data = bytes(self.files[path])[pos:pos + args["count"]]
                self.handles[args["handle"]][1] += len(data)
            else:
                self.corrupt_next_read = None
            return {"buf-b64": base64.b64encode(data).decode(),
                    "eof": pos + len(data) >= len(self.files[path])}
        if name == "guest-file-close":
            self.handles.pop(args["handle"], None)
            return {}
        if name == "guest-exec":
            self.pids.append(500 + len(self.pids))
            return {"pid": self.pids[-1]}
        if name == "guest-exec-status":
            return {"exited": True, "exitcode": 0,
                    "out-data": base64.b64encode(b"hi\r\n").decode()}
        if name.startswith("guest-get-"):
            return {"name": "DESKTOP"}
        return {}


@pytest.fixture
def guest(monkeypatch):
    monkeypatch.setenv("BC_GUEST_DOMAIN", "test-guest")
    sleeps = []
    monkeypatch.setattr(G.time, "sleep", sleeps.append)
    f = FakeGuest()
    monkeypatch.setattr(G.subprocess, "run", f.run)
    return f, sleeps


WRITE = {"execute": "guest-file-write",
         "arguments": {"handle": 7, "buf-b64": ""}}


def test_transient_write_is_never_sent_twice(guest):
    f, sleeps = guest
    f.fail_once(("guest-file-write",))
    with pytest.raises(G.GuestError) as ex:
        G.agent(WRITE, pause=0)
    assert "not available for now" in str(ex.value)
    # the one-shot command is not repeated: the transport pings, then raises
    assert f.log == ["guest-file-write", "guest-ping"]
    assert sleeps == []


def test_transient_write_pings_until_the_guest_answers(guest):
    f, sleeps = guest
    f.fail_once(("guest-file-write",))
    f.fail_once(("guest-ping",))
    with pytest.raises(G.GuestError):
        G.agent(WRITE, pause=7)
    assert f.log == ["guest-file-write", "guest-ping", "guest-ping"]
    assert sleeps == [7]   # the gap comes from the pause parameter


def test_transient_write_on_a_dead_guest_is_not_repeated(guest):
    f, sleeps = guest
    f.fail_once(("guest-file-write",))
    for _ in range(6):
        f.fail_once(("guest-ping",))
    with pytest.raises(G.GuestError) as ex:
        G.agent(WRITE, pause=0)
    assert "guest-ping" in str(ex.value)
    assert f.log.count("guest-file-write") == 1   # still only one send
    assert f.log.count("guest-ping") == 6         # bounded ping wait
    assert sleeps == [0] * 5


def test_transient_ping_is_retried_bounded(guest):
    f, sleeps = guest
    for _ in range(6):
        f.fail_once(("guest-ping",))
    with pytest.raises(G.GuestError) as ex:
        G.agent({"execute": "guest-ping"}, pause=5)
    assert "not available for now" in str(ex.value)
    assert f.log == ["guest-ping"] * 6
    assert sleeps == [5] * 5


def test_get_commands_are_repeatable(guest):
    f, sleeps = guest
    for _ in range(3):
        f.fail_once(("guest-get-host-name",))
    assert G.agent({"execute": "guest-get-host-name"}, pause=1) == \
        {"name": "DESKTOP"}
    assert f.log == ["guest-get-host-name"] * 4
    assert sleeps == [1, 1, 1]


def test_hard_error_is_not_retried(guest):
    f, sleeps = guest
    f.fail_once(("guest-ping",), text=HARD)
    with pytest.raises(G.GuestError) as ex:
        G.agent({"execute": "guest-ping"}, pause=0)
    assert HARD in str(ex.value)
    assert f.log == ["guest-ping"]
    assert sleeps == []


def test_transient_read_restarts_from_a_fresh_handle(guest):
    f, sleeps = guest
    f.files["C:\\out.txt"] = bytearray(b"report-body")
    f.fail_once(("guest-file-read",))
    assert G.guest_read("C:\\out.txt") == b"report-body"
    # the lost read is not repeated: handle closed, whole read restarts on a
    # fresh open (cursor 0), so no chunk is skipped
    assert f.log == ["guest-file-open", "guest-file-read", "guest-ping",
                     "guest-file-close", "guest-file-open", "guest-file-read",
                     "guest-file-close"]
    assert sleeps == [2]


def test_guest_write_restarts_and_verifies_sha256(guest):
    f, sleeps = guest
    blob = b"payload-bytes"
    f.fail_once(("guest-file-write",))
    assert G.guest_write("C:\\scratch\\x.ps1", blob, retries=3) is None
    assert f.log.count("guest-file-write") == 2   # restart, not a resent chunk
    assert "guest-ping" in f.log
    assert f.files["C:\\scratch\\x.ps1"] == bytearray(blob)
    assert "guest-file-read" in f.log             # result verified by read-back
    assert sleeps == [2]


def test_guest_write_retries_when_the_copy_differs(guest):
    f, sleeps = guest
    blob = b"abcdef"
    f.corrupt_next_read = b"abc"   # first read-back sees a short guest copy
    assert G.guest_write("C:\\scratch\\x.ps1", blob, retries=3) is None
    # two whole attempts: (open w, write, close, open r, read, close) each
    assert f.log.count("guest-file-open") == 4
    assert f.log.count("guest-file-write") == 2
    assert f.files["C:\\scratch\\x.ps1"] == bytearray(blob)
    assert sleeps == [2]


def test_transient_exec_is_never_sent_twice(guest):
    f, _ = guest
    f.fail_once(("guest-exec",))
    with pytest.raises(G.GuestError):
        G.run_encoded_ps("write-host hi", POWERSHELL, timeout=5, poll=0)
    # a repeated guest-exec could run the process twice; one send, ping, raise
    assert f.log == ["guest-exec", "guest-ping"]


def test_transient_status_is_retried_in_place(guest):
    f, sleeps = guest
    f.fail_once(("guest-exec-status",))
    assert G.run_encoded_ps("write-host hi", POWERSHELL,
                            timeout=5, poll=0) == (0, "hi\r\n")
    assert f.log == ["guest-exec", "guest-exec-status", "guest-exec-status"]
    assert sleeps == [20]   # the in-place retry honours the module pause
