# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Round trips, cost and results of one session-1 call (a click, a UIA read)
through a FAKE qemu-agent channel and the REAL guest_agent / guest_worker /
guest_input code: the old step-by-step path (fast=False) against the single
request path (fast=True). Time is virtual: every agent command costs CALL_MS,
the guest-side work costs what the constants below say, sleeps advance the
clock. The numbers are a model of the code paths, not a measurement; the
stand run's steps.tsv has the real ones.
"""
import base64
import hashlib
import math
import os
import re
import time

import pytest

import guest_input as I

G, W = I.G, I.W

CALL_MS = 50          # one `sudo virsh qemu-agent-command` round trip
WORKER_LAT_MS = 100   # the guest worker looks for a request every 100 ms
START_GUEST_MS = 450  # START script: icacls, schtasks create + run
CLICK_MS = 500        # session-1 powershell start + Add-Type + the click
SCRUB_GUEST_MS = 150  # schtasks end/delete + Remove-Item
OUT = "E:\\bc-guest\\tmp\\input1-1"
SCR = OUT + ".ps1"
REPORT = b"session=1\r\nusersession=1\r\nsent=2\r\nexpected=2\r\nEND\r\n"


class FakeGuest:
    """qemu-ga double: file handles, guest-exec, a worker that answers
    requests by recognising the script text, and a session-1 task whose
    report appears CLICK_MS after the START."""

    def __init__(self, clock, report=REPORT, start_rc=0, write_rc=0,
                 never_report=False, worker="ok", hang_from=1):
        self.clock = clock
        self.report, self.start_rc, self.write_rc = report, start_rc, write_rc
        self.never_report = never_report
        self.worker, self.hang_from = worker, hang_from
        self.files, self.handles, self.tasks = {}, {}, set()
        self.replies = {}          # reply path -> (ready_at, bytes)
        self.calls = {}
        self.requests = 0
        self.report_ready = None
        self.tick = 0
        self.busy_until = 0
        self.log = []              # (kind, start, end) of every worker request
        self.files[G.guest_tmp() + "\\bcw-run1.hb"] = b""

    # -- the transport -----------------------------------------------------
    def agent(self, cmd, **kw):
        name = cmd["execute"]
        self.calls[name] = self.calls.get(name, 0) + 1
        self.clock.t += CALL_MS / 1000
        a = cmd.get("arguments", {})
        if name == "guest-file-open":
            return self._open(a["path"], a["mode"])
        if name == "guest-file-write":
            self.handles[a["handle"]][2].extend(base64.b64decode(a["buf-b64"]))
            return {"count": 0, "eof": False}
        if name == "guest-file-read":
            path = self.handles[a["handle"]][0]
            return {"buf-b64": base64.b64encode(self._content(path)).decode(),
                    "count": 0, "eof": True}
        if name == "guest-file-close":
            path, mode, buf = self.handles.pop(a["handle"])
            if mode == "w":
                self.files[path] = bytes(buf)
                if path.endswith(".req"):
                    self._request(path, bytes(buf))
            return {}
        if name == "guest-exec":
            return {"pid": 1}
        if name == "guest-exec-status":
            return {"exited": True, "exitcode": 0}
        raise AssertionError(f"unexpected agent command {name}")

    @property
    def total_calls(self):
        return sum(self.calls.values())

    def _open(self, path, mode):
        if mode == "r" and self._content(path) is None:
            raise G.GuestError("virsh qemu-agent-command: cannot find the file")
        h = len(self.handles) + 1000 + self.calls["guest-file-open"]
        self.handles[h] = (path, mode, bytearray())
        return h

    def _content(self, path):
        if path.endswith(".hb"):
            if self.worker == "frozen" and self.requests >= self.hang_from:
                tick = 7
            else:
                self.tick += 1
                tick = self.tick
            state = "idle"
            if self.worker == "busy_hang" and self.requests >= self.hang_from \
                    or self.clock.t < self.busy_until:
                state = "busy:x"    # the real worker beats once, then works
            return f"tok 1 {tick} {state}".encode()
        if path.endswith("\\report.txt"):
            if self.report_ready is not None and \
                    self.clock.t >= self.report_ready and not self.never_report:
                return self.report
            return None
        if path in self.replies:
            ready, data = self.replies[path]
            return data if self.clock.t >= ready else None
        return self.files.get(path)

    # -- the guest worker --------------------------------------------------
    def _request(self, path, blob):
        self.requests += 1
        if self.worker != "ok" and self.requests > self.hang_from:
            return          # a worker that never answers
        m = re.search(r"bcw-run1-(\w+)-L(\d+)\.req$", path)
        rid = m.group(1)
        text = blob.decode("utf-8")
        body, sha = text.rsplit(W.END_MARK, 1)
        assert hashlib.sha256(body.encode()).hexdigest() == sha, "bad sha"
        now = self.clock.t
        rc, out, cost = self._run(body, now)
        ready = now + (cost + WORKER_LAT_MS) / 1000
        self.busy_until = now + cost / 1000
        self.log.append((self._kind(body), now, ready))
        reply = out + f"\r\nBC-RC {rc}\r\n"
        self.replies[path.rsplit("\\", 1)[0] + f"\\bcw-run1-{rid}.rep"] = (
            ready, reply.encode())

    @staticmethod
    def _kind(body):
        if "BCREPEND" in body:
            return "wait"
        if "/Create" in body:
            return "start"
        return "scrub"

    def _cleanup(self):
        self.tasks.clear()
        for p in [p for p in self.files if "\\input" in p]:
            del self.files[p]
        self.report_ready = None

    def _run(self, body, now):
        kind = self._kind(body)
        if kind == "start":
            if "WriteAllBytes" in body:
                if self.write_rc:
                    return 6, "WRITEFAIL disk full", 100
                b64 = re.search(r"FromBase64String\('([^']*)'", body).group(1)
                self.files[SCR] = base64.b64decode(b64)
            assert SCR in self.files, "task created for a missing script"
            if self.start_rc:
                return self.start_rc, "start failed", START_GUEST_MS
            self.tasks.add("t")
            self.report_ready = now + (START_GUEST_MS + CLICK_MS) / 1000
            return 0, "SUCCESS", START_GUEST_MS
        if kind == "wait":
            ready = math.inf if self.never_report else self.report_ready
            done = min(ready, now + I.REPORT_WAIT)
            polls = int((done - now) / 0.05) + 1
            self.clock.t_hint = done
            rep = "" if ready > now + I.REPORT_WAIT else self.report.decode()
            lines = [f"BCPOLLS {polls}"]
            b64 = base64.b64encode(rep.encode()).decode()
            lines += ["BCREP64 " + b64[i:i + 2000]
                      for i in range(0, len(b64), 2000)]
            lines += ["BCREPEND", "CHECKED"]
            self._cleanup()
            cost = (done - now) * 1000 + SCRUB_GUEST_MS
            return 0, "\r\n".join(lines), cost
        assert "schtasks /End" in body
        self._cleanup()
        return 0, "CHECKED", SCRUB_GUEST_MS


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


@pytest.fixture
def world(monkeypatch):
    clock = Clock()
    monkeypatch.setattr(time, "time", clock)
    monkeypatch.setattr(time, "monotonic", clock)
    monkeypatch.setattr(time, "sleep",
                        lambda s: setattr(clock, "t", clock.t + s))
    monkeypatch.setenv(W.RUN_ENV, "run1")
    monkeypatch.setattr(G, "_MKDIRS_DONE", {G.guest_tmp()})
    made = []

    def make(**kw):
        fake = FakeGuest(clock, **kw)
        monkeypatch.setattr(G, "agent", fake.agent)
        made.append(fake)
        return fake
    make.clock = clock
    return make


def run(world, fast, blob=b"\xef\xbb\xbfSCRIPT", secret=False, **kw):
    fake = world(**kw)
    t0 = world.clock.t
    start = I.start_ps(OUT, SCR)
    err = None
    try:
        out = I.session_report(start, OUT, SCR, blob=blob, secret=secret,
                               fast=fast)
    except G.GuestError as exc:
        # the cleanup's own error (a hung helper cannot clean up either) is
        # raised over the first one, as before; keep the whole chain
        chain, e = [], exc
        while e is not None:
            chain.append(str(e))
            e = e.__context__
        out, err = None, " <- ".join(chain)
    return fake, out, err, (world.clock.t - t0) * 1000


# -- cost: round trips and ms per click / read ------------------------------
def test_round_trips_and_ms_before_after(world, capsys):
    old, rep_old, err_old, ms_old = run(world, False)
    new, rep_new, err_new, ms_new = run(world, True)
    print(f"\nclick: before {old.total_calls} agent calls, {ms_old:.0f} ms;"
          f" after {new.total_calls} calls, {ms_new:.0f} ms (modelled)")
    assert err_old is None and err_new is None
    assert rep_old == rep_new == REPORT.decode()
    assert new.total_calls < old.total_calls - 8
    assert ms_new < ms_old - 400
    assert new.calls.get("guest-file-write", 0) <= 2   # request only: no script write
    assert [k for k, *_ in new.log] == ["start", "wait"]   # two worker requests


def test_a_slow_read_waits_for_the_report_not_for_the_poll_clock(world):
    """A 2.4 s guest run (a UIA read): the old loop looks at 0.5, 1.5, 2.5 s
    and the answer is seen late; the new request returns right at the end."""
    global CLICK_MS
    saved, CLICK_MS = CLICK_MS, 2000
    try:
        _, _, _, ms_old = run(world, False)
        _, _, _, ms_new = run(world, True)
    finally:
        CLICK_MS = saved
    assert ms_new < ms_old - 400


# -- identical results ------------------------------------------------------
def test_success_report_identical_and_nothing_left(world):
    for fast in (False, True):
        fake, rep, err, _ = run(world, fast)
        assert rep == REPORT.decode() and err is None
        assert not fake.tasks and not [p for p in fake.files if "\\input" in p]


def test_big_unicode_report_survives_the_wire_intact(world):
    lines = [f"UIA1\t\tControlType.Text\t1\t2\t3\t4\t0\tЧат {i} ✓ 😀\t0\t"
             for i in range(6000)]
    big = ("\r\n".join(["session=1"] + lines + ["END"]) + "\r\n").encode("utf-8")
    _, old, _, _ = run(world, False, report=big)
    _, new, _, _ = run(world, True, report=big)
    assert old == new == big.decode("utf-8")


@pytest.mark.parametrize("fast", [False, True])
def test_start_failure_same_message_and_cleaned(world, fast):
    fake, rep, err, _ = run(world, fast, start_rc=5)
    assert err and "could not start the session-1 task (5): start failed" in err
    assert not fake.tasks and not [p for p in fake.files if "\\input" in p]


@pytest.mark.parametrize("fast", [False, True])
def test_no_session_user_same_error(world, fast):
    fake, rep, err, _ = run(world, fast, start_rc=7)
    assert err == G.NO_SESSION1_USER


def test_script_write_failure_is_a_failure_and_starts_no_task(world):
    fake, rep, err, _ = run(world, True, write_rc=6)
    assert err and err.startswith(f"write {SCR}:") and "disk full" in err
    assert not fake.tasks and not [p for p in fake.files if "\\input" in p]


@pytest.mark.parametrize("fast", [False, True])
def test_no_report_ends_at_the_same_90s_deadline_with_the_same_result(world, fast):
    fake, rep, err, ms = run(world, fast, never_report=True)
    assert err is None and rep == ""      # the caller turns "" into its FAIL
    assert 90_000 <= ms <= 94_000, ms
    assert not fake.tasks and not [p for p in fake.files if "\\input" in p]


# -- a hung helper ----------------------------------------------------------
def test_dead_helper_is_seen_in_seconds_not_at_the_deadline(world, monkeypatch):
    # the guest says the helper's process (pid 1 in the heartbeat) is gone
    monkeypatch.setattr(G, "guest_ps", lambda s, timeout=0: (0, "BC-PROC-GONE"))
    fake, rep, err, ms = run(world, True, worker="frozen", hang_from=1)
    assert err and "died: process 1 is gone" in err
    wait = [e - s for k, s, e in fake.log if k == "wait"]
    assert ms < 15_000, ms


def test_helper_that_hangs_busy_fails_within_the_request_deadline(world):
    seen = []
    real = I.W.ps

    def timed(script, timeout=90):
        t0 = time.time()
        try:
            return real(script, timeout)
        except G.GuestError as exc:
            seen.append((timeout, time.time() - t0, str(exc)))
            raise
    I.W.ps, saved = timed, I.W.ps
    try:
        fake, rep, err, ms = run(world, True, worker="busy_hang", hang_from=1)
    finally:
        I.W.ps = saved
    assert err and "did not finish" in err
    # the wait request: 120 s host deadline (the START got 120 s as before)
    waits = [s for s in seen if s[0] == I.WAIT_REQUEST_TIMEOUT]
    assert waits and waits[0][1] <= I.WAIT_REQUEST_TIMEOUT + 3
    assert I.WAIT_REQUEST_TIMEOUT >= I.REPORT_WAIT + 10   # waiting never cut short


def test_reply_without_its_end_marker_is_a_failure_and_still_cleans(world):
    fake = world()
    real = fake._run

    def broken(body, now):
        rc, out, cost = real(body, now)
        if "BCREPEND" in body:
            out = "partial garbage"
        return rc, out, cost
    fake._run = broken
    start = I.start_ps(OUT, SCR)
    with pytest.raises(G.GuestError, match="did not complete"):
        I.session_report(start, OUT, SCR, blob=b"x", fast=True)
    assert not fake.tasks and not [p for p in fake.files if "\\input" in p]


def test_left_file_in_the_combined_cleanup_takes_the_slow_path(world, monkeypatch):
    fake = world()
    real = fake._run

    def left(body, now):
        rc, out, cost = real(body, now)
        if "BCREPEND" in body:
            out = out.replace("CHECKED", f"LEFT {SCR}\nCHECKED")
        return rc, out, cost
    fake._run = left
    monkeypatch.setattr(I, "_list_procs", lambda: [])
    monkeypatch.setattr(G, "guest_ps",
                        lambda s, timeout=0: (0, f"LEFT {SCR}\nCHECKED\n"))
    start = I.start_ps(OUT, SCR)
    # a secret-bearing run fails on the left script, a click only warns
    with pytest.raises(G.GuestError, match="cleanup " + re.escape(SCR)):
        I.session_report(start, OUT, SCR, blob=b"x", fast=True, secret=True)
    assert I.session_report(start, OUT, SCR, blob=b"x", fast=True,
                            secret=False).startswith("session=1")


# -- the pieces -------------------------------------------------------------
def test_write_prefix_carries_the_exact_bytes_and_stops_on_failure():
    blob = b"\xef\xbb\xbf$x = 'it''s'\r\nWrite-Output 'e\xcc\x81'"
    ps = I._write_prefix(SCR, blob)
    assert base64.b64decode(re.search(r"FromBase64String\('([^']*)'", ps)
                            .group(1)) == blob
    assert ps.count("exit 6") == 2 and f"Length -ne {len(blob)}" in ps
    assert G.ps_quote(SCR) in ps


def test_split_wait_reply_parses_and_rejects_a_truncated_report():
    b64 = base64.b64encode("Привет\r\nEND\r\n".encode()).decode()
    text = f"BCPOLLS 7\nBCREP64 {b64[:8]}\nBCREP64 {b64[8:]}\nBCREPEND\nCHECKED\n"
    rep, polls, done, rest = I._split_wait_reply(text)
    assert (rep, polls, done) == ("Привет\r\nEND\r\n", 7, True)
    assert rest.strip() == "CHECKED"
    assert I._split_wait_reply("BCPOLLS 1\nCHECKED\n")[2] is False
    assert I._split_wait_reply("BCREP64 !!!\nBCREPEND\n")[2] is False


def test_wait_script_uses_the_same_end_test_and_deadline_as_the_host_loop():
    ps = I._wait_scrub_ps(OUT, SCR)
    assert f"-lt {I.REPORT_WAIT}" in ps and "END\\s*$" in ps
    assert "Start-Sleep -Milliseconds 50" in ps
    assert ps.index("BCREPEND") < ps.index("schtasks /End")   # report first
    assert G.ps_quote(OUT + "\\report.txt") in ps
