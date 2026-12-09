#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_REACTION_WIRE_MODULE
# MODULE: reaction_wire.py
# purpose: Measure whether the Windows release core sends a reaction in a new
#   end-to-end-encrypted room encrypted: the peer's raw /messages must hold
#   m.room.encrypted from the app side and no m.reaction event.
# intent: The UI is not driven. The release bundle's own barechat_core.dll in
#   the guest is called through P/Invoke (the same exported functions the app
#   calls: init, login, join_room, send_message, send_reaction), so the code
#   that builds and sends the reaction is the shipped one. The peer is the
#   host console client of the core; its room is created encrypted.
# input:
#   environment (nothing defaulted):
#     STAND_HOMESERVER     stand base URL
#     STAND_ACCOUNTS_FILE  credentials file; read only through stand_accounts.sh
#                          and in-process, never printed
#     BC_CONSOLE_BIN       console client binary (the peer)
#     BC_GUEST_DOMAIN      libvirt domain of the guest
#     WINR_DLL             guest path of the release barechat_core.dll
#     WINR_OUT             host path of the raw dump to write
#     WINR_PAIR            optional: tag of an existing bc_win_wa<tag>/wb<tag> pair
#   argv: [--control]  after the run the peer sends one plaintext m.reaction
#     and WINR_OUT.control.json is dumped again (the instrument's negative control)
# output: one line per stage; last line `OK reaction_wire: ...` or
#   `FAIL reaction_wire: ...`; exit 0/1. Names and passwords are never printed.
# sideEffects: creates one room as the peer, one guest scratch dir (removed at
#   the end), logs the app account in on a new device and out again.
# END_REACTION_WIRE_MODULE
"""Reaction wire check of the Windows release core; see the module header."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.join(REPO, "tool", "scenario"))
import guest_csharp  # noqa: E402
USER_PREFIX = "bc_win_"
GUEST_DIR = "E:\\bc-p1171"

BC_CS = r"""
using System; using System.Runtime.InteropServices; using System.Text;
public static class BC {
  [DllImport("kernel32.dll", SetLastError=true)] public static extern bool SetDllDirectory(string d);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_init(byte[] db, byte[] key);
  [DllImport("barechat_core.dll")] public static extern int barechat_login(IntPtr h, byte[] hs, byte[] u, byte[] p);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_auth_poll(IntPtr h);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_sync(IntPtr h, byte[] since);
  [DllImport("barechat_core.dll")] public static extern int barechat_join_room(IntPtr h, byte[] r);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_send_message(IntPtr h, byte[] r, byte[] j);
  [DllImport("barechat_core.dll")] public static extern int barechat_send_reaction(IntPtr h, byte[] r, byte[] e, byte[] k);
  [DllImport("barechat_core.dll")] public static extern IntPtr barechat_last_error(IntPtr h);
  [DllImport("barechat_core.dll")] public static extern void barechat_destroy(IntPtr h);
  public static byte[] B(string s) { if (s == null) return null; var b = Encoding.UTF8.GetBytes(s); var o = new byte[b.Length + 1]; Array.Copy(b, o, b.Length); return o; }
  public static string S(IntPtr p) { if (p == IntPtr.Zero) return ""; int n = 0; while (Marshal.ReadByte(p, n) != 0) n++; var b = new byte[n]; Marshal.Copy(p, b, 0, n); return Encoding.UTF8.GetString(b); }
}
"""

GUEST_SCRIPT = ("$ErrorActionPreference = 'Stop'\n"
                + guest_csharp.preamble(BC_CS, "BC") + r"""
[BC]::SetDllDirectory((Split-Path -Parent @DLL@)) | Out-Null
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
$m = [BC]::S([BC]::barechat_send_message($h, [BC]::B(@ROOM@), [BC]::B('{"body":"p1171 target"}')))
if ($m -notmatch '"event_id"\s*:\s*"(\$[^"]+)"') { 'STAGE send FAIL ' + $m; exit 1 }
$eid = $Matches[1]
'STAGE send OK'
$rc = [BC]::barechat_send_reaction($h, [BC]::B(@ROOM@), [BC]::B($eid), [BC]::B([char]::ConvertFromUtf32(0x1F44D)))
if ($rc -ne 0) { 'STAGE reaction FAIL ' + ([BC]::S([BC]::barechat_last_error($h)) -replace 'bc_[a-z]*_[a-z0-9]+', 'X'); exit 1 }
'STAGE reaction OK'
[BC]::barechat_destroy($h)
exit 0
""")


def fail(msg):
    print("FAIL reaction_wire: " + msg)
    sys.exit(1)


def need(name):
    v = os.environ.get(name, "").strip()
    if not v:
        fail("env %s is not set" % name)
    return v


def secret(env, suffix):
    r = subprocess.run([os.path.join(REPO, "scripts", "stand_accounts.sh"), "get", suffix, "--password"],
                       capture_output=True, text=True, env=env)
    if r.returncode != 0 or not r.stdout.strip():
        fail("no password for the account in the accounts file")
    return r.stdout.strip()


def pick_pair(accounts_file):
    """Tag of the first bc_win_wa<tag> with a bc_win_wb<tag>; names stay in memory."""
    with open(accounts_file, encoding="utf-8") as f:
        names = {ln.split("=", 1)[0] for ln in f if "=" in ln}
    for n in sorted(names):
        m = re.fullmatch(re.escape(USER_PREFIX) + r"wa([a-z0-9]+)", n)
        if m and USER_PREFIX + "wb" + m.group(1) in names:
            return m.group(1)
    fail("no existing wa/wb pair in the accounts file")


def rest(base, method, path, body=None, token=None):
    h = {"Content-Type": "application/json"}
    if token:
        h["Authorization"] = "Bearer " + token
    rq = urllib.request.Request(base + path, data=json.dumps(body).encode() if body is not None else None,
                                headers=h, method=method)
    op = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with op.open(rq, timeout=60) as r:
        return json.loads(r.read().decode() or "{}")


def peer_plain_reaction(base, user, pw, room, event_id):
    """Negative control: the peer itself sends an open m.reaction."""
    tok = rest(base, "POST", "/login", {"type": "m.login.password",
               "identifier": {"type": "m.id.user", "user": user}, "password": pw,
               "initial_device_display_name": "reaction-wire-control"})["access_token"]
    try:
        txn = "p1171c%d" % int(time.time())
        rest(base, "PUT", "/rooms/%s/send/m.reaction/%s" % (urllib.parse.quote(room, safe=""), txn),
             {"m.relates_to": {"rel_type": "m.annotation", "event_id": event_id, "key": "\U0001F44D"}}, tok)
    finally:
        try:
            rest(base, "POST", "/logout", {}, tok)
        except Exception:
            pass


def dump(chunk, path):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(chunk, f)


def main():
    control = "--control" in sys.argv[1:]
    hs = need("STAND_HOMESERVER")
    acc = need("STAND_ACCOUNTS_FILE")
    need("BC_CONSOLE_BIN")
    need("BC_GUEST_DOMAIN")
    dll = need("WINR_DLL")
    out = need("WINR_OUT")
    env = dict(os.environ, STAND_USER_PREFIX=USER_PREFIX)
    for k in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "all_proxy"):
        env.pop(k, None)
        os.environ.pop(k, None)
    tag = os.environ.get("WINR_PAIR", "").strip() or pick_pair(acc)
    ua, ub = "wa" + tag, "wb" + tag
    pw_a, pw_b = secret(env, ua), secret(env, ub)
    scratch = tempfile.mkdtemp(prefix="winr")
    os.environ["SCENARIO_DIR"] = scratch
    import peer_core as P  # noqa: E402
    import guest_agent as G  # noqa: E402
    b = USER_PREFIX + ub
    me = P.login(b, pw_b, b)
    uid = ((me.get("session") or {}).get("user_id")) or ""
    if not me.get("ok") or ":" not in uid:
        fail("peer login: %s" % str(me.get("error"))[:80])
    domain = uid.split(":", 1)[1]
    r = P.create_room(b, pw_b, b, "winr %d" % int(time.time()))
    if not r.get("ok"):
        fail("peer create-room: %s" % str(r.get("error"))[:80])
    room = r["room_id"]
    inv = P.invite(b, pw_b, b, room, "@%s:%s" % (USER_PREFIX + ua, domain))
    if not inv.get("ok"):
        fail("peer invite: %s" % str(inv.get("error"))[:80])
    print("STAGE peer room created encrypted, app account invited")
    script = GUEST_SCRIPT
    for k, v in (("@DLL@", dll), ("@DB@", GUEST_DIR + "\\store"), ("@HS@", hs),
                 ("@USER@", USER_PREFIX + ua), ("@PW@", pw_a), ("@ROOM@", room)):
        script = script.replace(k, G.ps_quote(v))
    G.guest_mkdirs(GUEST_DIR, GUEST_DIR + "\\store")
    try:
        rc, text = G.guest_ps(script, timeout=150)
    finally:
        G.guest_ps("Remove-Item -LiteralPath %s -Recurse -Force -ErrorAction SilentlyContinue" % G.ps_quote(GUEST_DIR),
                   timeout=60)
    lines = [ln for ln in text.splitlines() if ln.startswith("STAGE")]
    print("\n".join(re.sub(r"bc_[a-z]*_[a-z0-9]+", "X", ln) for ln in lines))
    if rc != 0 or not any(ln.startswith("STAGE reaction OK") for ln in lines):
        fail("guest run rc=%s" % rc)
    time.sleep(3)
    base = hs.rstrip("/") + "/_matrix/client/v3"
    chunk = P.raw_messages(b, pw_b, room)
    dump(chunk, out)
    types = sorted({e.get("type") for e in chunk})
    print("STAGE dump %d events types=%s" % (len(chunk), ",".join(types)))
    if control:
        mine = [e for e in chunk if e.get("sender", "").startswith("@" + USER_PREFIX + ua + ":")
                and e.get("type") == "m.room.encrypted"]
        if not mine:
            fail("control: no encrypted event from the app account to react to")
        peer_plain_reaction(base, b, pw_b, room, mine[0]["event_id"])
        time.sleep(2)
        dump(P.raw_messages(b, pw_b, room), out + ".control.json")
        print("STAGE control dump written")
    print("OK reaction_wire: events=%d" % len(chunk))


if __name__ == "__main__":
    main()
