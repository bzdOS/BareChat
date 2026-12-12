#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_LAUNCH_MODULE
# MODULE: guest_launch.py
# purpose: Start the app in the guest's user session (explorer.exe's session), photograph its
#   window, optionally close it with WM_CLOSE, and report one line.
# intent: Session 1 is reachable only through a scheduled task for the logged-on
#   account (/IT); a process started by the agent lives in session 0 with no
#   screen. The app is single-instance, so a second launch would silently exit:
#   the command refuses, naming the PIDs, instead of reporting a fake launch.
#   Nothing in the app is clicked; closing is PostMessage WM_CLOSE to the main
#   window of the command's own PID (never Alt+F4, never a kill).
# input:
#   --exe: guest path of the exe; --frame: host .png to write; --wait seconds;
#   --close: close the window after the frame
#   --run-as or BC_GUEST_RUN_AS: DOMAIN\user logged on in the user session (explorer.exe's session) (no default)
#   BC_GUEST_DOMAIN: env, required
# output:
#   report lines on stdout; last line `OK guest_launch: pid .. hwnd .. frame ..
#   [closed .. exit code ..]` or `FAIL guest_launch: <reason>`; exit 0/1; the
#   frame png on the host (sha256 checked guest vs host)
# sideEffects:
#   - starts the app in the user session (left running unless --close)
#   - creates and deletes the scheduled task bc-guest-launch
#   - grants the Users group access to its own scratch script and report dir
#   - moves the mouse in the user session to wake a sleeping display
# usedBy: [operators, build runners]
# END_GUEST_LAUNCH_MODULE
"""Start the app in the guest's user session (explorer.exe's session), photograph its window,
optionally close it the polite way, and report one line.

  guest_launch.py --exe C:\\...\\barechat.exe --frame shot.png
                  [--wait 10] [--close] [--run-as DOMAIN\\user]

What it does, in order:
  1. Refuses (FAIL, names the PIDs) if a process with the exe's name already
     runs anywhere in the guest: the app is single-instance (a named mutex), so
     a second launch would silently exit and the "launch" would prove nothing.
  2. Creates a one-shot scheduled task for the --run-as account with /IT and
     runs it. Session 1 is only reachable this way: a process started by the
     agent runs in session 0 and has no screen, and a local account that is not
     the logged-on domain user gets a different failure.
  3. In the user session: moves the mouse (the display sleeps and gives a black
     frame), starts the exe, waits up to --wait seconds (polling; it leaves WINDOW_SETTLE s after the main window shows, or at once on an exit), reports PID, session id,
     whether it is alive and its window handle, and grabs the window rectangle
     with CopyFromScreen (retrying if the frame is all black).
  4. With --close: PostMessage WM_CLOSE (0x0010) to the main window of THAT pid
     only (never Alt+F4, never a kill), waits up to 30 s, reports the time to
     exit and the exit code. If the exit code cannot be read it says so.
  5. Copies the frame to --frame on the host and compares the sha256 the guest
     computed with the one computed here.

Without --close the app is left running; its PID is in the verdict.
Nothing in the app is clicked.

The account comes from --run-as or BC_GUEST_RUN_AS, and the libvirt domain from
BC_GUEST_DOMAIN; neither has a default.

Last line: `OK guest_launch: ...` or `FAIL guest_launch: <reason>`; exit 0/1.
"""
import argparse
import hashlib
import ntpath
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_csharp  # noqa: E402
from guest_decode import decode_guest_bytes  # noqa: E402,F401 (re-export)

NAME = "guest_launch"
TASK = "bc-guest-launch"


# CONTRACT: tag -> "" or "-<tag>" with anything outside [A-Za-z0-9_] removed
# CONTRACT: launch script text with @CSHARP@ -> the guest_csharp preamble of W_CS
def with_csharp(launch):
    return launch.replace("@CSHARP@", guest_csharp.preamble(W_CS, "W"))


def log_tag_part(tag):
    clean = "".join(c for c in str(tag or "") if c.isalnum() and c.isascii()
                    or c == "_")
    return "-" + clean if clean else ""


# CONTRACT: -> per-run scheduled task name (concurrent runs do not collide)
def task_name():
    return f"{TASK}-{os.getpid()}"
CLOSE_TIMEOUT = 30
CAPTURE_TIMEOUT = 60  # seconds the guest screen capture may take before frame_error=timeout
# Worst case of the evidence probes in LAUNCH (15 + 8 + 8 + 10 s bounds).
EVIDENCE_BUDGET = 45

W_CS = r"""
using System;
using System.Runtime.InteropServices;
public class W {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr h, uint m, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, int dx, int dy, uint d, IntPtr e);
}
"""


# Seconds the launch keeps watching the process after its main window has appeared: a Flutter window exists
# before its first frame (a frame taken at once is black) and a crash right after the window is still caught.
# Never beyond the --wait ceiling counted from the start.
WINDOW_SETTLE = 5

# Wait-Window($p, $wait, $settle) -> seconds waited: polls every 500 ms until the process has exited, or
# `settle` seconds have passed since its main window first showed, or `wait` seconds since the start.
WAIT_WINDOW_PS = r"""
function Wait-Window($p, $wait, $settle) {
  $sw = [Diagnostics.Stopwatch]::StartNew()
  $winAt = $null
  while ($true) {
    $p.Refresh()
    if ($p.HasExited) { break }
    $t = $sw.Elapsed.TotalSeconds
    if ($null -eq $winAt -and $p.MainWindowHandle -ne [IntPtr]::Zero) { $winAt = $t }
    if ($t -ge $wait -or ($null -ne $winAt -and ($t - $winAt) -ge $settle)) { break }
    Start-Sleep -Milliseconds 500
  }
  return [math]::Round($sw.Elapsed.TotalSeconds, 1)
}
"""

LAUNCH = r"""
@S1TEMP@
@WAITFN@
$ErrorActionPreference = 'Continue'
$exe = @EXE@
$wait = @WAIT@
$doClose = @CLOSE@
$out = @OUT@
New-Item -ItemType Directory -Force -Path $out | Out-Null
$rf = Join-Path $out 'report.txt'
Remove-Item $rf, (Join-Path $out 'frame.png') -Force -ErrorAction SilentlyContinue
# One line per fact, written immediately: nothing is lost if the script dies.
# Rep (shared text, guest_agent.REP_PS) retries a busy file and reports any
# line it still had to drop as a REP-DROPPED marker the host turns into a failure.
@REP@
try {
  Add-Type -AssemblyName System.Drawing
  # the C# is compiled once into a hashed dll (guest_csharp); the same block
  # runs again inside the capture job, which is a runspace of its own
  $wLoad = {
@CSHARP@
  }
  & $wLoad
  [void][W]::SetProcessDPIAware()
  function Wiggle { foreach ($i in 1..3) { [void][W]::SetCursorPos(200 + $i * 7, 200 + $i * 5); [W]::mouse_event(1, 3, 3, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 150 } }
  Rep ('whoami=' + (whoami))
  Rep ('script_session=' + (Get-Process -Id $PID).SessionId)
  # Bounded evidence probes. Every probe runs in its own job and is abandoned
  # after its bound (8 + 15 + 8 + 10 s at most, EVIDENCE_BUDGET on the host).
  # Nothing that may carry an account name or a token reaches the report: a
  # line with the test-account pattern, access_token, password or Bearer is
  # dropped and only counted.
  $script:evDropped = 0
  function Ev($s) {
    foreach ($l in ([string]$s -split "`r?`n")) {
      if ($l.Trim() -eq '') { continue }
      if ($l -match 'bc_[a-z]+_[a-z0-9]' -or $l -match 'access_token|password|Bearer') { $script:evDropped++; continue }
      Rep ('evidence: ' + $l.Substring(0, [math]::Min($l.Length, 400)))
    }
  }
  function Invoke-Bounded($sb, $sec, $argv) {
    $j = Start-Job -ScriptBlock $sb -ArgumentList (,$argv)
    if (Wait-Job $j -Timeout $sec) { $o = (Receive-Job $j -ErrorAction SilentlyContinue) -join "`n" } else { $o = 'timeout' }
    Stop-Job $j -ErrorAction SilentlyContinue
    Remove-Job $j -Force -ErrorAction SilentlyContinue
    return $o
  }
  $tailFn = 'function Tail($path, $n) { try { $fs = [IO.File]::Open($path, "Open", "Read", "ReadWrite,Delete"); $sr = New-Object IO.StreamReader($fs); $t = $sr.ReadToEnd(); $sr.Close(); (($t -split "`r?`n") | Where-Object { $_ -ne "" } | Select-Object -Last $n) -join "`n" } catch { "unreadable" } }'
  # stable names beside the launch dir (which is removed after a good launch):
  # the scenario reads them over the guest-file path as app.log
  $stdoutF = Join-Path (Split-Path $out -Parent) 'barechat-app@LOGTAG@-stdout.txt'
  $stderrF = Join-Path (Split-Path $out -Parent) 'barechat-app@LOGTAG@-stderr.txt'
  function Collect-Evidence($proc, $alive) {
    # the app's own log files: the runner's launch-stage log in TEMP plus any
    # *.log next to the exe or in a barechat folder under APPDATA/LOCALAPPDATA
    $o = Invoke-Bounded {
      param($a) Invoke-Expression $a[0]
      $c = @()
      $c += Join-Path $env:TEMP 'barechat-launch.log'
      $c += @(Get-ChildItem -LiteralPath $a[1] -Filter *.log -ErrorAction SilentlyContinue | Select-Object -First 3 | ForEach-Object { $_.FullName })
      foreach ($root in @($env:APPDATA, $env:LOCALAPPDATA)) {
        if ($root) { $c += @(Get-ChildItem -Path (Join-Path $root '*barechat*') -Filter *.log -Recurse -Depth 2 -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 3 | ForEach-Object { $_.FullName }) }
      }
      foreach ($f in ($c | Select-Object -Unique)) {
        if (Test-Path -LiteralPath $f -PathType Leaf) {
          'logfile ' + (Split-Path $f -Leaf) + ' (last 80 lines)'
          Tail $f 80
        } elseif ($f -like '*barechat-launch.log') { 'logfile barechat-launch.log missing' }
      }
    } 15 @($tailFn, (Split-Path $exe))
    Ev $o
    $o = Invoke-Bounded {
      param($a) Invoke-Expression $a[0]
      foreach ($f in @($a[1], $a[2])) {
        'stream ' + (Split-Path $f -Leaf) + ' (last 80 lines)'
        if (Test-Path -LiteralPath $f) { Tail $f 80 } else { 'missing' }
      }
    } 8 @($tailFn, $stdoutF, $stderrF)
    Ev $o
    if ($alive) {
      $o = Invoke-Bounded {
        param($a)
        $q = Get-Process -Id $a[0] -ErrorAction Stop
        $m = $q.Modules | Where-Object { $_.ModuleName -match 'd3d|dxgi|libEGL|libGLESv2|opengl|vulkan' } | ForEach-Object { 'module ' + $_.ModuleName }
        if ($m) { $m } else { 'module none matching d3d|dxgi|libEGL|libGLESv2|opengl|vulkan' }
      } 8 @($proc.Id)
      Ev $o
    }
    $o = Invoke-Bounded {
      param($a)
      Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object { 'video_adapter Name=' + $_.Name + ' DriverVersion=' + $_.DriverVersion }
    } 10 @(0)
    Ev $o
    Rep ('evidence: scrubbed_lines=' + $script:evDropped)
  }
  Wiggle
  # stdout/stderr go to files; the app is otherwise started exactly as before
@RUSTLOG@
@SEMTRACE@
  $p = Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru -RedirectStandardOutput $stdoutF -RedirectStandardError $stderrF
  $null = $p.Handle   # keep the handle open so ExitCode stays readable
  Rep ('pid=' + $p.Id)
  # poll instead of a fixed sleep: up to the same $wait ceiling, but leave WINDOW_SETTLE seconds after the main
  # window shows (or at once when the app has exited); the report line waited= tells the real time
  $waited = Wait-Window $p $wait @SETTLE@
  Rep ('waited=' + $waited)
  if ($p.HasExited) {
    Rep ('alive=0')
    Rep ('exitcode=' + $p.ExitCode)
    Collect-Evidence $p $false
  } else {
    Rep ('alive=1')
    $h = $p.MainWindowHandle
    if ($h -eq [IntPtr]::Zero) { 1..10 | ForEach-Object { if ($h -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 500; $p.Refresh(); $h = $p.MainWindowHandle } } }
    Rep ('session=' + $p.SessionId)
@USERSESSIONREP@
    Rep ('responding=' + $p.Responding)
    Rep ('hwnd=' + $h.ToInt64())
    if ($h -ne [IntPtr]::Zero) {
      $r = New-Object W+RECT
      [void][W]::GetWindowRect($h, [ref]$r)
      $w = $r.R - $r.L; $ht = $r.B - $r.T
      Rep ("rect=$($r.L),$($r.T),$($r.R),$($r.B) visible=" + [W]::IsWindowVisible($h))
      if ($w -gt 0 -and $ht -gt 0) {
        # The capture (Wiggle, CopyFromScreen, GetPixel) can hang on a guest
        # whose desktop is not painting; it runs in a bounded job so that a
        # hang writes frame_error=timeout and the script still reaches END.
        $png = Join-Path $out 'frame.png'
        $o = Invoke-Bounded {
          param($a)
          Add-Type -AssemblyName System.Drawing
          try { Invoke-Expression $a[0] } catch { 'frame_error=' + $_.Exception.Message; return }
          [void][W]::SetProcessDPIAware()
          $L = [int]$a[1]; $T = [int]$a[2]; $w = [int]$a[3]; $ht = [int]$a[4]; $png = $a[5]
          $black = 1
          foreach ($try in 1..4) {
            foreach ($i in 1..3) { [void][W]::SetCursorPos(200 + $i * 7, 200 + $i * 5); [W]::mouse_event(1, 3, 3, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 150 }
            Start-Sleep -Seconds 1
            $bmp = New-Object System.Drawing.Bitmap $w, $ht
            $g = [System.Drawing.Graphics]::FromImage($bmp)
            $g.CopyFromScreen($L, $T, 0, 0, (New-Object System.Drawing.Size $w, $ht))
            $g.Dispose()
            $black = 1
            foreach ($gx in 1..9) { foreach ($gy in 1..9) {
              $c = $bmp.GetPixel([int]($w * $gx / 10), [int]($ht * $gy / 10))
              if ($c.R -ne 0 -or $c.G -ne 0 -or $c.B -ne 0) { $black = 0 } } }
            if (-not $black) { break }
            if ($try -lt 4) { $bmp.Dispose() }
          }
          $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
          $bmp.Dispose()
          "frame_size=${w}x${ht}"
          "frame_black=$black"
          'frame_sha256=' + (Get-FileHash $png -Algorithm SHA256).Hash.ToLower()
        } @CAPTURE_SEC@ @($wLoad.ToString(), $r.L, $r.T, $w, $ht, $png)
        # lock state at the moment of capture, so a black frame can be told
        # from an app fault: LogonUI in the user session (credential screen)
        # and LockApp there (the clock lock screen, which has no LogonUI);
        # this runs inside the user's own session, so that is our own session
        $mySess = (Get-Process -Id $PID).SessionId
        Rep ('locked=' + @(Get-Process LogonUI -ErrorAction SilentlyContinue | Where-Object SessionId -eq $mySess).Count)
        Rep ('lockapp=' + @(Get-Process LockApp -ErrorAction SilentlyContinue | Where-Object SessionId -eq $mySess).Count)
        if ($o -eq 'timeout') { Rep 'frame_error=timeout' }
        else { foreach ($l in ($o -split "`n")) { if ($l -match '^frame_(size|black|sha256|error)=') { Rep $l } } }
      }
    }
    Collect-Evidence $p $true
    if ($doClose) {
      if ($h -eq [IntPtr]::Zero) { Rep 'close=no window to close' }
      else {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        [void][W]::PostMessage($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero)
        $done = $p.WaitForExit(@CLOSE_MS@)
        $sw.Stop()
        Rep ('closed=' + [int]$done)
        Rep ('close_seconds=' + [math]::Round($sw.Elapsed.TotalSeconds, 1))
        if ($done) {
          try { Rep ('exitcode=' + $p.ExitCode) } catch { Rep ('exitcode=unavailable') }
        }
      }
    }
  }
} catch {
  Rep ('EXCEPTION: ' + $_.Exception.Message)
}
Rep 'END'
"""

PRECHECK = r"""
$n = @NAME@
$found = @(Get-Process -Name $n -ErrorAction SilentlyContinue)
foreach ($p in $found) { Write-Output ('RUNNING pid=' + $p.Id + ' session=' + $p.SessionId) }
if (-not (Test-Path -LiteralPath @EXE@ -PathType Leaf)) { Write-Output 'NOEXE' }
"""

# Host exec cap for the START script; its probes end in <= 26 s after the
# up to 20 s of polling, so only a hung scheduler call can reach it.
LAUNCH_TIMEOUT = 120

START = r"""
$tn = '@TASK@'
@SCHHELPER@
# The scratch directory is readable only by SYSTEM and Administrators, and the
# user-session account must read the script and write its report and frame.
@S1TEMPPREP@
New-Item -ItemType Directory -Force -Path @OUTQ@ | Out-Null
$null = icacls @OUTQ@ /grant '*S-1-5-32-545:(OI)(CI)M'
$null = icacls @SCRIPTQ@ /grant '*S-1-5-32-545:R'
$null = schtasks /Delete /TN $tn /F 2>&1
@SESSION1RU@
# A console window of its own, even hidden, takes the foreground from the
# app and swallows typed keys: the headless host gives the task no window.
$cmd = 'conhost.exe --headless powershell -NoProfile -ExecutionPolicy Bypass -File @SCRIPT@'
$r = Invoke-Sch /Create /TN $tn /TR $cmd /SC ONCE /ST 23:59 /RU $ru /IT /RL HIGHEST /F
Write-Output $r
if (-not $schOk) { exit 4 }
$r = Invoke-Sch /Run /TN $tn
Write-Output $r
if (-not $schOk) { exit 5 }
# /Run reports SUCCESS even when the scheduler never starts the task (no
# interactive session for the account, task not yet registered). Prove it
# started: LastRunTime stays before 2000 while the task has never run.
$ran = $false
foreach ($attempt in 1..2) {
  foreach ($w in 1..10) {
    Start-Sleep -Seconds 1
    try {
      $i = Get-ScheduledTaskInfo -TaskName $tn -ErrorAction Stop
      if ($i.LastRunTime -gt [datetime]'2000-01-01') { $ran = $true; break }
    } catch { Write-Output ('query failed: ' + $_.Exception.Message) }
  }
  if ($ran) { break }
  if ($attempt -eq 1) {
    $r = Invoke-Sch /Run /TN $tn
    Write-Output ('rerun: ' + $r)
  }
}
if (-not $ran) {
  # Every probe runs in its own job and is abandoned after its bound, so this
  # branch ends in at most 8 + 8 + 10 s, far inside the host's 120 s exec cap.
  function Invoke-Bounded($sb, $sec) {
    $j = Start-Job -ScriptBlock $sb
    if (Wait-Job $j -Timeout $sec) { $o = Receive-Job $j -ErrorAction SilentlyContinue } else { $o = 'timeout' }
    Stop-Job $j -ErrorAction SilentlyContinue
    Remove-Job $j -Force -ErrorAction SilentlyContinue
    return $o
  }
  function Fmt($v) { ([string]$v) -replace '[^\x21-\x7e]', '_' }
  $d = @{ state = 'timeout'; last_result = 'na'; last_run = 'na'; logon = 'na'; run_as = 'na' }
  $f = Invoke-Bounded { param() $t = Get-ScheduledTask -TaskName $using:tn -ErrorAction Stop; $i = Get-ScheduledTaskInfo -TaskName $using:tn -ErrorAction Stop; @([string]$t.State, ('0x' + ('{0:X}' -f [int64]$i.LastTaskResult)), ([datetime]$i.LastRunTime).ToString('yyyy-MM-ddTHH:mm:ss'), [string]$t.Principal.LogonType, [string]$t.Principal.UserId) } 8
  if ($f -is [array] -and $f.Count -eq 5) { $d.state = $f[0]; $d.last_result = $f[1]; $d.last_run = $f[2]; $d.logon = $f[3]; $d.run_as = $f[4] }
  elseif ($f -ne 'timeout') { $d.state = 'query_failed' }
  $line = 'guest_diag ' + (($d.GetEnumerator() | Sort-Object Name | ForEach-Object { $_.Name + '=' + (Fmt $_.Value) }) -join ' ')
  # The compact line goes out before the slower probes (the host keeps the last one).
  Write-Output ($line + ' explorer=pending')
  $e = Invoke-Bounded { (Get-Process -Name explorer -IncludeUserName -ErrorAction Stop | ForEach-Object { 'sid' + $_.SessionId + ':' + $_.UserName }) -join ',' } 8
  if (-not $e) { $e = 'none' }
  Write-Output ($line + ' explorer=' + (Fmt $e))
  # Full localized text, passed as UTF-8 base64 so no console codepage can mangle it.
  $q = Invoke-Bounded { schtasks /Query /TN $using:tn /V /FO LIST 2>&1 | Out-String } 10
  Write-Output ('guest_query_b64=' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes([string]$q)))
  exit 6
}
"""


DIAG = r"""
$tn = '@TASK@'
$st = 'unknown'; $lr = 'unknown'; $lrun = 'unknown'
try {
  $t = Get-ScheduledTask -TaskName $tn -ErrorAction Stop
  $i = Get-ScheduledTaskInfo -TaskName $tn -ErrorAction Stop
  $st = [string]$t.State
  $lr = [string]$i.LastTaskResult + ' (0x' + ('{0:X}' -f [int64]$i.LastTaskResult) + ')'
  $lrun = [string]$i.LastRunTime
} catch { $st = 'query failed: ' + $_.Exception.Message }
Write-Output ('state=' + $st)
Write-Output ('last_task_result=' + $lr)
Write-Output ('last_run_time=' + $lrun)
Write-Output ('script_exists=' + (Test-Path -LiteralPath @SCRIPTQ@))
Write-Output ('out_dir_exists=' + (Test-Path -LiteralPath @OUTQ@))
Write-Output ('report_exists=' + (Test-Path -LiteralPath (@OUTQ@ + '\report.txt')))
"""


# CONTRACT: guest output of the never-ran branch -> (one ASCII line, full text)
#   the line holds the guest_diag key=value fields (or the last 300 chars when
#   absent); the full text is the decoded schtasks /Query plus the facts
def parse_never_ran(text):
    import base64
    import re
    diag = ""
    full = []
    for ln in text.splitlines():
        if ln.startswith("guest_diag "):
            diag = ln[len("guest_diag "):].strip()
            full.append(ln)
        elif ln.startswith("guest_query_b64="):
            try:
                raw = base64.b64decode(ln.split("=", 1)[1].strip())
                full.extend(decode_guest_bytes(raw).splitlines())
            except Exception:
                full.append("query text undecodable")
        else:
            full.append(ln)
    if not diag:
        diag = re.sub(r"[^\x20-\x7e]", "?", " ".join(text.split())[-300:])
    return diag, "\n".join(full)


# CONTRACT: out dir, script path -> one line: task state, LastTaskResult,
#   whether the script, out dir and report exist (never raises)
def task_diagnosis(out, script):
    try:
        rc, text = G.guest_ps(DIAG.replace("@TASK@", task_name())
                              .replace("@OUTQ@", G.ps_quote(out))
                              .replace("@SCRIPTQ@", G.ps_quote(script)),
                              timeout=60)
    except Exception as exc:  # the diagnosis must not hide the FAIL
        return f"diagnosis unavailable: {exc}"
    return " ".join(text.split()) or "diagnosis empty"


# CONTRACT: exit code text -> "N (0xHEX)" | "unavailable"
def fmt_code(v):
    try:
        n = int(v)
    except (TypeError, ValueError):
        return "unavailable (could not be read)"
    return f"{n} ({n & 0xffffffff:#010x})"


# CONTRACT: report text -> the same text without any `evidence:` line that may
#   carry an account name or a token (second scrub on the host, after the guest's)
def scrub_report(report):
    import re
    bad = re.compile(r"bc_[a-z]+_[a-z0-9]|access_token|password|bearer",
                     re.IGNORECASE)
    return "\n".join(l for l in report.splitlines()
                     if not (l.startswith("evidence:") and bad.search(l)))


# CONTRACT: pid -> session id string read from the guest, never a guess;
# raises GuestError "session of pid N could not be read" when no answer.
def read_pid_session(pid, tries=3):
    if not str(pid).isdigit():
        raise G.GuestError(f"session of pid {pid} could not be read")
    for i in range(tries):
        try:
            rc, text = G.guest_ps(
                f"(Get-Process -Id {int(pid)} -ErrorAction Stop).SessionId\n",
                timeout=60)
        except G.GuestError:
            rc, text = 1, ""
        t = (text or "").strip()
        if rc == 0 and t.isdigit():
            return t
        if i + 1 < tries:
            time.sleep(2)
    raise G.GuestError(f"session of pid {pid} could not be read")


# CONTRACT: report text -> {key: value} from key=value lines
def parse(report):
    kv = {}
    for line in report.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            kv[k.strip()] = v.strip()
    return kv


RUST_LOG_FILTER = "matrix_sdk=info,barechat_core=info"


def rust_log_lines(value):
    """PowerShell lines that set RUST_LOG for the launched app. An empty
    value yields nothing: RUST_LOG="" would silence even errors. Single
    quotes are doubled by ps_quote, so the value cannot leave its literal."""
    if not value:
        return ""
    q = G.ps_quote(value)
    return f"  $env:RUST_LOG = {q}\n  Rep ('rust_log=' + {q})"


SEMTRACE_NAME = "barechat-app@LOGTAG@-semtrace.txt"


# CONTRACT: enabled -> PowerShell lines that point the app's semantics trace
# (BARECHAT_SEMANTICS_TRACE) at a fresh file beside the stdout/stderr files
# (same directory, which is under the guest scratch dir, never C:). The file
# is appended to by the app, so a stale one of the same name is removed first.
# Disabled -> "" and the variable is left untouched.
def semantics_trace_lines(enabled):
    if not enabled:
        return ""
    return (f"  $semF = Join-Path (Split-Path $out -Parent) '{SEMTRACE_NAME}'\n"
            "  Remove-Item -LiteralPath $semF -Force -ErrorAction SilentlyContinue\n"
            "  $env:BARECHAT_SEMANTICS_TRACE = $semF\n"
            "  Rep ('semantics_trace=' + $semF)")


# CONTRACT: argv -> precheck -> stage -> run in the user session -> collect -> verdict
def main():
    # START_GUEST_LAUNCH_ARGS
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--exe", required=True, help="guest path of barechat.exe")
    ap.add_argument("--frame", required=True, help="host .png to write")
    ap.add_argument("--wait", type=int, default=10)
    ap.add_argument("--close", action="store_true")
    ap.add_argument("--log-tag", default="",
                    help="names this launch's output files "
                         "barechat-app-<tag>-stdout.txt / -stderr.txt")
    ap.add_argument("--run-as", default=os.environ.get("BC_GUEST_RUN_AS", ""),
                    help="DOMAIN\\user logged on in the user session (explorer.exe's session) "
                         "(or BC_GUEST_RUN_AS)")
    ap.add_argument("--rust-log",
                    default=os.environ.get("BC_GUEST_RUST_LOG",
                                           RUST_LOG_FILTER),
                    help="RUST_LOG for the app (or BC_GUEST_RUST_LOG); "
                         "empty leaves RUST_LOG unset")
    ap.add_argument("--semantics-trace", dest="semantics_trace",
                    action=argparse.BooleanOptionalAction, default=True,
                    help="set BARECHAT_SEMANTICS_TRACE to "
                         "barechat-app<tag>-semtrace.txt in the scratch dir "
                         "(default on; --no-semantics-trace leaves it unset)")
    args = ap.parse_args()
    # END_GUEST_LAUNCH_ARGS

    def go():
        # START_GUEST_LAUNCH_PRECHECK
        base = ntpath.basename(args.exe)
        stem = base[:-4] if base.lower().endswith(".exe") else base

        rc, text = G.guest_ps(PRECHECK.replace("@NAME@", G.ps_quote(stem))
                              .replace("@EXE@", G.ps_quote(args.exe)),
                              timeout=120)
        if "NOEXE" in text:
            raise G.GuestError(f"{args.exe} does not exist in the guest")
        running = [l.strip() for l in text.splitlines()
                   if l.startswith("RUNNING")]
        if running:
            raise G.GuestError(
                f"another {base} is already running ({'; '.join(running)}); "
                "the app is single-instance, refusing to launch")

        # END_GUEST_LAUNCH_PRECHECK
        # START_GUEST_LAUNCH_STAGE
        out = G.guest_tmp() + f"\\launch{os.getpid()}"
        script = out + ".ps1"
        G.guest_mkdirs(G.guest_tmp())
        launch = (LAUNCH.replace("@S1TEMP@", G.SESSION1_TEMP_PS)
                  .replace("@REP@", G.REP_PS)
                  .replace("@USERSESSIONREP@", G.USER_SESSION_REP_PS)
                  .replace("@EXE@", G.ps_quote(args.exe))
                  .replace("@WAIT@", str(args.wait))
                  .replace("@WAITFN@", WAIT_WINDOW_PS)
                  .replace("@SETTLE@", str(WINDOW_SETTLE))
                  .replace("@CLOSE@", "$true" if args.close else "$false")
                  .replace("@OUT@", G.ps_quote(out))
                  .replace("@LOGTAG@", log_tag_part(args.log_tag))
                  .replace("@CAPTURE_SEC@", str(CAPTURE_TIMEOUT))
                  .replace("@CLOSE_MS@", str(CLOSE_TIMEOUT * 1000))
                  .replace("@RUSTLOG@", rust_log_lines(args.rust_log))
                  .replace("@SEMTRACE@",
                           semantics_trace_lines(args.semantics_trace)
                           .replace("@LOGTAG@", log_tag_part(args.log_tag))))
        launch = with_csharp(launch)
        G.guest_write(script, b"\xef\xbb\xbf" + launch.encode("utf-8"))
        try:
            rc, text = G.guest_ps(START.replace("@S1TEMPPREP@", G.SESSION1_TEMP_PREP)
                                  .replace("@SESSION1RU@", G.SESSION1_RU)
                                  .replace("@SCHHELPER@", G.SCHTASKS_HELPER)
                                  .replace("@TASK@", task_name())
                                  .replace("@SCRIPT@", script)
                                  .replace("@OUTQ@", G.ps_quote(out))
                                  .replace("@SCRIPTQ@", G.ps_quote(script)),
                                  timeout=LAUNCH_TIMEOUT)
        except G.GuestError as exc:
            if "did not finish" not in str(exc):
                raise
            # The guest layer returns no stdout on a timeout; any it attached
            # to the error (partial) is carried.
            partial = getattr(exc, "partial", "") or ""
            compact, _ = parse_never_ran(partial) if partial else ("no partial output", "")
            raise G.GuestError(f"diagnosis timed out: the session-1 START "
                               f"script did not end in {LAUNCH_TIMEOUT}s ({exc}); "
                               f"partial: {compact}")
        if rc == 7:
            raise G.GuestError(G.NO_SESSION1_USER)
        if rc == 6:
            compact, full = parse_never_ran(text)
            for ln in full.splitlines():   # whole diagnosis, one line each
                print("diagnosis: " + ln)
            raise G.GuestError("session-1 task never ran: LastRunTime still "
                               "unset after /Run and a repeated /Run (is "
                               "the session-1 user's explorer running?): "
                               f"{compact}")
        if rc != 0:
            raise G.GuestError(f"could not start the session-1 task ({rc}): "
                               f"{text.strip()[-300:]}")

        # END_GUEST_LAUNCH_STAGE
        # START_GUEST_LAUNCH_WAIT
        limit = time.time() + args.wait + 60 + (CLOSE_TIMEOUT if args.close
                                               else 0) + 30 + EVIDENCE_BUDGET
        report = ""
        while time.time() < limit:
            time.sleep(2)
            try:
                report = G.guest_read(out + "\\report.txt").decode(
                    "utf-8-sig", "replace")
            except G.GuestError:
                continue
            if report.rstrip().endswith("END"):
                break
        diag = ""
        if "END" not in report.split():
            diag = task_diagnosis(out, script)
        G.guest_ps(f"$null = schtasks /Delete /TN {task_name()} /F 2>&1\n",
                   timeout=60)
        # END_GUEST_LAUNCH_WAIT
        # START_GUEST_LAUNCH_CHECK
        kv = parse(report)
        if "END" not in report.split():
            raise G.GuestError("session-1 script did not finish; report so "
                               "far: " + report.replace("\n", " | ")[-300:]
                               + "; task: " + diag)
        G.check_no_drops(report)
        print(scrub_report(report).strip())
        if "EXCEPTION" in report:
            raise G.GuestError("session-1 script raised: " +
                               [l for l in report.splitlines()
                                if l.startswith("EXCEPTION")][0])
        pid = kv.get("pid", "?")
        waited = kv.get("waited", args.wait)   # the real time up to the window; --wait is only the ceiling
        if kv.get("alive") != "1":
            raise G.GuestError(
                f"pid {pid} was not alive after {waited}s, exit code "
                f"{kv.get('exitcode', 'unknown')}")
        sess = kv.get("session")
        if sess is None:
            # The report line can be lost (Rep gives up when the file is
            # locked); read the live pid's session from the guest instead.
            sess = read_pid_session(pid)
        if not G.in_user_session(sess, kv.get("usersession")):
            raise G.GuestError(f"pid {pid} runs in session {sess}, not the user "
                               f"session {kv.get('usersession') or '?'}")
        if kv.get("hwnd", "0") == "0":
            raise G.GuestError(f"pid {pid} alive but has no main window")
        if "frame_sha256" not in kv:
            if "frame_error" in kv:
                # The app is up and has a window; the guest could not paint
                # a frame in time. Not an app failure: say so distinctly.
                raise G.GuestError(
                    f"ENVIRONMENT: pid {pid} alive with a window but the "
                    f"guest screen capture failed (frame_error="
                    f"{kv['frame_error']} after {CAPTURE_TIMEOUT}s); the "
                    "app was not judged")
            raise G.GuestError(f"pid {pid}: no frame was captured")
        # END_GUEST_LAUNCH_CHECK
        # START_GUEST_LAUNCH_FRAME
        raw = G.guest_read(out + "\\frame.png")
        sha = hashlib.sha256(raw).hexdigest()
        G.guest_ps(f"Remove-Item -Recurse -Force {G.ps_quote(out)}, "
                   f"{G.ps_quote(script)} -ErrorAction SilentlyContinue\n",
                   timeout=60)
        if sha != kv["frame_sha256"]:
            raise G.GuestError("frame damaged in transfer: guest sha "
                               f"{kv['frame_sha256'][:12]}, host {sha[:12]}")
        with open(args.frame, "wb") as fh:
            fh.write(raw)
        # END_GUEST_LAUNCH_FRAME
        # START_GUEST_LAUNCH_VERDICT
        text = (f"pid {pid} hwnd {int(kv['hwnd']):#x} session 1 alive after "
                f"{waited}s, frame {kv.get('frame_size')} sha256 {sha[:16]}"
                f"{' (ALL BLACK)' if kv.get('frame_black') == '1' else ''}")
        ok = kv.get("frame_black") != "1"
        if not ok and any(kv.get(k, "0").isdigit() and int(kv.get(k, "0")) > 0
                          for k in ("locked", "lockapp")):
            # A locked session paints the lock screen over the app; the
            # frame says nothing about the app. Not an app failure.
            raise G.GuestError(
                "ENVIRONMENT: guest session locked at capture (LogonUI in "
                "session 1); the app was not judged")
        if args.close:
            if kv.get("closed") == "1":
                text += (f"; closed by WM_CLOSE in {kv.get('close_seconds')}s, "
                         f"exit code {fmt_code(kv.get('exitcode'))}")
            else:
                ok = False
                text += (f"; did NOT exit within {CLOSE_TIMEOUT}s of WM_CLOSE "
                         "(left running)")
        return ok, text
        # END_GUEST_LAUNCH_VERDICT

    G.run(NAME, go)


if __name__ == "__main__":
    main()
