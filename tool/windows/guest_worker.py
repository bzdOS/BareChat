#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_WORKER_MODULE
# MODULE: guest_worker.py
# purpose: One long-lived PowerShell worker in the guest per scenario run, so
#   the short guest scripts of every input call and UI Automation read (the
#   START that makes the session-1 task and the SCRUB that deletes it) do not
#   each pay guest_ps's cost: two script files written and read back, a
#   cmd.exe plus a powershell.exe process, a CIM process-tree walk, a done
#   marker poll and two del calls (about 25 agent round trips, ~1.5 s).
# transport: the same qemu-ga file handles as guest_ps; no port, no tunnel.
#   Everything lives flat in guest_tmp() (E:\bc-guest\tmp, never C:):
#     bcw-<run>.ps1        the worker's own script (written when it is started)
#     bcw-<run>.hb         heartbeat: "<token> <pid> <tick> <state>" (state
#                          idle | busy:<id> | stopped), rewritten about 1/s
#     bcw-<run>.stop       the host asks the worker to end
#     bcw-<run>-<id>-L<limit>.req   one request: the script text, a newline,
#                          then "#BC-END <sha256 of the text>" (a half-written
#                          file has no complete end line and is not run; a
#                          corrupt one is answered, loudly, not run)
#     bcw-<run>-<id>.rep   the answer: the output text, then a last line
#                          "BC-RC <exit code>" (written as .tmp, then renamed)
# rules:
#   - a request runs in a fresh in-process runspace (a time limit of its own,
#     taken from the file name); `exit N` in a script becomes "set the exit
#     code N and return" (_rewrite_exit), the only change made to the script
#   - a worker that is not there at the first request of a run is STARTED
#     (that is the one start per run); a worker that was there and stopped
#     answering is a FAIL naming the heartbeat, never a quiet fall back to
#     guest_ps. A worker that ended on its own (heartbeat state "stopped",
#     idle time-out) is started again.
#   - the worker is used only when BC_GUEST_WORKER_RUN names the run (the
#     scenario sets it); without it callers use guest_ps as before.
# END_GUEST_WORKER_MODULE
import hashlib
import os
import re
import sys
import time
import uuid

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

RUN_ENV = "BC_GUEST_WORKER_RUN"
POWERSHELL = "C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe"
IDLE_SECONDS = 300      # the worker ends itself after this long without a request
POLL = 0.1              # seconds between looks for the answer
CHECK_EVERY = 2.0       # seconds without an answer before the heartbeat is looked at
IDLE_STRIKES = 3        # heartbeat checks that find an idle worker not answering
START_WAIT = 40         # seconds for a started worker to show its heartbeat
END_MARK = "\n#BC-END "

WORKER_PS = r'''param([string]$Dir, [string]$Run, [string]$Token, [int]$IdleSec)
$ErrorActionPreference = 'Continue'
$hb = "$Dir\bcw-$Run.hb"
$stop = "$Dir\bcw-$Run.stop"
$script:tick = 0
function Beat($state) {
  $script:tick++
  try { [IO.File]::WriteAllText($hb, "$Token $PID $($script:tick) $state", [Text.Encoding]::ASCII) } catch { }
}
# one worker per run: the lock is held for the life of the process
try { $lock = [IO.File]::Open("$Dir\bcw-$Run.lock", 'OpenOrCreate', 'ReadWrite', 'None') } catch { exit 3 }
Remove-Item -LiteralPath $stop -Force -ErrorAction SilentlyContinue
function Sha($s) {
  $h = [Security.Cryptography.SHA256]::Create()
  return ([BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($s))).Replace('-', '')).ToLower()
}
function Reply($id, $text, $rc) {
  $tmp = "$Dir\bcw-$Run-$id.tmp"
  [IO.File]::WriteAllText($tmp, $text + "`r`nBC-RC " + $rc + "`r`n", (New-Object Text.UTF8Encoding($true)))
  Move-Item -LiteralPath $tmp -Destination "$Dir\bcw-$Run-$id.rep" -Force
}
function Invoke-Request($id, $body, $limit) {
  $rc = 0
  $text = ''
  $ps = [powershell]::Create()
  try {
    [void]$ps.AddScript($body)
    $ar = $ps.BeginInvoke()
    if (-not $ar.AsyncWaitHandle.WaitOne($limit * 1000)) {
      $ps.Stop()
      $rc = 124
      $text = "BC-WORKER request $id did not finish in ${limit}s"
    } else {
      try {
        $res = $ps.EndInvoke($ar)
        $text = (($res | Out-String -Width 4096) + (@($ps.Streams.Error) + @($ps.Streams.Warning) | ForEach-Object { [string]$_ } | Out-String -Width 4096))
        $v = $ps.Runspace.SessionStateProxy.GetVariable('BCRC')
        if ($null -ne $v) { $rc = [int]$v }
      } catch {
        $rc = 1
        $text = "BC-WORKER script raised: " + $_.Exception.Message
      }
    }
  } finally { $ps.Dispose() }
  Reply $id $text $rc
}
$last = Get-Date
$n = 0
Beat 'idle'
try {
  while ($true) {
    if (Test-Path -LiteralPath $stop) { break }
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Filter "bcw-$Run-*.req" -ErrorAction SilentlyContinue)) {
      if ($f.Name -notmatch "^bcw-$([regex]::Escape($Run))-(.+)-L(\d+)\.req$") { continue }
      $id = $Matches[1]; $limit = [int]$Matches[2]
      if (((Get-Date) - $f.LastWriteTime).TotalSeconds -gt ($limit + 30)) {
        Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue; continue
      }
      try { $raw = [IO.File]::ReadAllBytes($f.FullName) } catch { continue }
      $txt = [Text.Encoding]::UTF8.GetString($raw)
      $i = $txt.LastIndexOf("`n#BC-END ")
      if ($i -lt 0) { continue }
      $sha = $txt.Substring($i + 9).Trim()
      if ($sha.Length -lt 64) { continue }
      $body = $txt.Substring(0, $i)
      Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
      Beat "busy:$id"
      if ((Sha $body) -ne $sha) { Reply $id 'BC-WORKER request corrupted in transit' 253 }
      else { Invoke-Request $id $body $limit }
      $last = Get-Date
      Beat 'idle'
    }
    if (((Get-Date) - $last).TotalSeconds -gt $IdleSec) { break }
    Start-Sleep -Milliseconds 100
    $n++
    if ($n % 10 -eq 0) { Beat 'idle' }
    if ($n % 600 -eq 0) {
      foreach ($o in @(Get-ChildItem -LiteralPath $Dir -Filter "bcw-$Run-*" -ErrorAction SilentlyContinue)) {
        if (((Get-Date) - $o.LastWriteTime).TotalMinutes -gt 10) { Remove-Item -LiteralPath $o.FullName -Force -ErrorAction SilentlyContinue }
      }
    }
  }
} finally {
  $lock.Close()
  foreach ($o in @(Get-ChildItem -LiteralPath $Dir -Filter "bcw-$Run*" -ErrorAction SilentlyContinue)) {
    if ($o.Name -ne "bcw-$Run.hb") { Remove-Item -LiteralPath $o.FullName -Force -ErrorAction SilentlyContinue }
  }
  Beat 'stopped'
}
'''
VERSION = hashlib.sha256(WORKER_PS.encode()).hexdigest()[:8]


# CONTRACT: -> the run name from the environment, "" when the worker is off
def run_name(environ=None):
    name = (os.environ if environ is None else environ).get(RUN_ENV, "")
    if name and not re.fullmatch(r"[A-Za-z0-9_.-]{1,60}", name):
        raise G.GuestError(f"{RUN_ENV}={name!r}: letters, digits, _ . - only")
    return name


def enabled(environ=None):
    return bool(run_name(environ))


# CONTRACT: script text -> the same text with every `exit N` turned into
#   "$global:BCRC = N; return" (what the worker reads back as the exit code).
#   Only a top-level `exit` is meant; none of the worker's scripts has one in
#   a function.
def rewrite_exit(script):
    return re.sub(r"\bexit\s+(\d+)\b", r"$global:BCRC = \1; return", script)


# CONTRACT: script text, id, limit seconds -> (guest file name, bytes) of a request
def request_blob(script, limit):
    body = rewrite_exit(script)
    sha = hashlib.sha256(body.encode("utf-8")).hexdigest()
    return (body + END_MARK + sha).encode("utf-8")


# CONTRACT: heartbeat text -> (token, pid, tick:int, state) or None
def parse_hb(text):
    parts = text.strip().split(" ", 3)
    if len(parts) < 4 or not parts[2].isdigit():
        return None
    return parts[0], parts[1], int(parts[2]), parts[3].strip()


# CONTRACT: answer text -> (rc, output text) or None while the BC-RC line is missing
def parse_reply(text):
    lines = text.rstrip("\r\n").split("\n")
    m = re.fullmatch(r"BC-RC (-?\d+)\r?", lines[-1]) if lines else None
    if not m:
        return None
    return int(m.group(1)), "\n".join(lines[:-1]).rstrip("\r") + ("\n" if len(lines) > 1 else "")


def _path(run, suffix):
    return f"{G.guest_tmp()}\\bcw-{run}{suffix}"


def _read_hb(run):
    try:
        raw = G.guest_read_once(_path(run, ".hb"))
    except G.GuestError:
        return "unreadable"   # the worker is rewriting it just now: look again later
    if raw is None:
        return None
    return parse_hb(raw.decode("ascii", "replace"))


# START_START_WORKER
# purpose: Start the run's worker (guest-exec, not waited for) and wait for
#   its heartbeat to carry this start's token.
# sideEffects: [writes bcw-<run>.ps1, starts powershell.exe in the guest]
# tags: [io]
def _start_worker(run):
    token = uuid.uuid4().hex[:8]
    script = _path(run, ".ps1")
    G.guest_write(script, b"\xef\xbb\xbf" + WORKER_PS.encode("utf-8"))
    G.agent({"execute": "guest-exec", "arguments": {
        "path": POWERSHELL,
        "arg": ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
                "-File", script, "-Dir", G.guest_tmp(), "-Run", run,
                "-Token", token, "-IdleSec", str(IDLE_SECONDS)]}})
    end = time.time() + START_WAIT
    while time.time() < end:
        hb = _read_hb(run)
        if isinstance(hb, tuple) and hb[0] == token:
            return
        time.sleep(0.3)
    raise G.GuestError(f"guest worker {run} did not start in {START_WAIT}s "
                       f"(no heartbeat with token {token})")
# END_START_WORKER


# START_WORKER_PS
# purpose: guest_ps for a short script, through the run's worker: (rc, text)
#   the way guest_ps gives them, `exit N` included.
# input: script - PowerShell text; timeout - seconds for the whole request
# output: (exit code, output text)
# failure: GuestError "guest worker ..." naming what was seen: the worker died
#   (heartbeat frozen), is idle but does not answer, did not start, the
#   request was corrupted in transit, or the request did not finish in time.
# tags: [io]
def worker_ps(script, timeout=90, run=None):
    run = run or run_name()
    if not run:
        raise G.GuestError(f"guest worker is off: {RUN_ENV} is not set")
    G.guest_mkdirs(G.guest_tmp())
    rid = uuid.uuid4().hex[:10]
    stem = f"{G.guest_tmp()}\\bcw-{run}-{rid}"
    # the worker's own limit is a little under the host's, so a script that
    # hangs is answered by the worker (rc 124) before the host gives up
    limit = max(int(timeout) - 10, 5)
    G.guest_write(f"{stem}-L{limit}.req", request_blob(script, limit),
                  verify=False)
    deadline = time.time() + timeout
    next_check = time.time() + CHECK_EVERY
    seen = None          # the last heartbeat sample, (tick, state)
    strikes = 0
    started = False
    last_err = ""
    while time.time() < deadline:
        try:
            raw = G.guest_read_once(stem + ".rep")
        except G.GuestError as exc:
            raw, last_err = None, str(exc)[-200:]
        if raw is not None:
            got = parse_reply(raw.decode("utf-8-sig", "replace"))
            if got is not None:
                rc, text = got
                if rc == 253 and text.startswith("BC-WORKER"):
                    raise G.GuestError(text.strip())
                return rc, text
        if time.time() >= next_check:
            next_check = time.time() + CHECK_EVERY
            hb = _read_hb(run)
            if hb is None or (isinstance(hb, tuple) and hb[3] == "stopped"):
                if started:
                    raise G.GuestError(f"guest worker {run} started but its "
                                       f"heartbeat is {'missing' if hb is None else 'stopped'}")
                _start_worker(run)   # none this run, or it ended on its idle time-out
                started = True
                seen, strikes = None, 0
            elif isinstance(hb, tuple):
                tick, state = hb[2], hb[3]
                if state.startswith("busy:"):
                    strikes = 0   # working; the request time limit is the guard
                elif seen is not None and seen[0] == tick:
                    raise G.GuestError(
                        f"guest worker {run} died: heartbeat frozen at tick "
                        f"{tick} ({state}); request {rid} unanswered")
                else:
                    strikes += 1
                    if strikes >= IDLE_STRIKES:
                        raise G.GuestError(
                            f"guest worker {run} is idle (tick {tick}) but "
                            f"did not answer request {rid}")
                seen = (tick, state)
        time.sleep(POLL)
    hb = _read_hb(run)
    seen_hb = (f"heartbeat tick {hb[2]} {hb[3]}" if isinstance(hb, tuple)
               else "no readable heartbeat")
    raise G.GuestError(f"guest worker request {rid} did not finish in {timeout}s "
                       f"({seen_hb})"
                       + (f" (last read error: {last_err})" if last_err else ""))
# END_WORKER_PS


# CONTRACT: -> None; asks the run's worker to end (nothing when it is off)
def stop_worker(run=None):
    run = run or run_name()
    if run:
        G.guest_write(_path(run, ".stop"), b"stop", verify=False)


# CONTRACT: script, timeout -> (rc, text) by the worker when the run has one, else guest_ps
#   (the choice is the configuration, BC_GUEST_WORKER_RUN; a worker that fails is a GuestError)
def ps(script, timeout=90):
    if enabled():
        return worker_ps(script, timeout)
    return G.guest_ps(script, timeout=timeout)
