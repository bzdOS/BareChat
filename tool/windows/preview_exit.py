#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_PREVIEW_EXIT_MODULE
# MODULE: preview_exit.py
# purpose: Measure whether the room-list preview (the core's latest_event) of a
#   message survives a process end WITHOUT barechat_destroy, on the Windows
#   release core. Hypothesis: Alt+F4 skips destroy, so the stored latest_event
#   is never persisted and the list shows "no messages yet" after a restart.
# intent: The UI is not driven. The release barechat_core.dll in the guest is
#   called through P/Invoke from PowerShell (the exported functions the app
#   calls). Variant A ends the writer process with barechat_destroy; variant B
#   ends it with [Environment]::Exit(0) and no destroy. A NEW process then
#   opens the same store (barechat_init restores the saved session) and reads
#   barechat_get_rooms BEFORE any sync: no network call is made by the reader.
#   Negative control: the same reader on an empty store directory must report
#   rooms=0, proving it can print an empty preview.
# input: environment (nothing defaulted): STAND_HOMESERVER, STAND_ACCOUNTS_FILE
#   (read only through stand_accounts.sh), BC_CONSOLE_BIN (the peer),
#   BC_GUEST_DOMAIN, PREV_DLL (guest path of the release barechat_core.dll),
#   optional PREV_PAIR (tag of an existing bc_win_wa<tag>/wb<tag> pair)
# output: STAGE lines, a side-by-side table A / B / control, and
#   `OK preview_exit: ...` or `FAIL preview_exit: ...`; exit 0/1.
#   Names and passwords are never printed.
# sideEffects: one peer room per variant, guest dirs under C:\bc-prevexit
#   (removed at the end), the app account logs in on new devices.
# END_PREVIEW_EXIT_MODULE
"""Preview-after-hard-exit measurement; see the module header."""
import os
import re
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(os.path.dirname(os.path.dirname(HERE)), "tool", "scenario"))
import reaction_wire as RW  # noqa: E402
import guest_agent as G  # noqa: E402
import guest_csharp  # noqa: E402
import guest_retention as GR  # noqa: E402

GUEST_DIR = "E:\\bc-prevexit"

PINVOKE_CS = r"""
using System; using System.Runtime.InteropServices; using System.Text;
public static class BC {
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetDllDirectory(string d);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_init(byte[] db, byte[] key);
  [DllImport("barechat_core.dll")] public static extern int barechat_login(IntPtr h, byte[] hs, byte[] u, byte[] p);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_auth_poll(IntPtr h);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_sync(IntPtr h, byte[] since);
  [DllImport("barechat_core.dll")] public static extern int barechat_join_room(IntPtr h, byte[] r);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_send_message(IntPtr h, byte[] r, byte[] j);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_get_rooms(IntPtr h);
  [DllImport("barechat_core.dll")] public static extern int barechat_is_logged_in(IntPtr h);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_last_error(IntPtr h);
  [DllImport("barechat_core.dll")] public static extern void barechat_destroy(IntPtr h);
  public static byte[] B(string s) { if (s == null) return null; var b = Encoding.UTF8.GetBytes(s); var o = new byte[b.Length + 1]; Array.Copy(b, o, b.Length); return o; }
  public static string S(IntPtr p) { if (p == IntPtr.Zero) return ""; int n = 0; while (Marshal.ReadByte(p, n) != 0) n++; var b = new byte[n]; Marshal.Copy(p, b, 0, n); return Encoding.UTF8.GetString(b); }
}
"""

PINVOKE = ("$ErrorActionPreference = 'Stop'\n"
           + guest_csharp.preamble(PINVOKE_CS, "BC") + r"""
[BC]::SetDllDirectory((Split-Path -Parent @DLL@)) | Out-Null
""")

WRITER = PINVOKE + r"""
$h = [BC]::barechat_init([BC]::B(@DB@), $null)
if ($h -eq [IntPtr]::Zero) { 'STAGE init FAIL'; exit 1 }
if ([BC]::barechat_login($h, [BC]::B(@HS@), [BC]::B(@USER@), [BC]::B(@PW@)) -ne 0) { 'STAGE login FAIL start'; exit 1 }
$ok = $false
for ($i = 0; $i -lt 40; $i++) {
  $r = [BC]::S([BC]::barechat_auth_poll($h))
  if ($r -like '*"ok"*') { $ok = $true; break }
  if ($r -like '*"error"*') { 'STAGE login FAIL ' + ($r -replace 'bc_[a-z]*_[a-z0-9]+', 'X'); exit 1 }
  Start-Sleep -Milliseconds 500
}
if (-not $ok) { 'STAGE login FAIL timeout'; exit 1 }
'STAGE login OK'
$null = [BC]::S([BC]::barechat_sync($h, $null))
if ([BC]::barechat_join_room($h, [BC]::B(@ROOM@)) -ne 0) { 'STAGE join FAIL ' + ([BC]::S([BC]::barechat_last_error($h)) -replace 'bc_[a-z]*_[a-z0-9]+', 'X'); exit 1 }
'STAGE join OK'
$null = [BC]::S([BC]::barechat_sync($h, $null))
$m = [BC]::S([BC]::barechat_send_message($h, [BC]::B(@ROOM@), [BC]::B('{"body":"@MARK@"}')))
if ($m -notmatch '"event_id"') { 'STAGE send FAIL ' + $m; exit 1 }
'STAGE send OK'
$seen = $false
for ($i = 0; $i -lt 20 -and -not $seen; $i++) {
  $s = [BC]::S([BC]::barechat_sync($h, $null))
  if ($s -like '*@MARK@*') { $seen = $true }
}
if (-not $seen) { 'STAGE seen FAIL'; exit 1 }
'STAGE seen OK'
if (@HARD@) { 'STAGE exit HARD no-destroy'; [Console]::Out.Flush(); [Environment]::Exit(0) }
[BC]::barechat_destroy($h)
'STAGE exit DESTROY'
exit 0
"""

READER = PINVOKE + r"""
$h = [BC]::barechat_init([BC]::B(@DB@), $null)
if ($h -eq [IntPtr]::Zero) { 'STAGE init FAIL'; exit 1 }
'STAGE logged_in=' + [BC]::barechat_is_logged_in($h)
$j = [BC]::S([BC]::barechat_get_rooms($h))
$rooms = ($j | ConvertFrom-Json)
$n = @($rooms).Count
$hit = ($j -like '*@MARK@*')
'RESULT rooms=' + $n + ' marker_in_latest_event=' + $hit
foreach ($r in @($rooms)) { 'RESULT room latest_event=' + ($r.latest_event | ConvertTo-Json -Compress -Depth 4) }
[BC]::barechat_destroy($h)
exit 0
"""


def fill(script, pairs):
    for k, v in pairs:
        script = script.replace(k, G.ps_quote(v) if k != "@MARK@" and k != "@HARD@" else v)
    return script


def run(script, timeout=150):
    rc, text = GR.run_ps(script, timeout=timeout)
    lines = [re.sub(r"bc_[a-z]*_[a-z0-9]+", "X", ln.strip()) for ln in text.splitlines()
             if ln.startswith(("STAGE", "RESULT"))]
    return rc, lines


def main():
    hs = RW.need("STAND_HOMESERVER")
    acc = RW.need("STAND_ACCOUNTS_FILE")
    RW.need("BC_CONSOLE_BIN")
    RW.need("BC_GUEST_DOMAIN")
    dll = RW.need("PREV_DLL")
    env = dict(os.environ, STAND_USER_PREFIX=RW.USER_PREFIX)
    for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"):
        env.pop(k, None)
        os.environ.pop(k, None)
    tag = os.environ.get("PREV_PAIR", "").strip() or RW.pick_pair(acc)
    ua, ub = "wa" + tag, "wb" + tag
    pw_a, pw_b = RW.secret(env, ua), RW.secret(env, ub)
    os.environ["SCENARIO_DIR"] = tempfile.mkdtemp(prefix="prevx")
    import peer_core as P  # noqa: E402
    b = RW.USER_PREFIX + ub
    me = P.login(b, pw_b, b)
    uid = ((me.get("session") or {}).get("user_id")) or ""
    if not me.get("ok") or ":" not in uid:
        RW.fail("peer login: %s" % str(me.get("error"))[:80])
    domain = uid.split(":", 1)[1]
    G.guest_mkdirs(GUEST_DIR)
    results = {}
    try:
        for name, hard in (("A destroy", False), ("B hard-exit", True)):
            key = name[0]
            r = P.create_room(b, pw_b, b, "prevx%s %d" % (key, int(time.time())))
            if not r.get("ok"):
                RW.fail("peer create-room: %s" % str(r.get("error"))[:80])
            room = r["room_id"]
            inv = P.invite(b, pw_b, b, room, "@%s:%s" % (RW.USER_PREFIX + ua, domain))
            if not inv.get("ok"):
                RW.fail("peer invite: %s" % str(inv.get("error"))[:80])
            store = GUEST_DIR + "\\store" + key
            G.guest_mkdirs(store)
            mark = "prevexit%s%d" % (key.lower(), int(time.time()))
            common = [("@DLL@", dll), ("@DB@", store), ("@HS@", hs), ("@USER@", RW.USER_PREFIX + ua),
                      ("@PW@", pw_a), ("@ROOM@", room), ("@MARK@", mark), ("@HARD@", "$true" if hard else "$false")]
            rc, w = run(fill(WRITER, common))
            print("== writer %s rc=%s" % (name, rc))
            print("\n".join(w))
            if not any(ln.startswith("STAGE seen OK") for ln in w):
                results[name] = ["writer did not reach seen OK"]
                continue
            time.sleep(2)
            rc, rd = run(fill(READER, common))
            print("== reader %s (new process, no sync) rc=%s" % (name, rc))
            print("\n".join(rd))
            results[name] = rd
        # negative control: the same reader on an empty store; the marker never exists there
        empty = GUEST_DIR + "\\storeEmpty"
        G.guest_mkdirs(empty)
        rc, rd = run(fill(READER, [("@DLL@", dll), ("@DB@", empty), ("@MARK@", "nomarker")]))
        print("== reader control (empty store) rc=%s" % rc)
        print("\n".join(rd))
        results["control empty"] = rd
    finally:
        G.guest_ps("Remove-Item -LiteralPath %s -Recurse -Force -ErrorAction SilentlyContinue" % G.ps_quote(GUEST_DIR),
                   timeout=60)
    print("---- side by side (reader before any sync)")
    for name, rd in results.items():
        line = next((ln for ln in rd if ln.startswith("RESULT rooms=")), "no RESULT: " + "; ".join(rd))
        print("%-14s %s" % (name, line))
    a = next((ln for ln in results.get("A destroy", []) if ln.startswith("RESULT rooms=")), "")
    bb = next((ln for ln in results.get("B hard-exit", []) if ln.startswith("RESULT rooms=")), "")
    c = next((ln for ln in results.get("control empty", []) if ln.startswith("RESULT rooms=")), "")
    if not (a and bb and c) or "rooms=0 " not in c + " ":
        RW.fail("incomplete measurement or control did not report an empty list")
    print("OK preview_exit: A_has_marker=%s B_has_marker=%s" % (
        "True" in a, "True" in bb))


if __name__ == "__main__":
    main()
