#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_INPUT_MODULE
# MODULE: guest_input.py
# purpose: Send real mouse and keyboard input to the guest's interactive
#   session 1 through user32 SendInput, and report one line.
# intent: Like guest_launch, session 1 is reachable only through a scheduled
#   task for the logged-on account (/IT). Typed text never goes into the
#   verdict (only its length); `text-file` types a guest file and deletes it,
#   so a password does not travel on a command line or into a log.
# input:
#   click X Y | type TEXT | key NAME | text-file GUEST_PATH
#   --run-as or BC_GUEST_RUN_AS: DOMAIN\user logged on in session 1
#   BC_GUEST_DOMAIN: env, required
# output:
#   one line `OK guest_input: ...` or `FAIL guest_input: <reason>`; exit 0/1
# sideEffects:
#   - moves the mouse, clicks and presses keys in session 1
#   - creates and deletes the scheduled task bc-guest-input and its scratch
#   - text-file deletes the given guest file
# usedBy: [operators, build runners]
# END_GUEST_INPUT_MODULE
"""Real input into the guest's session 1.

  guest_input.py click X Y        left click at screen pixel X,Y
  guest_input.py type TEXT        Unicode text (KEYEVENTF_UNICODE)
  guest_input.py key NAME         Enter, Tab, Escape, Backspace, Delete,
                                  arrows, Home/End/PageUp/PageDown, F1..F12,
                                  letters/digits, with Ctrl+/Alt+/Shift+/Win+
  guest_input.py text-file PATH   type the file's content, then delete it
"""
import argparse
import base64
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

NAME = "guest_input"
TASK = "bc-guest-input"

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

SCRIPT = r"""
$ErrorActionPreference = 'Continue'
$kind = @KIND@
$out = @OUT@
$rf = Join-Path $out 'report.txt'
function Rep($s) {
  foreach ($try in 1..30) {
    try { [IO.File]::AppendAllText($rf, ([string]$s) + "`r`n", [Text.Encoding]::UTF8); return }
    catch { Start-Sleep -Milliseconds 100 }
  }
}
Add-Type @'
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
  public static uint Click(int x, int y) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(150);
    uint n = SendInput(1, new INPUT[] { Mouse(x, y, 0x8000 | 0x01 | 0x02) }, Size());
    System.Threading.Thread.Sleep(60);
    n += SendInput(1, new INPUT[] { Mouse(x, y, 0x8000 | 0x01 | 0x04) }, Size());
    Expected = 2;
    return n;
  }
  static INPUT Key(ushort vk, ushort scan, uint flags) {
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
}
'@
try {
  [void][Inp]::SetProcessDPIAware()
  Rep ('session=' + (Get-Process -Id $PID).SessionId)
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
  $sent = [Inp]::Click($x, $y)"""

BODY_KEY = r"""  $pairs = @(@KEYS@)
  $vks = @($pairs | ForEach-Object { [int]($_ -split ':')[0] })
  $ext = @($pairs | ForEach-Object { [int]($_ -split ':')[1] })
  $sent = [Inp]::Press($vks, $ext)"""

BODY_TYPE = r"""  $s = [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String('@B64@'))
  Rep ('length=' + $s.Length)
  $sent = [Inp]::Type($s)"""

BODY_FILE = r"""  $f = @PATH@
  $s = [IO.File]::ReadAllText($f)
  if ($s.EndsWith("`r`n")) { $s = $s.Substring(0, $s.Length - 2) }
  elseif ($s.EndsWith("`n")) { $s = $s.Substring(0, $s.Length - 1) }
  Rep ('length=' + $s.Length)
  $sent = [Inp]::Type($s)
  $s = $null"""

FINALLY_FILE = r"""  Remove-Item -LiteralPath @PATH@ -Force -ErrorAction SilentlyContinue
  Rep ('deleted=' + [int](-not (Test-Path -LiteralPath @PATH@)))"""

PRECHECK_FILE = r"""
if (-not (Test-Path -LiteralPath @PATH@ -PathType Leaf)) { Write-Output 'NOFILE' }
"""

START = r"""
$tn = 'bc-guest-input'
New-Item -ItemType Directory -Force -Path @OUTQ@ | Out-Null
$null = icacls @OUTQ@ /grant '*S-1-5-32-545:(OI)(CI)M'
$null = icacls @SCRIPTQ@ /grant '*S-1-5-32-545:R'
@GRANTFILE@
$null = schtasks /Delete /TN $tn /F 2>&1
$cmd = 'powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File @SCRIPT@'
$r = schtasks /Create /TN $tn /TR $cmd /SC ONCE /ST 23:59 /RU @RUNAS@ /IT /RL HIGHEST /F 2>&1 | Out-String
Write-Output $r
if ($LASTEXITCODE -ne 0) { exit 4 }
$r = schtasks /Run /TN $tn 2>&1 | Out-String
Write-Output $r
if ($LASTEXITCODE -ne 0) { exit 5 }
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
                    help="DOMAIN\\user logged on in session 1 "
                         "(or BC_GUEST_RUN_AS)")
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("click")
    c.add_argument("x", type=_nonneg)
    c.add_argument("y", type=_nonneg)
    t = sub.add_parser("type")
    t.add_argument("text")
    k = sub.add_parser("key")
    k.add_argument("name")
    f = sub.add_parser("text-file")
    f.add_argument("path")
    return ap.parse_args(argv)


# CONTRACT: kind + operands -> PowerShell for session 1 (text only as base64)
def build_script(kind, x=0, y=0, keys=None, text="", path=""):
    fin = "  # nothing to clean up"
    if kind == "click":
        body = BODY_CLICK.replace("@X@", str(x)).replace("@Y@", str(y))
    elif kind == "key":
        pairs = ",".join(f"'{vk}:{int(e)}'" for vk, e in keys)
        body = BODY_KEY.replace("@KEYS@", pairs)
    elif kind == "type":
        b64 = base64.b64encode(text.encode("utf-16-le")).decode()
        body = BODY_TYPE.replace("@B64@", b64)
    elif kind == "text-file":
        body = BODY_FILE.replace("@PATH@", G.ps_quote(path))
        fin = FINALLY_FILE.replace("@PATH@", G.ps_quote(path))
    else:
        raise G.GuestError(f"unknown command {kind}")
    return (SCRIPT.replace("@KIND@", G.ps_quote(kind))
            .replace("@BODY@", body).replace("@FINALLY@", fin))


# CONTRACT: report text -> {key: value}
def parse(report):
    kv = {}
    for line in report.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            kv[k.strip()] = v.strip()
    return kv


# CONTRACT: (kind, report kv, host-known length) -> (ok, text); never the text
def judge(kind, kv, length):
    if "EXCEPTION" in kv or any(k.startswith("EXCEPTION") for k in kv):
        return False, "session-1 script raised: " + str(kv)[:200]
    if kv.get("session") != "1":
        return False, f"input script ran in session {kv.get('session')}, not 1"
    sent, exp = kv.get("sent"), kv.get("expected")
    if sent is None or sent != exp:
        return False, f"SendInput accepted {sent} of {exp} events"
    if kind == "text-file":
        length = kv.get("length", length)
        if kv.get("deleted") != "1":
            return False, "typed, but the guest file could not be deleted"
    return True, verdict(kind, kv, length)


# CONTRACT: (kind, kv, length) -> summary text without any typed content
def verdict(kind, kv, length):
    n = f"{kv.get('sent')}/{kv.get('expected')} events"
    if kind in ("type", "text-file"):
        extra = ", file deleted" if kind == "text-file" else ""
        return f"{kind} {length} characters, {n}{extra}"
    return f"{kind} sent, {n}"


def main():
    args = parse_args(sys.argv[1:])

    def go():
        if not args.run_as:
            raise G.GuestError("no account for session 1: pass --run-as "
                               "DOMAIN\\user or set BC_GUEST_RUN_AS")
        kw, length, grant = {}, 0, ""
        if args.cmd == "click":
            kw = dict(x=args.x, y=args.y)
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
        out = G.guest_tmp() + f"\\input{os.getpid()}"
        script = out + ".ps1"
        G.guest_mkdirs(G.guest_tmp())
        text = build_script(args.cmd, **kw).replace("@OUT@", G.ps_quote(out))
        G.guest_write(script, b"\xef\xbb\xbf" + text.encode("utf-8"))
        report = ""
        try:
            rc, text = G.guest_ps(
                START.replace("@SCRIPT@", script)
                .replace("@OUTQ@", G.ps_quote(out))
                .replace("@SCRIPTQ@", G.ps_quote(script))
                .replace("@GRANTFILE@", grant)
                .replace("@RUNAS@", G.ps_quote(args.run_as)), timeout=120)
            if rc != 0:
                raise G.GuestError(f"could not start the session-1 task "
                                   f"({rc}): {text.strip()[-300:]}")
            limit = time.time() + 90
            while time.time() < limit:
                time.sleep(2)
                try:
                    report = G.guest_read(out + "\\report.txt").decode(
                        "utf-8-sig", "replace")
                except G.GuestError:
                    continue
                if report.rstrip().endswith("END"):
                    break
        finally:
            G.guest_ps("$null = schtasks /Delete /TN bc-guest-input /F 2>&1\n"
                       f"Remove-Item -Recurse -Force {G.ps_quote(out)}, "
                       f"{G.ps_quote(script)} -ErrorAction SilentlyContinue\n",
                       timeout=60)
        if "END" not in report.split():
            raise G.GuestError("session-1 script did not finish; report so "
                               "far: " + report.replace("\n", " | ")[-300:])
        return judge(args.cmd, parse(report), length)

    G.run(NAME, go)


if __name__ == "__main__":
    main()
