#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_INPUT_MODULE
# MODULE: guest_input.py
# purpose: Send real mouse and keyboard input to the guest's interactive
#   the user session through user32 SendInput, and report one line.
# intent: Like guest_launch, the user session is reachable only through a scheduled
#   task for the logged-on account (/IT). Typed text never goes into the
#   verdict (only its length); `text-file` types a guest file and deletes it,
#   so a password does not travel on a command line or into a log.
# input:
#   click [--right] X Y | scroll [--up] X Y N | type TEXT|--stdin | key NAME | text-file GUEST_PATH |
#   screenshot PNG_PATH | close PROCESS_NAME | close-foreign
#   --run-as or BC_GUEST_RUN_AS: DOMAIN\user logged on in the user session (explorer.exe's session)
#   BC_GUEST_DOMAIN: env, required
# output:
#   one line `OK guest_input: ...` or `FAIL guest_input: <reason>`; exit 0/1
# sideEffects:
#   - moves the mouse, clicks and presses keys in the user session
#   - creates and deletes the scheduled task bc-guest-input and its scratch
#   - text-file deletes the given guest file
# usedBy: [operators, build runners]
# END_GUEST_INPUT_MODULE
"""Real input into the guest's user session (explorer.exe's session).

  guest_input.py click [--right] X Y
                                  click at screen pixel X,Y (left, or right)
  guest_input.py scroll [--up] X Y NOTCHES
                                  mouse wheel at X,Y (down by default)
  guest_input.py type --stdin     the text comes from stdin, not argv
  guest_input.py screenshot PATH  host-side frame of the guest screen, PNG
  guest_input.py close NAME       close the running app by process name
                                  (WM_CLOSE in the user session, no kill)
  guest_input.py close-foreign    close every foreign top-level window of the
                                  user session (shell/system and the app are
                                  skipped): CloseMainWindow, then kill; the
                                  report names processes, never titles
  guest_input.py type TEXT        Unicode text (KEYEVENTF_UNICODE)
  guest_input.py key NAME         Enter, Tab, Escape, Backspace, Delete,
                                  arrows, Home/End/PageUp/PageDown, F1..F12,
                                  letters/digits, with Ctrl+/Alt+/Shift+/Win+
  guest_input.py text-file PATH   type the file's content, then delete it
"""
import argparse
import base64
import itertools
import os
import re
import signal
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_csharp  # noqa: E402
import guest_worker as W  # noqa: E402   the run's long-lived guest worker (guest_ps when it is off)

NAME = "guest_input"
TASK = "bc-guest-input"   # per run: TASK-<host pid>, see task_name()

# One number per session-1 call of this process (see scratch_base()).
_CALL_SEQ = itertools.count(1)


def scratch_base():
    """Guest scratch path (without extension) for ONE session-1 call.

    Unique per call, not just per host process: the scenario imports this
    module and makes many calls from one pid, and a name reused across calls
    made a write fail with a sharing violation whenever anything in the guest
    still held the previous call's file (autobuild 08.12, 'guest-file-open:
    failed to open file ...input<pid>.ps1'). Starts with TEMP_PREFIX 'input'
    so guest_retention still owns it.
    """
    return G.guest_tmp() + f"\\input{os.getpid()}-{next(_CALL_SEQ)}"


MODS = {"ctrl": 0x11, "control": 0x11, "alt": 0x12, "shift": 0x10,
        "win": 0x5B}
KEYS = {"enter": (0x0D, False), "return": (0x0D, False),
        "tab": (0x09, False), "escape": (0x1B, False),
        "esc": (0x1B, False), "backspace": (0x08, False),
        "space": (0x20, False), "delete": (0x2E, True),
        "insert": (0x2D, True), "left": (0x25, True), "up": (0x26, True),
        "right": (0x27, True), "down": (0x28, True), "home": (0x24, True),
        "end": (0x23, True), "pageup": (0x21, True),
        "pagedown": (0x22, True)}

INP_CS = r"""
using System;
using System.Runtime.InteropServices;
public class Inp {
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Explicit)] public struct U {
    [FieldOffset(0)] public MOUSEINPUT mi;
    [FieldOffset(0)] public KEYINPUT ki;
  }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public U u; }
  [DllImport("user32.dll", SetLastError=true)] public static extern uint SendInput(uint n, INPUT[] p, int size);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
  public static uint Expected = 0;
  static int Size() { return Marshal.SizeOf(typeof(INPUT)); }
  static INPUT Mouse(int x, int y, uint flags) {
    int w = GetSystemMetrics(0), h = GetSystemMetrics(1);
    var m = new INPUT();
    m.type = 0;
    m.u.mi.dx = (int)(x * 65535L / (w - 1));
    m.u.mi.dy = (int)(y * 65535L / (h - 1));
    m.u.mi.dwFlags = flags;
    return m;
  }
  // 0x8000 absolute, 0x01 move, 0x02 left down, 0x04 left up
  // right button: 0x08 down, 0x10 up
  public static uint Click(int x, int y, bool right) {
    uint dn = right ? (uint)0x08 : (uint)0x02, up = right ? (uint)0x10 : (uint)0x04;
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(150);
    uint n = SendInput(1, new INPUT[] { Mouse(x, y, 0x8000 | 0x01 | dn) }, Size());
    System.Threading.Thread.Sleep(60);
    n += SendInput(1, new INPUT[] { Mouse(x, y, 0x8000 | 0x01 | up) }, Size());
    Expected = 2;
    return n;
  }
  // wheel: 0x0800; one notch is 120, negative scrolls down
  public static uint Scroll(int x, int y, int notches) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(150);
    uint n = 0;
    int step = notches < 0 ? -120 : 120;
    for (int i = 0; i < Math.Abs(notches); i++) {
      var m = Mouse(x, y, 0x8000 | 0x01 | 0x0800);
      m.u.mi.mouseData = unchecked((uint)step);
      n += SendInput(1, new INPUT[] { m }, Size());
      System.Threading.Thread.Sleep(40);
    }
    Expected = (uint)Math.Abs(notches);
    return n;
  }
  [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);
  // the scan code of a virtual key (MAPVK_VK_TO_VSC = 0); a seam so a host without user32 can test Key
  public static Func<uint, uint> ScanOf = delegate(uint vk) { return MapVirtualKey(vk, 0); };
  // ONE key injector: a key sent by virtual key carries the scan code a real keyboard sends with it (the
  // Flutter engine builds its physical key and the Latin fallback on a non-Latin layout from it); the
  // KEYEVENTF_UNICODE path (vk 0, the character in scan) is left as it is
  static INPUT Key(ushort vk, ushort scan, uint flags) {
    if (vk != 0 && scan == 0 && (flags & 0x04) == 0) scan = (ushort)ScanOf(vk);
    var k = new INPUT();
    k.type = 1; k.u.ki.wVk = vk; k.u.ki.wScan = scan; k.u.ki.dwFlags = flags;
    return k;
  }
  // 0x01 extended, 0x02 key up, 0x04 unicode; a newline is the Enter key
  public static uint Type(string s) {
    var l = new System.Collections.Generic.List<INPUT>();
    foreach (char c in s) {
      if (c == '\r') continue;
      if (c == '\n') { l.Add(Key(0x0D, 0, 0)); l.Add(Key(0x0D, 0, 0x02)); continue; }
      l.Add(Key(0, c, 0x04)); l.Add(Key(0, c, 0x04 | 0x02));
    }
    Expected = (uint)l.Count;
    if (l.Count == 0) return 0;
    return SendInput((uint)l.Count, l.ToArray(), Size());
  }
  // keys: vk and extended flag; pressed in order, released in reverse
  public static uint Press(int[] vks, int[] ext) {
    var l = new System.Collections.Generic.List<INPUT>();
    for (int i = 0; i < vks.Length; i++) l.Add(Key((ushort)vks[i], 0, ext[i] != 0 ? (uint)0x01 : 0));
    for (int i = vks.Length - 1; i >= 0; i--) l.Add(Key((ushort)vks[i], 0, (ext[i] != 0 ? (uint)0x01 : 0) | 0x02));
    Expected = (uint)l.Count;
    return SendInput((uint)l.Count, l.ToArray(), Size());
  }
  // key-up for every key of a combo, whatever happened before: a modifier
  // left down would stay down in the user session
  public static void Release(int[] vks, int[] ext) {
    var l = new System.Collections.Generic.List<INPUT>();
    for (int i = vks.Length - 1; i >= 0; i--) l.Add(Key((ushort)vks[i], 0, (ext[i] != 0 ? (uint)0x01 : 0) | 0x02));
    if (l.Count > 0) SendInput((uint)l.Count, l.ToArray(), Size());
  }
}
"""


SCRIPT = r"""
@S1TEMP@
$ErrorActionPreference = 'Continue'
$kind = @KIND@
$out = @OUT@
$rf = Join-Path $out 'report.txt'
@REP@
try {
  # ONE helper (guest_csharp) compiles the C# once into a hashed dll and
  # loads it by path; a failure is reported by its own message and stops
  # this run, there is no inline compile to fall back to
  try {
@CSHARP@
  } catch {
    $m = [string]$_.Exception.Message -replace '\s+', ' '
    Rep ('ADDTYPE: ' + $m.Substring(0, [Math]::Min(300, $m.Length)))
    throw
  }
  [void][Inp]::SetProcessDPIAware()
  Rep ('session=' + (Get-Process -Id $PID).SessionId)
@USERSESSIONREP@
  $sent = 0
@BODY@
  Rep ('sent=' + $sent)
  Rep ('expected=' + [Inp]::Expected)
} catch {
  Rep ('EXCEPTION: ' + $_.Exception.Message)
} finally {
@FINALLY@
}
Rep 'END'
"""

BODY_CLICK = r"""  $x = @X@
  $y = @Y@
  $right = @RIGHT@
  $sent = [Inp]::Click($x, $y, $right)"""

BODY_CLOSE = r"""  $name = @NAME@
  $ps = @(Get-Process -Name $name -ErrorAction SilentlyContinue)
  [Inp]::Expected = [uint32]$ps.Count
  $sent = 0
  foreach ($p in $ps) { [void]$p.CloseMainWindow() }
  foreach ($try in 1..30) {
    $left = @(Get-Process -Name $name -ErrorAction SilentlyContinue).Count
    if ($left -eq 0) { break }
    Start-Sleep -Milliseconds 500
  }
  $sent = $ps.Count - $left
  Rep ('left=' + $left)
  if ($left -ne 0) {
    # where the runner's exit stalled: the last "exit: " stage of its launch
    # log (shared read, bounded, never throws)
    $stage = 'none'
    try {
      $fs = [IO.File]::Open((Join-Path $env:TEMP 'barechat-launch.log'), 'Open', 'Read', 'ReadWrite,Delete')
      $sr = New-Object IO.StreamReader($fs)
      $t = $sr.ReadToEnd()
      $sr.Close()
      $hit = @(($t -split "`r?`n") | Where-Object { $_ -like '*exit: *' } | Select-Object -Last 1)
      if ($hit.Count -gt 0) { $stage = ([string]$hit[0]).Trim(); if ($stage.Length -gt 120) { $stage = $stage.Substring(0, 120) } }
    } catch { }
    Rep ('exitstage=' + $stage)
  }"""

# Foreign windows: visible top-level windows in THIS session that belong to
# no shell/system process and not to the app. Names only: a title may hold
# typed text. One Rep line, `foreign=name:pid:closed|killed|left,...`.
BODY_CLOSE_FOREIGN = r"""  $keep = @('explorer','TextInputHost','ShellExperienceHost',
    'StartMenuExperienceHost','SearchHost','SearchApp','ApplicationFrameHost',
    'LockApp','SystemSettings','ctfmon','sihost','dwm','barechat')
  $mine = (Get-Process -Id $PID).SessionId
  $ps = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
    $_.SessionId -eq $mine -and $_.MainWindowHandle -ne 0 -and
    $_.Id -ne $PID -and $keep -notcontains $_.ProcessName })
  [Inp]::Expected = [uint32]$ps.Count
  foreach ($p in $ps) { [void]$p.CloseMainWindow() }
  foreach ($try in 1..10) {
    $alive = @($ps | Where-Object { -not $_.HasExited })
    if ($alive.Count -eq 0) { break }
    Start-Sleep -Milliseconds 500
  }
  $res = @()
  foreach ($p in $ps) {
    $how = 'closed'
    if (-not $p.HasExited) {
      Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
      Start-Sleep -Milliseconds 500
      $how = 'killed'
      if (-not $p.HasExited) { $how = 'left' }
    }
    $res += ($p.ProcessName + ':' + $p.Id + ':' + $how)
  }
  $left = @($res | Where-Object { $_ -like '*:left' }).Count
  $sent = $ps.Count - $left
  Rep ('foreign=' + ($res -join ','))
  Rep ('left=' + $left)"""

BODY_SCROLL = r"""  $sent = [Inp]::Scroll(@X@, @Y@, @NOTCHES@)"""

BODY_KEY = r"""  $pairs = @(@KEYS@)
  $vks = @($pairs | ForEach-Object { [int]($_ -split ':')[0] })
  $ext = @($pairs | ForEach-Object { [int]($_ -split ':')[1] })
  $sent = [Inp]::Press($vks, $ext)"""

FINALLY_KEY = r"""  if ($vks) { try { [Inp]::Release($vks, $ext) } catch { } }"""

# What the next run must capture when the START call hangs: the process
# table of the guest with parent ids and creation times, no typed content.
DIAG_PS = r"""
Get-CimInstance Win32_Process |
  Where-Object { $_.Name -match '^(powershell|cmd|schtasks|conhost|barechat)' } |
  ForEach-Object { 'P ' + $_.ProcessId + ' ppid=' + $_.ParentProcessId +
    ' ' + $_.Name + ' created=' + $_.CreationDate +
    ' session=' + $_.SessionId }
'DIAG-DONE'
"""

# Read-only PowerShell text run in the user session (UI Automation sees only the
# interactive desktop). Its output lines go to the report in ONE Rep call, so
# a dropped write is counted by REP-DROPPED and never silently thins the list.
BODY_TEXT = r"""  $sb = [ScriptBlock]::Create([Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('@B64@')))
  $lines = @(& $sb | ForEach-Object { [string]$_ })
  Rep ('lines=' + $lines.Count)
  if ($lines.Count -gt 0) { Rep ($lines -join "`r`n") }
  [Inp]::Expected = 0"""

BODY_TYPE = r"""  $s = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('@B64@'))
  Rep ('length=' + $s.Length)
  $sent = [Inp]::Type($s)"""

BODY_FILE = r"""  $f = @PATH@
  $s = [IO.File]::ReadAllText($f)
  if ($s.EndsWith("`r`n")) { $s = $s.Substring(0, $s.Length - 2) }
  elseif ($s.EndsWith("`n")) { $s = $s.Substring(0, $s.Length - 1) }
  Rep ('length=' + $s.Length)
  $sent = [Inp]::Type($s)
  $s = $null
  Remove-Item -LiteralPath @PATH@ -Force -ErrorAction SilentlyContinue
  Rep ('deleted=' + [int](-not (Test-Path -LiteralPath @PATH@)))"""

FINALLY_FILE = r"""  # File already deleted after reading; this is a safety net
  foreach ($try in 1..5) {
    if (Test-Path -LiteralPath @PATH@) {
      Remove-Item -LiteralPath @PATH@ -Force -ErrorAction SilentlyContinue
      if (-not (Test-Path -LiteralPath @PATH@)) { break }
      Start-Sleep -Milliseconds 300
    } else { break }
  }
  if (Test-Path -LiteralPath @PATH@) { Rep ('deleteerr=' + (Remove-Item -LiteralPath @PATH@ -Force 2>&1 | Out-String).Trim()) }
  Rep ('deleted=' + [int](-not (Test-Path -LiteralPath @PATH@)))"""

PRECHECK_FILE = r"""
if (-not (Test-Path -LiteralPath @PATH@ -PathType Leaf)) { Write-Output 'NOFILE' }
"""

START = r"""
$tn = '@TASK@'
$sw = [Diagnostics.Stopwatch]::StartNew()
@SCHHELPER@
@S1TEMPPREP@
New-Item -ItemType Directory -Force -Path @OUTQ@ | Out-Null
$null = icacls @OUTQ@ /grant '*S-1-5-32-545:(OI)(CI)M'
$null = icacls @SCRIPTQ@ /grant '*S-1-5-32-545:R'
@GRANTFILE@
$null = schtasks /Delete /TN $tn /F 2>&1
$msPrep = $sw.ElapsedMilliseconds
@SESSION1RU@
$msRu = $sw.ElapsedMilliseconds
# A console window of its own, even hidden, takes the foreground from the
# app and swallows typed keys: the headless host gives the task no window.
$cmd = 'conhost.exe --headless powershell -NoProfile -ExecutionPolicy Bypass -File @SCRIPT@'
$r = Invoke-Sch /Create /TN $tn /TR $cmd /SC ONCE /ST 23:59 /RU $ru /IT /RL HIGHEST /F
Write-Output $r
if (-not $schOk) { exit 4 }
$msCreate = $sw.ElapsedMilliseconds
$r = Invoke-Sch /Run /TN $tn
Write-Output $r
if (-not $schOk) { exit 5 }
Write-Output ('startms: prep=' + $msPrep + ' ru=' + ($msRu - $msPrep) + ' create=' + ($msCreate - $msRu) + ' run=' + ($sw.ElapsedMilliseconds - $msCreate))
"""


# CONTRACT: key name like "Ctrl+A" -> [(vk, extended)] in press order
def parse_key(name):
    parts = name.split("+")
    keys = []
    for i, part in enumerate(parts):
        p = part.strip().lower()
        last = i == len(parts) - 1
        if not last:
            if p not in MODS:
                raise G.GuestError(f"unknown modifier {part!r} in {name!r}")
            keys.append((MODS[p], False))
        elif p in KEYS:
            keys.append(KEYS[p])
        elif len(p) == 1 and p.isalnum() and p.isascii():
            keys.append((ord(p.upper()), False))
        elif p.startswith("f") and p[1:].isdigit() and 1 <= int(p[1:]) <= 12:
            keys.append((0x70 + int(p[1:]) - 1, False))
        else:
            raise G.GuestError(f"unknown key {part!r} in {name!r}")
    return keys


def _nonneg(v):
    n = int(v)
    if n < 0:
        raise argparse.ArgumentTypeError("must be >= 0")
    return n


# CONTRACT: argv -> Namespace(cmd, x, y | text | name | path, run_as)
def parse_args(argv):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--run-as", default=os.environ.get("BC_GUEST_RUN_AS", ""),
                    help="DOMAIN\\user logged on in the user session (explorer.exe's session) "
                         "(or BC_GUEST_RUN_AS)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("click")
    c.add_argument("--right", action="store_true",
                   help="press the right mouse button instead of the left")
    c.add_argument("x", type=_nonneg)
    c.add_argument("y", type=_nonneg)
    w = sub.add_parser("scroll")
    w.add_argument("x", type=_nonneg)
    w.add_argument("y", type=_nonneg)
    w.add_argument("notches", type=_nonneg, help="wheel notches")
    w.add_argument("--up", action="store_true",
                   help="scroll up (default: down)")
    t = sub.add_parser("type")
    t.add_argument("text", nargs="?", default=None)
    t.add_argument("--stdin", action="store_true",
                   help="read the text from stdin (a password never goes "
                        "on a command line)")
    k = sub.add_parser("key")
    k.add_argument("name")
    f = sub.add_parser("text-file")
    f.add_argument("path")
    sc = sub.add_parser("screenshot")
    sc.add_argument("path")
    cl = sub.add_parser("close")
    cl.add_argument("name")
    sub.add_parser("close-foreign")
    args = ap.parse_args(argv)
    if args.cmd == "type":
        if args.stdin == (args.text is not None):
            ap.error("type takes TEXT or --stdin, not both and not neither")
        if args.stdin:
            args.text = sys.stdin.read().rstrip("\r\n")
    return args


# CONTRACT: kind + operands -> PowerShell for the user session (text only as base64)
def build_script(kind, x=0, y=0, keys=None, text="", path="", right=False,
                 name="", notches=0):
    fin = "  # nothing to clean up"
    if kind == "click":
        body = (BODY_CLICK.replace("@X@", str(x)).replace("@Y@", str(y))
                .replace("@RIGHT@", "$true" if right else "$false"))
    elif kind == "scroll":
        body = (BODY_SCROLL.replace("@X@", str(x)).replace("@Y@", str(y))
                .replace("@NOTCHES@", str(notches)))
    elif kind == "close":
        body = BODY_CLOSE.replace("@NAME@", G.ps_quote(name))
    elif kind == "close-foreign":
        body = BODY_CLOSE_FOREIGN
    elif kind == "key":
        pairs = ",".join(f"'{vk}:{int(e)}'" for vk, e in keys)
        body = BODY_KEY.replace("@KEYS@", pairs)
        fin = FINALLY_KEY
    elif kind == "type":
        b64 = base64.b64encode(text.encode("utf-16-le")).decode()
        body = BODY_TYPE.replace("@B64@", b64)
    elif kind == "text":
        b64 = base64.b64encode(text.encode("utf-16-le")).decode()
        body = BODY_TEXT.replace("@B64@", b64)
    elif kind == "text-file":
        body = BODY_FILE.replace("@PATH@", G.ps_quote(path))
        fin = FINALLY_FILE.replace("@PATH@", G.ps_quote(path))
    else:
        raise G.GuestError(f"unknown command {kind}")
    return (SCRIPT.replace("@S1TEMP@", G.SESSION1_TEMP_PS)
            .replace("@REP@", G.REP_PS).replace("@USERSESSIONREP@", G.USER_SESSION_REP_PS)
            .replace("@KIND@", G.ps_quote(kind))
            .replace("@BODY@", body).replace("@FINALLY@", fin)
            .replace("@CSHARP@", guest_csharp.preamble(INP_CS, "Inp")))


# CONTRACT: pid -> per-run scheduled task name (concurrent runs do not collide)
def task_name(pid=None):
    return f"{TASK}-{os.getpid() if pid is None else pid}"


# CONTRACT: PNG bytes -> (ok, text) from the signature and size only
def check_png(blob):
    if blob[:8] != b"\x89PNG\r\n\x1a\n":
        return False, "the screenshot is not a PNG"
    if len(blob) < 1000:
        return False, f"the screenshot is only {len(blob)} bytes"
    return True, f"screenshot {len(blob)} bytes"


# START_SCREENSHOT
# purpose: Save one frame of the guest's screen as PNG on the host.
# input: path - host file to write
# output: (ok, one-line text); no window and no user-session task is involved
# sideEffects: [runs sudo virsh screenshot; writes the file; removes it when
#   the content is not a PNG]
# tags: [io]
def screenshot(path):
    out = subprocess.run(
        ["sudo", "/usr/bin/virsh", "screenshot", G.domain(), "--file", path],
        capture_output=True, text=True, timeout=60)
    if out.returncode != 0:
        raise G.GuestError("virsh screenshot: " + out.stderr.strip()[-200:])
    with open(path, "rb") as fh:
        ok, text = check_png(fh.read())
    if not ok:
        os.unlink(path)
    return ok, text
# END_SCREENSHOT


# CONTRACT: report text -> {key: value}; an EXCEPTION line is kept under
# key EXCEPTION (value = message), the END line under key END
def parse(report):
    kv = {}
    for line in report.splitlines():
        if line.startswith("EXCEPTION"):
            # the message may hold no "=": keep the line under its own key
            kv["EXCEPTION"] = line[len("EXCEPTION"):].lstrip(": ").strip()
        elif line.startswith("ADDTYPE"):
            # Add-Type's own message; the last one (the retry) wins
            kv["ADDTYPE"] = line[len("ADDTYPE"):].lstrip(": ").strip()
        elif line.strip() == "END":
            kv["END"] = ""
        elif "=" in line:
            k, v = line.split("=", 1)
            kv[k.strip()] = v.strip()
    return kv


# CONTRACT: (kind, report kv, host-known length) -> (ok, text); never the text
def judge(kind, kv, length):
    dropped = G.report_drops("\n".join(f"{k}={v}" for k, v in kv.items()))
    if dropped:
        return False, f"session-1 report lost {dropped} line(s) (REP-DROPPED)"
    if "EXCEPTION" in kv:
        text = "session-1 script raised: " + kv["EXCEPTION"][:200]
        if "ADDTYPE" in kv:
            text += " (Add-Type failed: " + kv["ADDTYPE"][:300] + ")"
        return False, text
    if not G.in_user_session(kv.get("session"), kv.get("usersession")):
        # key names only: a value may be typed text or file content
        return False, (f"input script ran in session {kv.get('session')}, "
                       f"not the user session {kv.get('usersession') or '?'} "
                       f"(report keys: {', '.join(kv)})")
    sent, exp = kv.get("sent"), kv.get("expected")
    if kind == "close-foreign":
        left = [e for e in _foreign(kv) if e.endswith(":left")]
        if kv.get("left") not in ("0", None) or left:
            names = ", ".join(left) or f"{kv.get('left')} process(es)"
            return False, f"foreign window(s) still open: {names}"
        if kv.get("left") is None or exp is None:
            return False, "close-foreign report has no left/expected"
        return True, verdict(kind, kv, length)
    if kind == "close":
        if exp == "0":
            return False, "no running process with that name"
        if kv.get("left") != "0":
            return False, (f"{kv.get('left')} process(es) still running "
                           "after close; last exit stage: "
                           f"{kv.get('exitstage') or 'none'}")
        return True, verdict(kind, kv, length)
    if sent is None or sent != exp:
        return False, f"SendInput accepted {sent} of {exp} events"
    if kind == "text-file":
        length = kv.get("length", length)
        if kv.get("deleted") != "1":
            return False, "typed, but the guest file could not be deleted"
    return True, verdict(kind, kv, length)


# CONTRACT: kv -> ["name:pid:closed|killed|left", ...] from the foreign= line
def _foreign(kv):
    return [e for e in kv.get("foreign", "").split(",") if e]


# CONTRACT: (kind, kv, length) -> summary text without any typed content
def verdict(kind, kv, length):
    n = f"{kv.get('sent')}/{kv.get('expected')} events"
    if kind in ("type", "text-file"):
        extra = ", file deleted" if kind == "text-file" else ""
        return f"{kind} {length} characters, {n}{extra}"
    if kind == "close-foreign":
        got = _foreign(kv)
        return ("closed foreign windows: " + ", ".join(got) if got
                else "no foreign windows")
    if kind == "close":
        return f"closed {kv.get('sent')} of {kv.get('expected')} process(es)"
    return f"{kind} sent, {n}"


# CONTRACT: -> one-line process table of the guest, or why it is unavailable
def _diagnose():
    try:
        _, text = G.guest_ps(DIAG_PS, timeout=40)
    except Exception as exc:   # the diagnosis must not hide the FAIL
        return f"diagnosis unavailable: {exc}"
    return " | ".join(text.split("\n")).replace("\r", "")[-1500:]


# START_SESSION_REPORT
# purpose: Start the user-session task, wait for its report, and always remove
#   the guest script (it carries the typed text) and the scratch directory,
#   then check that both are gone.
# input: start_ps - PowerShell that starts the task; out, script - guest paths
# output: report text; GuestError "cleanup <path>" when a file is still there
# sideEffects: [guest task, guest files; deletes the task and both paths]
# tags: [io]
def _ms(t0):
    return int((time.monotonic() - t0) * 1000)


# Report wait: seconds the guest report may take, and the host-side limit of
# the one request that waits for it and cleans up (the worker's own limit is
# 10 s under it): 90 s of waiting plus the cleanup, never less than before.
REPORT_WAIT = 90
WAIT_REQUEST_TIMEOUT = 120
# Host-side poll sleeps (worker off): the first looks come early, a click is
# done within a few hundred ms, then it settles at 1 s as before.
POLL_STEPS = (0.15, 0.15, 0.2, 0.25, 0.3, 0.4, 0.5, 0.75)


def _poll_sleep(n):
    return POLL_STEPS[n] if n < len(POLL_STEPS) else 1.0


def _start_call(start_ps):
    try:
        return W.ps(start_ps, 120)
    except G.GuestError as exc:
        if "did not finish" not in str(exc):
            raise
        raise G.GuestError(f"{exc}; the START call hung before any "
                           f"input was sent; guest processes: "
                           f"{_diagnose()}")


# CONTRACT: START output text -> "prep=.. ru=.. create=.. run=.." (guest-side ms of the START's parts) or "-"
def start_parts(text):
    m = re.search(r"^startms: (prep=\d+ ru=\d+ create=\d+ run=\d+)\s*$", text or "", re.M)
    return m.group(1) if m else "-"


def _check_start(rc, text):
    if rc == 7:
        raise G.GuestError(G.NO_SESSION1_USER)
    if rc != 0:
        raise G.GuestError(f"could not start the session-1 task "
                           f"({rc}): {text.strip()[-300:]}")


def session_report(start_ps, out, script, blob=None, secret=True, fast=None):
    """Run the START, wait for the report, clean up; returns the report text.

    With the run's guest worker on (the scenario's setting) the whole job is
    two worker requests instead of ~10 guest calls: START with the script file
    written inside it, then ONE request that polls report.txt in the guest
    (50 ms) and, when it has END or after the same 90 s, returns the report and
    runs the one-call cleanup. Without the worker (or fast=False) it is the
    step-by-step host loop.
    """
    if fast is None:
        fast = W.enabled()
    return (_session_report_fast if fast else _session_report_steps)(
        start_ps, out, script, blob, secret)


# CONTRACT: bytes -> PowerShell that writes them to the guest path and stops
#   with `exit 6` (a failed write) before anything else runs; the request's
#   sha256 (guest_worker) is the integrity check the read-back used to be
def _write_prefix(script, blob):
    q = G.ps_quote(script)
    b64 = base64.b64encode(blob).decode()
    return (f"try {{ [IO.File]::WriteAllBytes({q}, "
            f"[Convert]::FromBase64String('{b64}')) }}\n"
            f"catch {{ Write-Output ('WRITEFAIL ' + $_.Exception.Message); "
            f"exit 6 }}\n"
            f"if ((Get-Item -LiteralPath {q}).Length -ne {len(blob)}) "
            f"{{ Write-Output 'WRITEFAIL size'; exit 6 }}\n")


# CONTRACT: out -> PowerShell run in the guest: waits (50 ms looks, REPORT_WAIT
#   s) until report.txt ends with END, prints BCPOLLS, the report as BCREP64
#   lines, BCREPEND, then the one-call cleanup of _scrub_fast_ps
def _wait_scrub_ps(out, script):
    rf = G.ps_quote(out + "\\report.txt")
    return (
        f"$rf = {rf}\n"
        "$sw = [Diagnostics.Stopwatch]::StartNew()\n"
        "$polls = 0\n$bytes = $null\n"
        f"while ($sw.Elapsed.TotalSeconds -lt {REPORT_WAIT}) {{\n"
        "  $polls++\n"
        "  try {\n"
        "    $fs = [IO.File]::Open($rf, 'Open', 'Read', 'ReadWrite,Delete')\n"
        "    try { $ms = New-Object IO.MemoryStream; $fs.CopyTo($ms); "
        "$bytes = $ms.ToArray() } finally { $fs.Close() }\n"
        "    if ([Text.Encoding]::UTF8.GetString($bytes) -match 'END\\s*$') "
        "{ break }\n"
        "  } catch { }\n"
        "  Start-Sleep -Milliseconds 50\n"
        "}\n"
        "Write-Output ('BCPOLLS ' + $polls)\n"
        "if ($bytes -ne $null) { $b64 = [Convert]::ToBase64String($bytes); "
        "for ($i = 0; $i -lt $b64.Length; $i += 2000) { "
        "Write-Output ('BCREP64 ' + $b64.Substring($i, "
        "[Math]::Min(2000, $b64.Length - $i))) } }\n"
        "Write-Output 'BCREPEND'\n"
        + _scrub_fast_ps(out, script))


# CONTRACT: answer of _wait_scrub_ps -> (report text, polls, finished, the
#   cleanup lines); finished is False when BCREPEND never came
def _split_wait_reply(text):
    chunks, polls, finished, rest = [], 0, False, []
    for ln in text.splitlines():
        ln = ln.rstrip("\r")
        if ln.startswith("BCREP64 "):
            chunks.append(ln[8:].strip())
        elif ln.startswith("BCPOLLS "):
            polls = int(ln[8:].strip() or 0) if ln[8:].strip().isdigit() else 0
        elif ln == "BCREPEND":
            finished = True
        else:
            rest.append(ln)
    try:
        report = base64.b64decode("".join(chunks), validate=True).decode(
            "utf-8-sig", "replace")
    except ValueError:
        report, finished = "", False
    return report, polls, finished, "\n".join(rest)


def _session_report_fast(start_ps, out, script, blob, secret):
    report, polls, scrub_text = "", 0, None
    ph = {"write": 0, "start": "-", "wait": "-", "scrub": "-", "parts": "-",
          "wparts": "-"}
    try:
        t0 = time.monotonic()
        try:
            first = start_ps if blob is None else (
                _write_prefix(script, blob) + start_ps)
            rc, text = _start_call(first)
        finally:
            ph["start"] = _ms(t0)   # the script write is inside it
            ph["parts"] = start_parts(text) if rc == 0 else "-"
            ph["wparts"] = W.parts_text()
        if rc == 6:
            raise G.GuestError(f"write {script}: {text.strip()[-300:]}")
        _check_start(rc, text)
        t0 = time.monotonic()
        try:
            rc, text = W.ps(_wait_scrub_ps(out, script), WAIT_REQUEST_TIMEOUT)
        finally:
            ph["wait"] = _ms(t0)    # report wait and cleanup, one request
        report, polls, finished, scrub_text = _split_wait_reply(text)
        if not finished:
            scrub_text = None
            raise G.GuestError(f"report wait request did not complete "
                               f"(rc {rc}): {text.strip()[-200:]}")
    finally:
        try:
            t0 = time.monotonic()
            try:
                left = scrub_guest(out, script, secret=secret,
                                   fast_text=scrub_text)
            finally:
                ph["scrub"] = _ms(t0)
            if left:
                raise G.GuestError("cleanup " + left)
        finally:
            print(f"phases: write={ph['write']} start={ph['start']} "
                  f"wait={ph['wait']} polls={polls} scrub={ph['scrub']} "
                  f"start_parts: {ph['parts']} worker: {ph['wparts']}",
                  file=sys.stderr, flush=True)
    return report


def _session_report_steps(start_ps, out, script, blob, secret):
    report = ""
    ph = {"write": "-", "start": "-", "wait": "-", "scrub": "-"}
    polls = 0
    try:
        t0 = time.monotonic()
        try:
            if blob is not None:
                # inside the guard: a write that fails half way leaves a file
                G.guest_write(script, blob)
        finally:
            ph["write"] = _ms(t0) if blob is not None else 0
        t0 = time.monotonic()
        try:
            rc, text = _start_call(start_ps)
        finally:
            ph["start"] = _ms(t0)
        _check_start(rc, text)
        t0 = time.monotonic()
        try:
            limit = time.time() + REPORT_WAIT
            while time.time() < limit:
                time.sleep(_poll_sleep(polls))
                polls += 1
                try:
                    report = G.guest_read(out + "\\report.txt").decode(
                        "utf-8-sig", "replace")
                except G.GuestError:
                    continue
                if report.rstrip().endswith("END"):
                    break
        finally:
            ph["wait"] = _ms(t0)
    finally:
        try:
            t0 = time.monotonic()
            try:
                left = scrub_guest(out, script, secret=secret)
            finally:
                ph["scrub"] = _ms(t0)
            if left:
                raise G.GuestError("cleanup " + left)
        finally:
            print(f"phases: write={ph['write']} start={ph['start']} "
                  f"wait={ph['wait']} polls={polls} scrub={ph['scrub']}",
                  file=sys.stderr, flush=True)
    return report
# END_SESSION_REPORT


# START_OWN_HOLDERS
# purpose: Pick, from a process listing, the powershell processes whose
#   command line names one of the run's own exact guest paths. Nothing else
#   qualifies: not another powershell, not cmd/conhost, not a process of a
#   neighbouring run whose path only starts with the same text (input1 vs
#   input12).
# input: procs - [(pid:int, name:str, cmdline:str)]; paths - guest paths
# output: [(pid, name)] in listing order
# sideEffects: none
# tags: [pure]
_SHELLS = ("powershell.exe", "pwsh.exe", "powershell", "pwsh")


def own_holders(procs, paths):
    pats = [re.compile(r"(?<![\w\\/.-])" + re.escape(p) + r"(?!\w)",
                       re.IGNORECASE) for p in paths]
    return [(pid, name) for pid, name, cl in procs
            if name.lower() in _SHELLS and any(r.search(cl) for r in pats)]
# END_OWN_HOLDERS


def _parse_procs(text):
    procs = []
    for line in text.splitlines():
        parts = line.rstrip("\r").split("\t", 3)
        if len(parts) == 4 and parts[0] == "PROC" and parts[1].isdigit():
            procs.append((int(parts[1]), parts[2], parts[3]))
    return procs


_LIST_PROCS = (
    "Get-CimInstance Win32_Process | ForEach-Object {\n"
    "  if ($_.CommandLine) { 'PROC' + [char]9 + $_.ProcessId + [char]9 + "
    "$_.Name + [char]9 + ($_.CommandLine -replace '[\\r\\n\\t]', ' ') }\n"
    "}\n")


def _list_procs():
    rc, text = G.guest_ps(_LIST_PROCS + "'CHECKED'\n", timeout=90)
    if "CHECKED" not in text:
        raise G.GuestError("process list not confirmed")
    return _parse_procs(text)


# START_SCRUB_ONCE
# purpose: One cleanup pass. Fast path, one guest call: end and delete the
#   scheduled task and try to delete the two paths once, then report which
#   are LEFT; nothing left means done. Only when something is LEFT: stop the
#   powershell processes that name the run's own exact paths (and only
#   those), delete the two paths with retries, then look again.
# input: out, script - guest paths
# output: ([left paths], [(pid, name) still naming a left path])
# sideEffects: [guest task, guest powershell holders (slow path only), guest
#   files removed]
# tags: [io]
def _left_check_ps(out_, script_):
    return (f"foreach ($p in {G.ps_quote(out_)}, {G.ps_quote(script_)}) {{\n"
            "  if (Test-Path -LiteralPath $p) { 'LEFT ' + $p }\n"
            "}\n"
            "'CHECKED'\n")


def _scrub_fast_ps(out, script):
    """The one-call cleanup: end and delete the task, delete both paths once,
    report which are LEFT, then CHECKED."""
    return (f"$null = schtasks /End /TN {task_name()} 2>&1\n"
            f"$null = schtasks /Delete /TN {task_name()} /F 2>&1\n"
            f"Remove-Item -Recurse -Force {G.ps_quote(out)}, "
            f"{G.ps_quote(script)} -ErrorAction SilentlyContinue\n"
            + _left_check_ps(out, script))


def _scrub_once(out, script, fast_text=None):
    # fast_text: the answer of _scrub_fast_ps when the caller already ran it
    # (inside the wait request of the single-request session path)
    if fast_text is None:
        rc, fast_text = W.ps(_scrub_fast_ps(out, script), 90)
    text = fast_text
    if "CHECKED" not in text:
        raise G.GuestError("task end not confirmed")
    if not any(ln.startswith("LEFT ") for ln in text.splitlines()):
        return [], []
    holders = own_holders(_list_procs(), [out, script])
    if holders:
        ids = ",".join(str(pid) for pid, _ in holders)
        G.guest_ps(f"Stop-Process -Id {ids} -Force "
                   "-ErrorAction SilentlyContinue\n'CHECKED'\n", timeout=90)
    rc, text = G.guest_ps(
        f"foreach ($t in 1..40) {{\n"
        f"Remove-Item -Recurse -Force {G.ps_quote(out)}, "
        f"{G.ps_quote(script)} -ErrorAction SilentlyContinue\n"
        f"if (-not ((Test-Path -LiteralPath {G.ps_quote(out)}) -or "
        f"(Test-Path -LiteralPath {G.ps_quote(script)}))) {{ break }}\n"
        f"Start-Sleep -Milliseconds 500 }}\n"
        + _left_check_ps(out, script), timeout=90)
    if "CHECKED" not in text:
        raise G.GuestError("cleanup not confirmed")
    left = [ln[5:].strip() for ln in text.splitlines()
            if ln.startswith("LEFT ")]
    still = []
    if left:
        try:   # best effort: the pid is for the report only
            still = own_holders(_list_procs(), [out, script])
        except (G.GuestError, subprocess.TimeoutExpired):
            pass
    return left, still
# END_SCRUB_ONCE


# START_SCRUB_GUEST
# purpose: Delete the run's own two guest paths. Before deleting, stop the
#   powershell processes whose command line names exactly those paths (a
#   hung one keeps a handle on input<N>.ps1 and Remove-Item fails); no other
#   process is touched. A path still present afterwards is a FAIL only when
#   it may hold a secret: the script file of a run that typed text (the
#   password) or sent a file path. The scratch directory (the report) and
#   the script of a click/key/scroll/close run carry none, so there the left
#   path is a cleanup warning on stderr naming the holder pid.
# input: out, script - guest paths; secret - the script may hold a secret
#   (default True: strict)
# output: "" when clean or only warned, else the first secret-bearing path
#   still present, suffixed " held-by=<name:pid,...>" when known (or the
#   script when the check itself failed twice); never the file content
# sideEffects: [guest helper processes, guest task and files removed]
# tags: [io]
def scrub_guest(out, script, again=False, secret=True, fast_text=None):
    try:
        left, holders = _scrub_once(out, script, fast_text)
    except (G.GuestError, subprocess.TimeoutExpired):
        return script if again else scrub_guest(out, script, again=True,
                                                secret=secret)
    suffix = (" held-by=" + ",".join(f"{n}:{p}" for p, n in holders)
              if holders else "")
    fail = ""
    for path in left:
        if (secret and path == script) or path not in (out, script):
            fail = fail or path + suffix
        else:
            print(f"cleanup-warning: {path} still present{suffix}",
                  file=sys.stderr)
    return fail
# END_SCRUB_GUEST


# CONTRACT: (out, script, grant) -> START PowerShell of the user-session task
def start_ps(out, script, grant=""):
    return (START.replace("@S1TEMPPREP@", G.SESSION1_TEMP_PREP)
            .replace("@SESSION1RU@", G.SESSION1_RU)
            .replace("@SCHHELPER@", G.SCHTASKS_HELPER)
            .replace("@TASK@", task_name())
            .replace("@SCRIPT@", script)
            .replace("@OUTQ@", G.ps_quote(out))
            .replace("@SCRIPTQ@", G.ps_quote(script))
            .replace("@GRANTFILE@", grant))


# CONTRACT: report text -> None, or GuestError when a read-only text run
#   did not complete in the user session
def check_text_report(report):
    G.check_no_drops(report)
    lines = [ln.strip() for ln in report.splitlines()]
    if "END" not in lines:
        raise G.GuestError("session-1 script did not finish; report so "
                           "far: " + report.replace("\n", " | ")[-300:])
    addtype = "".join(" (Add-Type failed: " + ln[len("ADDTYPE"):].lstrip(": ")[:300] + ")"
                      for ln in report.splitlines()
                      if ln.startswith("ADDTYPE"))
    for ln in report.splitlines():
        if ln.startswith("EXCEPTION"):
            raise G.GuestError("session-1 script raised: " + ln[:200] + addtype)
    if not G.in_user_session(G.report_value(lines, "session"),
                             G.report_value(lines, "usersession")):
        raise G.GuestError("script ran outside the user session: "
                           + report.replace("\n", " | ")[:200])


# START_RUN_SESSION1_TEXT
# purpose: Run a read-only PowerShell text in the guest's interactive session
#   1 (where the app and its UI Automation tree are; the agent's own session
#   0 sees an empty desktop) and return what it printed. Same scheduled task,
#   same START, same report/scrub path as the input verbs; nothing is sent.
# input: script - PowerShell text with no secret in it
# output: (0, report text: its output lines, then session/END lines)
# sideEffects: [guest task and scratch files, all removed afterwards]
# tags: [io]
def run_session1_text(script):
    out = scratch_base()
    path = out + ".ps1"
    with G.exec_kind("uia"):   # the step meter splits guest calls into input and UIA reads
        G.guest_mkdirs(G.guest_tmp())
        text = build_script("text", text=script).replace("@OUT@", G.ps_quote(out))
        report = session_report(start_ps(out, path), out, path,
                                blob=b"\xef\xbb\xbf" + text.encode("utf-8"),
                                secret=False)
    check_text_report(report)
    return 0, report
# END_RUN_SESSION1_TEXT


def main():
    args = parse_args(sys.argv[1:])
    G._exec_kind[0] = "input"   # this process is the input tool: its guest calls count as input
    # a terminate signal must unwind through the guest cleanup too
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))

    def go():
        if args.cmd == "screenshot":
            return screenshot(args.path)
        if args.cmd == "close" and not (args.name and all(
                c.isalnum() or c in "_.-" for c in args.name)):
            raise G.GuestError("process name must be letters, digits, _ . -")
        kw, length, grant = {}, 0, ""
        if args.cmd == "click":
            kw = dict(x=args.x, y=args.y, right=args.right)
        elif args.cmd == "scroll":
            kw = dict(x=args.x, y=args.y,
                      notches=args.notches if args.up else -args.notches)
        elif args.cmd == "close":
            kw = dict(name=args.name[:-4] if args.name.lower().endswith(".exe")
                      else args.name)
        elif args.cmd == "close-foreign":
            kw = {}
        elif args.cmd == "key":
            kw = dict(keys=parse_key(args.name))
        elif args.cmd == "type":
            kw = dict(text=args.text)
            length = len(args.text)
        else:
            kw = dict(path=args.path)
            rc, text = G.guest_ps(PRECHECK_FILE.replace(
                "@PATH@", G.ps_quote(args.path)), timeout=120)
            if "NOFILE" in text:
                raise G.GuestError(f"{args.path} does not exist in the guest")
            grant = ("$null = icacls " + G.ps_quote(args.path) +
                     " /grant '*S-1-5-32-545:M'")
        out = scratch_base()
        script = out + ".ps1"
        G.guest_mkdirs(G.guest_tmp())
        text = build_script(args.cmd, **kw).replace("@OUT@", G.ps_quote(out))
        report = session_report(
            start_ps(out, script, grant), out, script,
            blob=b"\xef\xbb\xbf" + text.encode("utf-8"),
            secret=args.cmd in ("type", "text-file"))
        if "END" not in report.split():
            raise G.GuestError("session-1 script did not finish; report so "
                               "far: " + report.replace("\n", " | ")[-300:])
        return judge(args.cmd, parse(report), length)

    G.run(NAME, go)


if __name__ == "__main__":
    main()
