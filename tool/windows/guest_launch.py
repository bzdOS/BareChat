#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_LAUNCH_MODULE
# MODULE: guest_launch.py
# purpose: Start the app in the guest's interactive session 1, photograph its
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
#   --run-as or BC_GUEST_RUN_AS: DOMAIN\user logged on in session 1 (no default)
#   BC_GUEST_DOMAIN: env, required
# output:
#   report lines on stdout; last line `OK guest_launch: pid .. hwnd .. frame ..
#   [closed .. exit code ..]` or `FAIL guest_launch: <reason>`; exit 0/1; the
#   frame png on the host (sha256 checked guest vs host)
# sideEffects:
#   - starts the app in session 1 (left running unless --close)
#   - creates and deletes the scheduled task bc-guest-launch
#   - grants the Users group access to its own scratch script and report dir
#   - moves the mouse in session 1 to wake a sleeping display
# usedBy: [operators, build runners]
# END_GUEST_LAUNCH_MODULE
"""Start the app in the guest's interactive session 1, photograph its window,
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
  3. In session 1: moves the mouse (the display sleeps and gives a black
     frame), starts the exe, waits --wait seconds, reports PID, session id,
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

NAME = "guest_launch"
TASK = "bc-guest-launch"


# CONTRACT: -> per-run scheduled task name (concurrent runs do not collide)
def task_name():
    return f"{TASK}-{os.getpid()}"
CLOSE_TIMEOUT = 30

LAUNCH = r"""
$ErrorActionPreference = 'Continue'
$exe = @EXE@
$wait = @WAIT@
$doClose = @CLOSE@
$out = @OUT@
New-Item -ItemType Directory -Force -Path $out | Out-Null
$rf = Join-Path $out 'report.txt'
Remove-Item $rf, (Join-Path $out 'frame.png') -Force -ErrorAction SilentlyContinue
# One line per fact, written immediately: nothing is lost if the script dies.
# The host reads this file while it grows and can hold it open for a moment;
# a plain Add-Content then fails silently and drops the line, so retry.
function Rep($s) {
  foreach ($try in 1..30) {
    try { [IO.File]::AppendAllText($rf, ([string]$s) + "`r`n", [Text.Encoding]::UTF8); return }
    catch { Start-Sleep -Milliseconds 100 }
  }
}
try {
  Add-Type -AssemblyName System.Drawing
  Add-Type @'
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
'@
  [void][W]::SetProcessDPIAware()
  function Wiggle { foreach ($i in 1..3) { [void][W]::SetCursorPos(200 + $i * 7, 200 + $i * 5); [W]::mouse_event(1, 3, 3, 0, [IntPtr]::Zero); Start-Sleep -Milliseconds 150 } }
  Rep ('whoami=' + (whoami))
  Rep ('script_session=' + (Get-Process -Id $PID).SessionId)
  Wiggle
  $p = Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru
  $null = $p.Handle   # keep the handle open so ExitCode stays readable
  Rep ('pid=' + $p.Id)
  Start-Sleep -Seconds $wait
  $p.Refresh()
  if ($p.HasExited) {
    Rep ('alive=0')
    Rep ('exitcode=' + $p.ExitCode)
  } else {
    Rep ('alive=1')
    $h = $p.MainWindowHandle
    if ($h -eq [IntPtr]::Zero) { 1..10 | ForEach-Object { if ($h -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 500; $p.Refresh(); $h = $p.MainWindowHandle } } }
    Rep ('session=' + $p.SessionId)
    Rep ('responding=' + $p.Responding)
    Rep ('hwnd=' + $h.ToInt64())
    if ($h -ne [IntPtr]::Zero) {
      $r = New-Object W+RECT
      [void][W]::GetWindowRect($h, [ref]$r)
      $w = $r.R - $r.L; $ht = $r.B - $r.T
      Rep ("rect=$($r.L),$($r.T),$($r.R),$($r.B) visible=" + [W]::IsWindowVisible($h))
      if ($w -gt 0 -and $ht -gt 0) {
        $black = 1
        foreach ($try in 1..4) {
          Wiggle; Start-Sleep -Seconds 1
          $bmp = New-Object System.Drawing.Bitmap $w, $ht
          $g = [System.Drawing.Graphics]::FromImage($bmp)
          $g.CopyFromScreen($r.L, $r.T, 0, 0, (New-Object System.Drawing.Size $w, $ht))
          $g.Dispose()
          $black = 1
          foreach ($gx in 1..9) { foreach ($gy in 1..9) {
            $c = $bmp.GetPixel([int]($w * $gx / 10), [int]($ht * $gy / 10))
            if ($c.R -ne 0 -or $c.G -ne 0 -or $c.B -ne 0) { $black = 0 } } }
          if (-not $black) { break }
          $bmp.Dispose()
        }
        $png = Join-Path $out 'frame.png'
        $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
        Rep ("frame_size=${w}x${ht}")
        Rep ("frame_black=$black")
        Rep ('frame_sha256=' + (Get-FileHash $png -Algorithm SHA256).Hash.ToLower())
      }
    }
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

START = r"""
$tn = '@TASK@'
@SCHHELPER@
# The scratch directory is readable only by SYSTEM and Administrators, and the
# session-1 account must read the script and write its report and frame.
New-Item -ItemType Directory -Force -Path @OUTQ@ | Out-Null
$null = icacls @OUTQ@ /grant '*S-1-5-32-545:(OI)(CI)M'
$null = icacls @SCRIPTQ@ /grant '*S-1-5-32-545:R'
$null = schtasks /Delete /TN $tn /F 2>&1
$cmd = 'powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File @SCRIPT@'
$r = Invoke-Sch /Create /TN $tn /TR $cmd /SC ONCE /ST 23:59 /RU @RUNAS@ /IT /RL HIGHEST /F
Write-Output $r
if (-not $schOk) { exit 4 }
$r = Invoke-Sch /Run /TN $tn
Write-Output $r
if (-not $schOk) { exit 5 }
"""


# CONTRACT: exit code text -> "N (0xHEX)" | "unavailable"
def fmt_code(v):
    try:
        n = int(v)
    except (TypeError, ValueError):
        return "unavailable (could not be read)"
    return f"{n} ({n & 0xffffffff:#010x})"


# CONTRACT: report text -> {key: value} from key=value lines
def parse(report):
    kv = {}
    for line in report.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            kv[k.strip()] = v.strip()
    return kv


# CONTRACT: argv -> precheck -> stage -> run in session 1 -> collect -> verdict
def main():
    # START_GUEST_LAUNCH_ARGS
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--exe", required=True, help="guest path of barechat.exe")
    ap.add_argument("--frame", required=True, help="host .png to write")
    ap.add_argument("--wait", type=int, default=10)
    ap.add_argument("--close", action="store_true")
    ap.add_argument("--run-as", default=os.environ.get("BC_GUEST_RUN_AS", ""),
                    help="DOMAIN\\user logged on in session 1 "
                         "(or BC_GUEST_RUN_AS)")
    args = ap.parse_args()
    # END_GUEST_LAUNCH_ARGS

    def go():
        # START_GUEST_LAUNCH_PRECHECK
        if not args.run_as:
            raise G.GuestError("no account for session 1: pass --run-as "
                               "DOMAIN\\user or set BC_GUEST_RUN_AS")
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
        launch = (LAUNCH.replace("@EXE@", G.ps_quote(args.exe))
                  .replace("@WAIT@", str(args.wait))
                  .replace("@CLOSE@", "$true" if args.close else "$false")
                  .replace("@OUT@", G.ps_quote(out))
                  .replace("@CLOSE_MS@", str(CLOSE_TIMEOUT * 1000)))
        G.guest_write(script, b"\xef\xbb\xbf" + launch.encode("utf-8"))
        rc, text = G.guest_ps(START.replace("@SCHHELPER@", G.SCHTASKS_HELPER)
                              .replace("@TASK@", task_name())
                              .replace("@SCRIPT@", script)
                              .replace("@OUTQ@", G.ps_quote(out))
                              .replace("@SCRIPTQ@", G.ps_quote(script))
                              .replace("@RUNAS@", G.ps_quote(args.run_as)),
                              timeout=120)
        if rc != 0:
            raise G.GuestError(f"could not start the session-1 task ({rc}): "
                               f"{text.strip()[-300:]}")

        # END_GUEST_LAUNCH_STAGE
        # START_GUEST_LAUNCH_WAIT
        limit = time.time() + args.wait + 60 + (CLOSE_TIMEOUT if args.close
                                               else 0) + 30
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
        G.guest_ps(f"$null = schtasks /Delete /TN {task_name()} /F 2>&1\n",
                   timeout=60)
        # END_GUEST_LAUNCH_WAIT
        # START_GUEST_LAUNCH_CHECK
        kv = parse(report)
        if "END" not in report.split():
            raise G.GuestError("session-1 script did not finish; report so "
                               "far: " + report.replace("\n", " | ")[-300:])
        print(report.strip())
        if "EXCEPTION" in report:
            raise G.GuestError("session-1 script raised: " +
                               [l for l in report.splitlines()
                                if l.startswith("EXCEPTION")][0])
        pid = kv.get("pid", "?")
        if kv.get("alive") != "1":
            raise G.GuestError(
                f"pid {pid} was not alive after {args.wait}s, exit code "
                f"{kv.get('exitcode', 'unknown')}")
        if kv.get("session") != "1":
            raise G.GuestError(f"pid {pid} runs in session {kv.get('session')}"
                               ", not 1")
        if kv.get("hwnd", "0") == "0":
            raise G.GuestError(f"pid {pid} alive but has no main window")
        if "frame_sha256" not in kv:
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
                f"{args.wait}s, frame {kv.get('frame_size')} sha256 {sha[:16]}"
                f"{' (ALL BLACK)' if kv.get('frame_black') == '1' else ''}")
        ok = kv.get("frame_black") != "1"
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
