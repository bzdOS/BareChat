#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_AGENT_MODULE
# MODULE: guest_agent.py
# purpose: Shared transport for the guest_* commands: talk to the Windows guest
#   through the qemu guest agent, from the Linux host.
# intent: One place for the agent traps (quote stripping, truncated output,
#   64 KB write limit, no parent-directory creation) so the four commands never
#   re-learn them. Nothing here knows a host path or a guest name: the libvirt
#   domain comes from BC_GUEST_DOMAIN and the guest scratch directory from
#   BC_GUEST_TMP, and a missing BC_GUEST_DOMAIN is an error with a hint, not a
#   default: a default domain is how a command ends up poking a machine nobody
#   meant it to.
# input:
#   BC_GUEST_DOMAIN: env, required - libvirt domain of the Windows guest
#   BC_GUEST_TMP: env, optional - guest scratch directory
# output:
#   functions for the four commands; finish() and run() print the one-line
#   verdict `OK|FAIL <name>: <text>` and exit 0/1
# sideEffects:
#   - runs `sudo virsh qemu-agent-command` on the host
#   - creates and deletes script and output files under the guest scratch dir
#   - guest_write overwrites the guest file it is given
# usedBy:
#   - guest_push.py, guest_launch.py, guest_crashes.py, guest_deps.py
# END_GUEST_AGENT_MODULE
#
# Known traps absorbed here:
#   * the agent strips ' and " from command lines, so PowerShell is never sent
#     as a string: guest_ps writes it to a file and runs the file;
#   * the agent truncates captured output (~4000 chars), so guest_ps redirects
#     the output into a guest file and reads that back in full;
#   * one guest-file-write of 256 KB overflows the argument list, 64 KB works;
#   * guest-file-open does not create parent directories (guest_mkdirs does);
#   * a transient "not available for now" miss is retried only for repeatable
#     commands; a missed one-shot command (write/read/exec) is never resent —
#     guest_write/guest_read restart the whole operation, write with a sha256
#     read-back.
import base64
import contextlib
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import uuid

from guest_decode import decode_guest_bytes

CHUNK = 65536
DEFAULT_TMP = "E:\\bc-guest\\tmp"

TRANSIENT_MARKS = ("not available for now", "not responding")
# Commands safe to repeat when the agent missed the call (it lags right after
# a heavy in-guest build); guest-get-* counts too. A missed guest-file-write,
# guest-file-read or guest-exec may already have taken effect on the guest —
# only the answer was lost — so those are never repeated on the transport
# level; guest_write/guest_read restart the whole operation instead.
IDEMPOTENT_COMMANDS = ("guest-ping", "guest-file-open", "guest-file-close",
                       "guest-exec-status")


# CONTRACT: (raised by every guest operation) -> run -> finish(FAIL)
class GuestError(Exception):
    """Anything that makes a guest operation unusable; commands print FAIL."""


# CONTRACT: environ[BC_GUEST_DOMAIN] -> agent
def domain():
    dom = os.environ.get("BC_GUEST_DOMAIN", "").strip()
    if not dom:
        raise GuestError(
            "BC_GUEST_DOMAIN is not set (name of the libvirt domain of the "
            "Windows guest, e.g. export BC_GUEST_DOMAIN=windows11)")
    return dom


# CONTRACT: environ[BC_GUEST_TMP] -> guest_ps, guest_launch
def guest_tmp():
    return os.environ.get("BC_GUEST_TMP", "").strip() or DEFAULT_TMP


# CONTRACT: cmd -> True when repeating the command cannot change guest state
def _idempotent(cmd):
    """Repeatable: guest-ping/open/close, guest-exec-status, guest-get-*."""
    name = cmd.get("execute", "")
    return name in IDEMPOTENT_COMMANDS or name.startswith("guest-get-")


# CONTRACT: virsh stderr -> True when the agent missed the call, not refused it
def _transient(text):
    """A transient miss, as opposed to a hard refusal (bad args, no domain)."""
    return any(m in text for m in TRANSIENT_MARKS)


# CONTRACT: pause, attempts -> wait until guest-ping answers | GuestError
def _ping_wait(pause, attempts):
    """Wait for the guest agent to come back; GuestError when it won't."""
    last = None
    for i in range(attempts):
        try:
            agent({"execute": "guest-ping"}, attempts=1, pause=pause)
            return
        except GuestError as exc:
            last = exc
        if i + 1 < attempts:
            time.sleep(pause)
    raise GuestError(f"guest agent did not answer guest-ping: {last}")


# Per-process count of what this process asked of the guest agent, so a step's
# time can be set against its number of guest calls (tool/scenario/run_core.py
# StepMeter reads these). EXEC_COUNTS: guest-exec calls by kind ("input" for
# guest_input.py, "uia" for the in-process UI Automation reads, "other");
# AGENT_CALLS: every agent command, one virsh round trip each.
EXEC_COUNTS = {}
AGENT_CALLS = [0]
_exec_kind = ["other"]


# CONTRACT: kind -> the guest-exec calls made until the end of the with block,
#   and by default after it, count under that kind (process-wide, one thread)
@contextlib.contextmanager
def exec_kind(kind):
    old = _exec_kind[0]
    _exec_kind[0] = kind
    try:
        yield
    finally:
        _exec_kind[0] = old


# CONTRACT: -> a copy of the counters, to take a difference of later
def exec_snapshot():
    return {"exec": dict(EXEC_COUNTS), "calls": AGENT_CALLS[0]}


# CONTRACT: snapshot -> ({kind: guest-exec calls since}, agent calls since)
def exec_since(snap):
    ex = {k: v - snap["exec"].get(k, 0) for k, v in EXEC_COUNTS.items()
          if v - snap["exec"].get(k, 0)}
    return ex, AGENT_CALLS[0] - snap["calls"]


# CONTRACT: -> the one stderr line a tool prints for its own counters, or ""
def exec_line():
    if not AGENT_CALLS[0]:
        return ""
    parts = [f"{k}={v}" for k, v in sorted(EXEC_COUNTS.items())]
    return "execs: " + " ".join(parts + [f"calls={AGENT_CALLS[0]}"])


# START_AGENT
# purpose: Send one qemu-agent command to the guest and return its result.
# input:
#   cmd: dict - {"execute": ..., "arguments": ...} agent command
#   timeout: int - seconds for the host-side virsh call; a call that hits it
#     (subprocess.TimeoutExpired) is handled like a transient miss, never leaked
#   attempts: int - tries for a transient "agent not responding" miss or a
#     host-side timeout
#   pause: float - seconds between attempts (tests pass 0 so they do not sleep)
#   deadline: float|None - time.time() value after which no new attempt starts
#     (a polling caller passes its own deadline so retries never outlive it)
# output:
#   return: the agent's "return" value (dict, list, ...)
# sideEffects: [runs sudo virsh qemu-agent-command; effect depends on cmd]
# preconditions:
#   - BC_GUEST_DOMAIN is set and sudo allows virsh qemu-agent-command for it
# tags: [io]
# usedBy: [guest_write, guest_read, _exec, run_encoded_ps, _ping_wait]
def agent(cmd, timeout=120, attempts=6, pause=20.0, deadline=None):
    """One qemu-agent command; returns its 'return' value.

    A transient miss or a host-side virsh timeout is retried here only for
    commands where repeating the command cannot change the guest's state (see
    IDEMPOTENT_COMMANDS). A one-shot command (guest-file-write, guest-file-read,
    guest-exec) may have run on the guest with only its answer lost, so it is
    never repeated here: the transport waits for guest-ping to answer and
    raises GuestError, and the caller restarts the whole operation (guest_write,
    guest_read). Hard errors fail on the first try. A host timeout never
    escapes as TimeoutExpired: it ends as GuestError. With `deadline` set no
    new attempt starts after it.
    """
    err = ""
    AGENT_CALLS[0] += 1
    if cmd.get("execute") == "guest-exec":
        EXEC_COUNTS[_exec_kind[0]] = EXEC_COUNTS.get(_exec_kind[0], 0) + 1
    for attempt in range(attempts):
        if deadline is not None and time.time() >= deadline:
            err = err or "caller deadline passed before the call"
            break
        timed_out = False
        try:
            out = subprocess.run(
                ["sudo", "/usr/bin/virsh", "qemu-agent-command", domain(),
                 json.dumps(cmd)],
                capture_output=True, text=True, timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            err = f"host call timed out after {timeout}s"
        if not timed_out:
            if out.returncode == 0:
                return json.loads(out.stdout)["return"]
            err = out.stderr.strip()
            if not _transient(err):
                break
        if attempt + 1 >= attempts:
            break
        if _idempotent(cmd):
            time.sleep(pause)
            continue
        # one-shot command: the guest may have done the work and lost only
        # the answer; never resend it, let the caller start over
        _ping_wait(pause, attempts)
        if timed_out:
            raise GuestError(
                "virsh qemu-agent-command: answer lost to a host timeout, "
                "command not resent: " + err)
        break
    raise GuestError("virsh qemu-agent-command: " + err)
# END_AGENT
_REAL_AGENT = agent


# Handle bookkeeping for reclaim_handles (see there).
_max_handle = None      # highest handle number guest-file-open returned to us
_unclosed = set()       # handles whose guest-file-close failed
_open_lost = False      # a guest-file-open raised since the last reclaim
PROBE_PATH = "E:\\bc-gb-handle-probe.txt"   # scratch file, on E: never C:
UNKNOWN_MAX_WINDOW = 16   # sweep depth when no handle number was ever seen


# CONTRACT: path, mode -> agent guest-file-open -> handle | GuestError
#   records _max_handle on success and sets _open_lost when the open raised
def _open_handle(path, mode):
    """guest-file-open that remembers what reclaim_handles needs to know."""
    global _max_handle, _open_lost
    try:
        handle = agent({"execute": "guest-file-open",
                        "arguments": {"path": path, "mode": mode}})
    except Exception:   # GuestError and host timeout alike
        _open_lost = True   # the guest may have opened it, answer lost
        raise
    if isinstance(handle, int) and (_max_handle is None or handle > _max_handle):
        _max_handle = handle
    return handle


# CONTRACT: handle -> agent close, one retry -> None when closed, else the error
def _close_handle(handle):
    """Close an agent handle, one retry; None when closed, else the error.

    A handle that could not be closed is remembered in _unclosed so that
    reclaim_handles can try again later.
    """
    last = None
    for _ in range(2):
        try:
            agent({"execute": "guest-file-close",
                   "arguments": {"handle": handle}})
            _unclosed.discard(handle)
            return None
        except Exception as exc:   # GuestError and host timeout alike
            last = exc
            time.sleep(1)
    _unclosed.add(handle)
    return last


# START_RECLAIM_HANDLES
# purpose: Close agent file handles this process leaked, so the files they
#   keep locked can be opened again without restarting qemu-ga.
# context: qemu-ga numbers handles with one rising counter and keeps the file
#   locked while a handle is open. A guest-file-open whose answer was lost
#   (transient miss, host timeout) or a close that failed twice leaves such a
#   handle; every later open of that path then fails as "being used by
#   another process" until qemu-ga restarts (measured 08.12: handle 613860
#   leaked, probe open returned 613867, closing 613860 freed the file).
# output:
#   return: list of handles closed (guest-file-close answered)
# sideEffects:
#   - retries guest-file-close for every handle in _unclosed
#   - when an open was lost since the last call: opens and closes the probe
#     file E:\bc-gb-handle-probe.txt (never C:) and tries guest-file-close
#     for every number between the highest handle seen and the probe's
# preconditions:
#   - the guest agent is used by one lane at a time (the windows-guest lane
#     lock), so a handle number in the window (_max_handle, probe) can only
#     be one of this process's own lost opens; another process's open handle
#     there would be closed under it
#   - if no open answer was ever seen in this process (_max_handle unknown)
#     the sweep is not blind: it reaches back at most UNKNOWN_MAX_WINDOW
#     handles below the probe
# postconditions:
#   - a close error (a number that is no open handle) is expected and ignored
#   - nothing is sent when nothing was lost (_unclosed empty, no lost open)
# tags: [io]
# usedBy: [guest_write, guest_read]
def reclaim_handles():
    """Close leaked agent handles; returns the list of handles closed."""
    global _max_handle, _open_lost
    closed = []
    for handle in sorted(_unclosed):
        if _close_handle(handle) is None:
            closed.append(handle)
    if not _open_lost:
        return closed
    try:
        probe = agent({"execute": "guest-file-open",
                       "arguments": {"path": PROBE_PATH, "mode": "w"}})
    except Exception:   # still lost; keep the flag and try at the next retry
        return closed
    _open_lost = False
    _close_handle(probe)
    if not isinstance(probe, int):
        return closed
    if _max_handle is None:
        low = max(probe - UNKNOWN_MAX_WINDOW, 0)
    else:
        low = _max_handle
    for handle in range(low + 1, probe):
        try:
            agent({"execute": "guest-file-close",
                   "arguments": {"handle": handle}}, attempts=1, pause=0)
            closed.append(handle)
        except Exception:   # not an open handle: expected
            pass
    _max_handle = max(probe, _max_handle or 0)
    return closed
# END_RECLAIM_HANDLES


STALE_WINDOW = 512   # default sweep depth of reclaim_stale_handles


# START_RECLAIM_STALE_HANDLES
# purpose: Close agent file handles leaked by a host process that has since
#   died, so the guest files they keep locked can be deleted again without
#   restarting qemu-ga.
# context: reclaim_handles only knows the handles of ITS OWN process. A host
#   process killed or timed out between guest-file-open and guest-file-close
#   (guest_agent.py inside a guest_input.py run) leaves the handle open in
#   qemu-ga for good (measured 09.12: E:\bc-guest\tmp\input1792438-127\
#   report.txt held by qemu-ga itself, Restart Manager; every Windows lane
#   verdict since then said prune=FAIL). Nobody remembers its number, but
#   qemu-ga numbers handles with one rising counter, so the dead process's
#   handle is some number below the counter value a fresh open returns now.
# input:
#   window: int - the numbers probe-window+1 .. probe-1 are tried; default
#     STALE_WINDOW
# output:
#   return: list of handles closed (guest-file-close answered); raises
#     GuestError when the probe file cannot be opened (the counter is unknown)
# sideEffects:
#   - opens and closes the probe file E:\bc-gb-handle-probe.txt (never C:)
#   - one guest-file-close per number in (probe - window, probe), each with
#     attempts=1 and pause=0: no retry, no sleep
# preconditions:
#   - NO other process uses the guest agent while this runs (the windows-guest
#     lane lock held, called before the lane's build or scenario opens
#     anything): a handle number in the window that is open and belongs to
#     another live user would be closed under it
# postconditions:
#   - a close error (a number that is no open handle) is expected and ignored
#   - cost is bounded: at most `window` agent calls plus the probe's two
# rationale: the window is 512 because the cost cannot be cut below one call
#   per number (a close is not an idempotent probe, so no binary or
#   exponential search is possible) and one lane run opens on the order of
#   100 handles (every guest_write attempt opens two, the write and its
#   read-back), so 512 reaches back a few lane runs for a ~50 ms call each,
#   about half a minute at worst. A leak older than that is not found; the
#   caller still ends in its own FAIL, it is never hidden.
# tags: [io]
# usedBy: [guest_retention]
def reclaim_stale_handles(window=STALE_WINDOW):
    """Close agent handles leaked by dead processes; returns those closed."""
    probe = agent({"execute": "guest-file-open",
                   "arguments": {"path": PROBE_PATH, "mode": "w"}})
    _close_handle(probe)
    if not isinstance(probe, int):
        return []
    closed = []
    for handle in range(max(probe - window, 0) + 1, probe):
        try:
            agent({"execute": "guest-file-close",
                   "arguments": {"handle": handle}}, attempts=1, pause=0)
            closed.append(handle)
        except Exception:   # not an open handle: expected
            pass
    return closed
# END_RECLAIM_STALE_HANDLES


# CONTRACT: reclaim_handles whose own failure never hides the caller's error
def _reclaim_quietly():
    try:
        return reclaim_handles()
    except Exception:   # GuestError and host timeout alike
        return []


# START_GUEST_WRITE
# purpose: Write bytes to a guest file in 64 KB base64 pieces, verifying the
#   guest copy by sha256.
# context: guest-file-write of 256 KB overflows the agent's argument list; 64 KB
#   is measured to work (~1.5 MB/s).
# input:
#   path: str - guest path; the parent directory must already exist
#   blob: bytes - whole file content
#   retries: int - attempts before giving up (a locked file can fail once)
#   verify: bool - read the guest copy back (default). False only for a file
#     whose reader checks its own content hash (tool/windows/guest_worker.py)
# output:
#   return: None; raises GuestError after the last failed attempt, with the
#     guest path in the message whatever the last error was
# sideEffects: [creates or truncates and rewrites the guest file]
# postconditions:
#   - the file holds exactly blob: every attempt is verified by reading the
#     guest copy back and comparing sha256, so a chunk lost to a transient
#     miss is caught instead of shipping a silent corrupt file
#   - no agent handle is left open: every handle guest-file-open returned is
#     closed before the attempt is retried or the error is raised, and a close
#     that fails is retried and then reported rather than dropped
#   - before every retry attempt (never the first) reclaim_handles() closes
#     handles lost to an unanswered open or a failed close, which would keep
#     the file locked; what it closed is named in the final error
# rationale: a one-shot guest-file-write missed by the agent may have taken
#   effect with only its answer lost, so the transport raises instead of
#   repeating the chunk; the whole write restarts from guest-file-open "w"
#   (truncating), which cannot duplicate a chunk, and the sha256 read-back
#   proves the result. The agent keeps the guest file locked while its handle
#   is open, so a close lost to a host timeout leaves the file undeletable in
#   the guest long after the push has failed; a close error must also not
#   replace the write error that explains the failure. The write handle is
#   closed before the read-back so the verify is not refused as busy.
# tags: [io]
# usedBy: [guest_ps, guest_push, guest_launch]
def guest_write(path, blob, retries=3, verify=True):
    """Write bytes to a guest file in 64 KB base64 pieces (parent must exist)."""
    last = None
    reclaimed = []
    for n in range(retries):
        if n:   # a failed attempt may have leaked a handle that locks the file
            reclaimed += _reclaim_quietly()
        handle = None
        attempt = None
        try:
            handle = _open_handle(path, "w")
            for off in range(0, len(blob), CHUNK):
                agent({"execute": "guest-file-write", "arguments": {
                    "handle": handle,
                    "buf-b64": base64.b64encode(
                        blob[off:off + CHUNK]).decode()}})
            failure = _close_handle(handle)
            handle = None
            if failure is not None:
                attempt = failure
            elif verify and hashlib.sha256(guest_read(path)).hexdigest() != \
                    hashlib.sha256(blob).hexdigest():
                attempt = GuestError(
                    f"write {path}: guest copy differs from what was sent")
        except Exception as exc:   # GuestError and host timeout alike
            attempt = exc
        finally:
            # START_GUEST_WRITE_CLOSE
            if handle is not None:
                failure = _close_handle(handle)
                if failure is not None and attempt is None:
                    attempt = failure   # the first error stays; see rationale
            # END_GUEST_WRITE_CLOSE
        if attempt is None:
            return
        last = attempt
        time.sleep(2)
    note = f" (reclaimed handles: {reclaimed})" if reclaimed else ""
    raise GuestError(f"write {path}: {last}{note}")
# END_GUEST_WRITE


# START_GUEST_READ
# purpose: Read a whole guest file, looping until the agent reports eof.
# input:
#   path: str - guest path of an existing file
#   retries: int - attempts before giving up
# output:
#   return: bytes - the complete file content
# sideEffects: none (opens and closes a read handle)
# postconditions:
#   - a read interrupted by a transient miss restarts from a fresh handle
#     (position 0), never resumed: a repeated guest-file-read would skip the
#     chunk the agent already consumed, so chunks are never re-sent either
#   - no agent handle is left open: every handle guest-file-open returned is
#     closed even on read/timeout failure, retried on close failure, and a close
#     failure is reported with the path rather than silently leaking the lock
# tags: [io]
# usedBy: [guest_ps, guest_launch]
def guest_read(path, retries=3):
    """Whole guest file as bytes, read until the agent says eof."""
    last = None
    reclaimed = []
    for n in range(retries):
        if n:   # a failed attempt may have leaked a handle that locks the file
            reclaimed += _reclaim_quietly()
        handle = _open_handle(path, "r")
        parts = []
        error = None
        try:
            while True:
                data = agent({"execute": "guest-file-read",
                              "arguments": {"handle": handle, "count": CHUNK}})
                parts.append(base64.b64decode(data.get("buf-b64", "")))
                if data.get("eof"):
                    break
        except Exception as exc:   # GuestError and host timeout alike
            error = exc
        finally:
            # START_GUEST_READ_CLOSE
            failure = _close_handle(handle)
            if failure is not None and error is None:
                error = failure
            # END_GUEST_READ_CLOSE
        if error is None:
            return b"".join(parts)
        last = error
        time.sleep(2)
    note = f" (reclaimed handles: {reclaimed})" if reclaimed else ""
    raise GuestError(f"read {path}: {last}{note}")
# END_GUEST_READ


# qemu-ga passes the guest's own Windows message: the stand guest is Russian
# (ERROR_FILE_NOT_FOUND / ERROR_PATH_NOT_FOUND read "Не удается найти ...").
MISSING_MARKS = ("cannot find", "no such file", "not found", "does not exist",
                 "не удается найти", "не удаётся найти")


# CONTRACT: path -> the file's bytes, or None when the guest has no such file;
#   any other failure raises GuestError. One open, no retry and no sleep: for a
#   caller that polls for a file to appear (a missing file is its normal case,
#   so it is not a lost open and does not arm reclaim_handles).
def guest_read_once(path):
    global _max_handle, _open_lost
    try:
        handle = agent({"execute": "guest-file-open",
                        "arguments": {"path": path, "mode": "r"}})
    except GuestError as exc:
        if any(m in str(exc).lower() for m in MISSING_MARKS):
            return None
        _open_lost = True
        raise
    except Exception:
        _open_lost = True
        raise
    if isinstance(handle, int) and (_max_handle is None or handle > _max_handle):
        _max_handle = handle
    parts, error = [], None
    try:
        while True:
            data = agent({"execute": "guest-file-read",
                          "arguments": {"handle": handle, "count": CHUNK}})
            parts.append(base64.b64decode(data.get("buf-b64", "")))
            if data.get("eof"):
                break
    except Exception as exc:
        error = exc
    failure = _close_handle(handle)
    if error is not None or failure is not None:
        raise GuestError(f"read {path}: {error or failure}")
    return b"".join(parts)


# sleeps between the first status checks of _exec: a short command is seen
# within tens of ms, a long one settles at 1 s per check
_EXEC_BACKOFF = (0.05, 0.1, 0.2, 0.4)


# CONTRACT: deadline -> host-side timeout for one status poll: the default,
#   cut to the time left, never below 1 s (a poll never outlives its caller)
def _poll_timeout(deadline, default=120):
    return max(1, min(default, int(deadline - time.time())))


# CONTRACT: callable, deadline -> kwargs that make a status poll respect the
#   caller deadline; only for the real transport, an injected agent function
#   (tests, other transports) keeps its own signature
def _poll_kwargs(call, deadline):
    if call is not _REAL_AGENT:
        return {}
    return {"timeout": _poll_timeout(deadline), "deadline": deadline}


# CONTRACT: agent(guest-exec) -> poll guest-exec-status -> exitcode | GuestError
def _exec(path, args, timeout):
    """guest-exec and wait; returns the exit code (output is not captured)."""
    pid = agent({"execute": "guest-exec",
                 "arguments": {"path": path, "arg": args}})["pid"]
    deadline = time.time() + timeout
    n = 0
    while time.time() < deadline:
        res = agent({"execute": "guest-exec-status",
                     "arguments": {"pid": pid}},
                    **_poll_kwargs(agent, deadline))
        if res.get("exited"):
            return res.get("exitcode")
        time.sleep(_EXEC_BACKOFF[n] if n < len(_EXEC_BACKOFF) else 1)
        n += 1
    raise GuestError(f"guest process {pid} did not finish in {timeout}s")


# CONTRACT: PowerShell text -> base64 of UTF-16LE (the -EncodedCommand form)
def encode_ps(script):
    return base64.b64encode(script.encode("utf-16-le")).decode()


# CONTRACT: PowerShell text + flags -> guest-exec payload with -EncodedCommand
def encoded_ps_payload(script, powershell, bypass=True, capture=True):
    args = ["-NoProfile", "-NonInteractive"]
    if bypass:
        args += ["-ExecutionPolicy", "Bypass"]
    args += ["-EncodedCommand", encode_ps(script)]
    payload_args = {"path": powershell, "arg": args}
    if capture:
        payload_args["capture-output"] = True
    return {"execute": "guest-exec", "arguments": payload_args}


# CONTRACT: PowerShell text -> guest-exec -EncodedCommand -> poll status ->
#   (exit code, stdout text); `error(msg)` is raised on a timeout
def run_encoded_ps(script, powershell, timeout, poll=1, bypass=True,
                   capture=True, agent_fn=None, error=GuestError,
                   timeout_msg=None):
    call = agent_fn or agent
    extra = lambda d: _poll_kwargs(call, d)  # noqa: E731
    pid = call(encoded_ps_payload(script, powershell, bypass, capture))["pid"]
    deadline = time.time() + timeout
    while time.time() < deadline:
        res = call({"execute": "guest-exec-status",
                    "arguments": {"pid": pid}}, **extra(deadline))
        if res.get("exited"):
            out = decode_guest_bytes(base64.b64decode(res.get("out-data", "")))
            return res.get("exitcode", -1), out
        time.sleep(poll)
    raise error(timeout_msg or
                f"guest process {pid} did not finish in {timeout}s")


# CONTRACT: dir -> _exec(cmd cd) -> True when the directory exists in the guest
def _guest_dir_exists(d):
    return _exec("C:\\Windows\\System32\\cmd.exe", ["/c", f"cd /d {d}"], 60) == 0


# directories already created successfully by this process (never a failure)
_MKDIRS_DONE = set()


# START_GUEST_MKDIRS
# purpose: Create guest directories; a directory that exists afterwards is
#   success whatever mkdir said. A directory created once by this process is
#   not asked for again (a failure is never remembered).
# rationale: two guest commands at once both see the directory missing and one
#   mkdir then fails with "already exists", although the directory is there
#   and the action is done; a FAIL for that is false, so the outcome is
#   judged by the directory, not by the exit code.
# tags: [io]
def guest_mkdirs(*dirs):
    """Create guest directories (no quotes: paths must not contain spaces)."""
    for d in dirs:
        if any(c in d for c in " '\""):
            raise GuestError(f"guest_mkdirs: unsupported path {d!r}")
        if d in _MKDIRS_DONE:
            continue
        rc = _exec("C:\\Windows\\System32\\cmd.exe",
                   ["/c", f"if not exist {d}\\nul mkdir {d}"], 60)
        if rc != 0 and not _guest_dir_exists(d):
            raise GuestError(f"mkdir {d} failed with code {rc}")
        _MKDIRS_DONE.add(d)
# END_GUEST_MKDIRS


# Retrying wrapper for schtasks inside guest scripts: a concurrent task
# create/run can fail once although the next call succeeds; SUCCESS in the
# output counts as success whatever the exit code says.
# The user session is the SessionId of the explorer.exe process running in a
# session above 0 (the lowest one if several); $null when there is none. The
# console session id changes with every logoff/logon, so it is never a literal.
USER_SESSION_FN = r"""
function Get-UserSessionId {
  $ids = @(Get-Process -Name explorer -ErrorAction SilentlyContinue |
    Where-Object { $_.SessionId -gt 0 } | ForEach-Object { [int]$_.SessionId } |
    Sort-Object)
  if ($ids.Count -gt 0) { return $ids[0] }
  return $null
}
"""

# The report line naming the user session, for a script that already defines Rep:
# `usersession=<id>`, empty when no explorer.exe runs in any user session.
USER_SESSION_REP_PS = USER_SESSION_FN + "\nRep ('usersession=' + (Get-UserSessionId))\n"


# CONTRACT: (session id the script or process ran in, user session id or None) -> bool
# purpose: Did a session script (or the process it started) run in the user session? It must be a
#   session above 0 (0 is the services session with an empty desktop) and, when the guest named its user
#   session, that very one. The id is never compared to a literal: it changes with every logoff/logon.
def in_user_session(sess, user_sess=None):
    sess = "" if sess is None else str(sess).strip()
    if not sess.isdigit() or int(sess) == 0:
        return False
    user_sess = "" if user_sess is None else str(user_sess).strip()
    return user_sess == "" or user_sess == sess


# CONTRACT: report lines -> value of the first `key=` line, None when absent
def report_value(lines, key):
    for ln in lines:
        ln = ln.strip()
        if ln.startswith(key + "="):
            return ln[len(key) + 1:]
    return None


SCHTASKS_HELPER = r"""
function Invoke-Sch {
  $text = ''
  foreach ($try in 1..3) {
    $text = (& schtasks @args 2>&1 | Out-String)
    if ($LASTEXITCODE -eq 0 -or $text -match 'SUCCESS') { $script:schOk = $true; return $text }
    Start-Sleep -Seconds 2
  }
  $script:schOk = $false
  return $text
}
""" + USER_SESSION_FN + r"""
# The owner of the user session is the account whose explorer.exe runs there,
# fully qualified (DOMAIN\user). A bare name can resolve to a different, local
# account whose Interactive-only task never starts. Empty if nobody is there.
function Get-SessionUser {
  $id = Get-UserSessionId
  if ($null -eq $id) { return '' }
  $p = Get-Process -Name explorer -IncludeUserName -ErrorAction SilentlyContinue |
    Where-Object { $_.SessionId -eq $id } | Select-Object -First 1
  if ($p -and $p.UserName) { return [string]$p.UserName }
  return ''
}
"""

NO_SESSION1_USER = "no interactive user (no explorer.exe in any user session)"
# Fragment for START scripts: derive $ru, exit 7 when the user session has no user.
SESSION1_RU = r"""
$ru = Get-SessionUser
if (-not $ru) { Write-Output 'NO_SESSION1_USER'; exit 7 }
"""


_seq = [0]
FREE_WAIT = 60   # seconds to wait for a busy output file


# CONTRACT: path -> guest_read, retried while the file is held -> bytes | GuestError
def _read_when_free(path, wait=None):
    """guest_read that waits (bounded) for another process to release the file.

    The redirect target can still be held for a moment after cmd exits (a child
    that inherited it, a scanner); the error then names the file, how long we
    waited and the last error text so the holder can be looked for.
    """
    limit = FREE_WAIT if wait is None else wait
    start = time.time()
    while True:
        try:
            return guest_read(path)
        except GuestError as exc:
            waited = time.time() - start
            if waited >= limit:
                raise GuestError(
                    f"{path} stayed busy for {int(waited)}s (something in the "
                    f"guest still holds the output file open): {exc}")
            time.sleep(2)


def _wrapper_script(stem):
    """PowerShell that runs <stem>.ps1, waits for all its descendants, then
    writes <stem>.done and exits with the script's exit code."""
    return (
        "function Get-Desc($p, $t) { Get-CimInstance Win32_Process -Filter "
        "\"ParentProcessId=$p\" | Where-Object { $_.CreationDate -ge $t } | "
        "ForEach-Object { $_.ProcessId; "
        "Get-Desc $_.ProcessId $_.CreationDate } }\n"
        "$rc = 0\n"
        "$me = (Get-CimInstance Win32_Process -Filter \"ProcessId=$PID\").CreationDate\n"
        f"try {{ & '{stem}.ps1'; "
        "if ($LASTEXITCODE) { $rc = $LASTEXITCODE } elseif (-not $?) { $rc = 1 } }\n"
        "catch { Write-Output $_; $rc = 1 }\n"
        "do { $d = @(Get-Desc $PID $me); foreach ($i in $d) "
        "{ Wait-Process -Id $i -ErrorAction SilentlyContinue } } "
        "while ($d.Count -gt 0)\n"
        f"New-Item -ItemType File -Force -Path '{stem}.done' | Out-Null\n"
        "exit $rc\n")


# CONTRACT: stem, seconds -> polls <stem>.done; returns when present or time is up
def _wait_tree_done(stem, budget):
    """Wait for the marker the wrapper writes once the process tree is done.

    Bounded by the caller's timeout, not FREE_WAIT: a build runs for minutes.
    The probe's exit code alone is not trusted: a hiccuping agent has answered
    a still-running tree with exited/exitcode 0 (the 29.11 build stage saw
    `if exist` return 0 about 80 s before .done existed), so a zero probe is
    confirmed by opening the marker as a file — a missing file cannot open.
    If the marker never shows, fall through; the read wait then reports a
    truly stuck file as before.
    """
    start = time.time()
    while time.time() - start < budget:
        rc = _exec("C:\\Windows\\System32\\cmd.exe",
                   ["/c", f"if exist {stem}.done (exit 0) else (exit 1)"], 60)
        if rc == 0:
            try:
                guest_read(stem + ".done")
                return
            except GuestError:
                pass   # the marker is not there; the exit code lied
        time.sleep(2)


PARTIAL_TAIL = 64 * 1024   # bytes of a timed-out script's output kept


# CONTRACT: timeout GuestError + guest .out path -> GuestError whose message
#   and .partial hold the decoded last PARTIAL_TAIL bytes the script printed
def _with_partial(exc, out_path):
    try:
        raw = _read_when_free(out_path, wait=4)[-PARTIAL_TAIL:]
        partial = decode_guest_bytes(raw)
    except GuestError as read_exc:
        partial = ""
        note = f" (partial output unreadable: {read_exc})"
    else:
        note = ""
    err = GuestError(f"{exc}{note}\n--- partial output (last "
                     f"{PARTIAL_TAIL} bytes) ---\n{partial}")
    err.partial = partial
    return err


# START_GUEST_PS
# purpose: Run a PowerShell script (text) in the guest and return its whole
#   output, bypassing the agent's quote stripping and output truncation.
# context: runs as the agent's account (session 0, not interactive); user-session
#   work goes through a scheduled task, see guest_launch.py.
# input:
#   script: str - PowerShell source, any characters
#   timeout: int - seconds to wait for the script to finish
# output:
#   return: (exitcode: int, text: str) - stdout and stderr merged, untruncated
# sideEffects:
#   - writes <scratch>\run<pid>_<n>_<token>.ps1 and .out in the guest, deletes both
#   - whatever the script itself does
# preconditions:
#   - the scratch directory path has no spaces (guest_mkdirs limitation)
# tags: [io]
# usedBy: [guest_push, guest_launch, guest_crashes, guest_deps]
def guest_ps(script, timeout=1800):
    """Run a PowerShell script (text) in the guest as the agent's account.

    The script goes to a file and runs with -File; stdout and stderr are
    redirected to a guest file and read back whole. Returns (exitcode, text).
    """
    # START_GUEST_PS_STAGE
    tmp = guest_tmp()
    guest_mkdirs(tmp)
    _seq[0] += 1
    # Unique per call and per process: pid plus counter alone repeats after a
    # host pid is reused, and a leftover file of an earlier run (a lost handle
    # close, a failed del) is then the very file this call opens.
    stem = f"{tmp}\\run{os.getpid()}_{_seq[0]}_{uuid.uuid4().hex[:8]}"
    # BOM so PowerShell 5.1 reads non-ASCII text as UTF-8.
    guest_write(stem + ".ps1", b"\xef\xbb\xbf" + script.encode("utf-8"))
    guest_write(stem + ".w.ps1",
                b"\xef\xbb\xbf" + _wrapper_script(stem).encode("utf-8"))
    # END_GUEST_PS_STAGE
    # START_GUEST_PS_RUN
    began = time.time()
    try:
        rc = _exec("C:\\Windows\\System32\\cmd.exe",
                   ["/c", "powershell -NoProfile -NonInteractive "
                          "-ExecutionPolicy Bypass -File "
                          f"{stem}.w.ps1 > {stem}.out 2>&1"], timeout)
    except GuestError as exc:
        raise _with_partial(exc, stem + ".out") from None
    # END_GUEST_PS_RUN
    try:
        # The wrapper exited; descendants that inherited the redirected
        # stdout may still run (a build), so wait for the tree-done marker
        # within the caller's own timeout before the brief close-race wait.
        _wait_tree_done(stem, timeout - (time.time() - began))
        text = decode_guest_bytes(_read_when_free(stem + ".out"))
    finally:
        # START_GUEST_PS_CLEANUP
        for ext, files in ((".ps1", f"{stem}.ps1 {stem}.w.ps1 {stem}.done"),
                           (".out", f"{stem}.out")):
            try:
                _exec("C:\\Windows\\System32\\cmd.exe",
                      ["/c", f"del {files}"], 30)
            except GuestError:
                pass   # a failed del must not hide the real result or error
    # END_GUEST_PS_CLEANUP
    return rc, text
# END_GUEST_PS


# START_SESSION1_TEMP
# purpose: Owner order 05.12: nothing of a build or scenario run goes to C:
# (the interactive user's profile volume C:\\ProfileDisk is small). Add-Type
# compiles into $env:TEMP, so every session-1 script sets TEMP and TMP to
# SESSION1_TEMP as its very first line, and the agent side (SYSTEM, session 0)
# creates the directory and lets BUILTIN\\Users (the same SID the scratch
# directory grant uses, whatever the run-as account is) write it.
SESSION1_TEMP = "E:\\bc-guest\\usertemp"
SESSION1_TEMP_PS = ("$env:TEMP = '" + SESSION1_TEMP + "'; "
                    "$env:TMP = '" + SESSION1_TEMP + "'")
# The grant is applied only when the directory does not already carry it: an inheritable grant makes icacls
# rewrite the ACL of every file below, and this directory collects the compile output of every run, so the
# same grant repeated at each START cost time that grew with the run (read check: constant).
SESSION1_TEMP_PREP = (
    "New-Item -ItemType Directory -Force -Path '" + SESSION1_TEMP +
    "' | Out-Null\n"
    "$s1granted = $false\n"
    "try { $s1granted = [bool](@((Get-Acl -LiteralPath '" + SESSION1_TEMP + "').Access | "
    "Where-Object { $_.AccessControlType -eq 'Allow' -and ([int]$_.FileSystemRights -band 0x1301BF) -eq 0x1301BF "
    "-and ([int]$_.InheritanceFlags -band 3) -eq 3 -and "
    "$_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-32-545' }).Count) } "
    "catch { }\n"
    "if (-not $s1granted) { $null = icacls '" + SESSION1_TEMP + "' /grant '*S-1-5-32-545:(OI)(CI)M' }")
# END_SESSION1_TEMP


# START_REP_PS
# purpose: The one PowerShell `Rep` function every session-1 guest script
#   (guest_launch, guest_input, guest_reset_app) uses to append a report line.
#   The host reads report.txt while it grows and can hold it open, so a write
#   is retried; a line that still cannot be written is counted, and the count
#   is written as `REP-DROPPED n=<count>` in front of the next line that does
#   get written, so a loss is never silent. check_no_drops/report_drops are
#   the host side.
REP_PS = r"""function Rep($s) {
  $pre = ''
  if ($script:repDropped -gt 0) { $pre = 'REP-DROPPED n=' + $script:repDropped + "`r`n" }
  foreach ($try in 1..30) {
    try { [IO.File]::AppendAllText($rf, $pre + ([string]$s) + "`r`n", [Text.Encoding]::UTF8); $script:repDropped = 0; return }
    catch { Start-Sleep -Milliseconds 100 }
  }
  $script:repDropped = [int]$script:repDropped + 1
}"""


# CONTRACT: report text -> total number of report lines the guest dropped
def report_drops(report):
    total = 0
    for ln in report.splitlines():
        m = re.match(r"\s*REP-DROPPED n=(\d+)\s*$", ln)
        if m:
            total += int(m.group(1))
    return total


# CONTRACT: report text -> None, or GuestError when the guest dropped lines
def check_no_drops(report):
    n = report_drops(report)
    if n:
        raise GuestError(f"session-1 report lost {n} line(s) (REP-DROPPED); "
                         "the verdict would rest on an incomplete report")
# END_REP_PS


# CONTRACT: str -> single-quoted PowerShell literal -> script text
def ps_quote(s):
    """Single-quoted PowerShell literal."""
    return "'" + s.replace("'", "''") + "'"


# CONTRACT: (ok, name, text) -> print verdict line -> exit 0|1
def finish(ok, name, text):
    """Print the one-line verdict and exit 0/1."""
    line = exec_line()
    if line:   # stderr: the harness logs it per tool call
        print(line, file=sys.stderr, flush=True)
    print(("OK " if ok else "FAIL ") + f"{name}: {text}")
    sys.exit(0 if ok else 1)


# START_RUN
# purpose: Run a command's main() and turn expected errors into the one-line
#   FAIL verdict instead of a traceback.
# input:
#   name: str - command name for the verdict line
#   main: callable returning (ok: bool, text: str)
# output:
#   return: never returns; exits through finish()
# sideEffects: [prints the verdict line, exits the process]
# tags: [io]
# usedBy: [guest_push, guest_launch, guest_crashes, guest_deps]
def run(name, main):
    """Run main() -> (ok, text); turn expected errors into a FAIL line."""
    try:
        ok, text = main()
    except GuestError as exc:
        finish(False, name, str(exc))
    except subprocess.TimeoutExpired as exc:
        finish(False, name, f"host command timed out: {exc.cmd[-1][:60]}")
    finish(ok, name, text)
# END_RUN
