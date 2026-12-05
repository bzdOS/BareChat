#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_RESET_APP_MODULE
# MODULE: guest_reset_app.py
# purpose: Delete the persisted state of BareChat for the user logged on in
#   the guest's user session (explorer.exe's session), so the next start shows the sign-in form.
# intent: The Windows app keeps its session in the profile of the user who
#   runs it (Documents, Roaming AppData, Credential Manager). The guest agent
#   runs as SYSTEM, whose profile is a different one, and Credential Manager
#   is per user, so the deletion runs as a user-session scheduled task, like
#   guest_input. Only the exact paths and the one credential the app writes
#   are removed (evidence per path in the constants below); no wildcard
#   delete, no whole AppData or Documents folder.
# input:
#   --run-as or BC_GUEST_RUN_AS: DOMAIN\user logged on in the user session (explorer.exe's session)
#   BC_GUEST_DOMAIN: env, required
# output:
#   one line `OK guest_reset_app: removed N item(s) ...` or
#   `FAIL guest_reset_app: <reason>`; exit 0/1
# sideEffects:
#   - creates and deletes the scheduled task bc-guest-input and its scratch
#   - deletes the app state named below in the user-session user's profile
# usedBy: [stand_scenario]
# END_GUEST_RESET_APP_MODULE
"""Reset the app's persisted state in the user-session user's profile.

  guest_reset_app.py [--run-as DOMAIN\\user]

The app must not be running (close it first); a running app is a FAIL and
nothing is deleted. Last line: `OK guest_reset_app: ...` or
`FAIL guest_reset_app: <reason>`; exit 0/1.
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402
import guest_input as I  # noqa: E402

NAME = "guest_reset_app"
PROCESS = "barechat"

# What the app writes, and where (paths relative to the user-session profile).
# Documents folder: path_provider getApplicationDocumentsDirectory is the
# Documents known folder itself (path_provider_windows 2.3.0
# getApplicationDocumentsPath -> WindowsKnownFolder.Documents); lib/main.dart
# puts the core's store there as `barechat.db`, a sqlite directory
# (native/barechat_core/src/lib.rs barechat_wipe_store).
DOCS_ITEMS = ("barechat.db",)
# Roaming AppData\<CompanyName>\<ProductName> from windows/runner/Runner.rc
# (CompanyName "Contributors to BareChat", ProductName "BareChat"):
# getApplicationSupportDirectory, shared_preferences_windows
# (shared_preferences.json), FailedSendStore's fallback directory
# (lib/barechat/app/failed_send_store.dart) and the files of
# flutter_secure_storage_windows 4.1.0. That plugin keeps EVERY value
# (so also the at-rest store key of StoreKeyService) in ONE DPAPI-encrypted
# file, flutter_secure_storage.dat, in this directory — measured against
# the pinned plugin source; there is no Credential Manager entry and no
# per-key <prefix><key>.secure files in this layout, so those two sweeps
# below only cover leftovers of a different plugin version.
SUPPORT_DIR = ("Contributors to BareChat", "BareChat")
SUPPORT_ITEMS = ("shared_preferences.json", "failed_sends",
                 "flutter_secure_storage.dat")
# SECURE_STORAGE_KEY_PREFIX of that plugin: ${BINARY_NAME}_ + fixed text
# (windows/CMakeLists.txt BINARY_NAME "barechat"; plugin CMakeLists.txt).
SECURE_PREFIX = "barechat_VGhpcyBpcyB0aGUgcHJlZml4IGZv_"
SECURE_SUFFIX = ".secure"
# The plugin's AES key in Credential Manager: target "key_" + prefix.
CRED_TARGET = "key_" + SECURE_PREFIX

SCRIPT = r"""
@S1TEMP@
$ErrorActionPreference = 'Continue'
$out = @OUT@
$rf = Join-Path $out 'report.txt'
@REP@
try {
  Rep ('session=' + (Get-Process -Id $PID).SessionId)
@USERSESSIONREP@
  $running = @(Get-Process -Name @PROCESS@ -ErrorAction SilentlyContinue)
  if ($running.Count -gt 0) {
    Rep ('failed=@PROCESS@ is still running (' + $running.Count + ' process(es)), nothing deleted')
  } else {
    $docs = [Environment]::GetFolderPath('MyDocuments')
    $roam = [Environment]::GetFolderPath('ApplicationData')
    if (-not $docs -or -not $roam) { throw 'the profile folders are not known' }
    Rep ('paths=userprofile=' + $env:USERPROFILE + ' docs=' + $docs + ' roam=' + $roam)
    $support = Join-Path (Join-Path $roam @COMPANY@) @PRODUCT@
    $targets = New-Object System.Collections.ArrayList
    foreach ($n in @DOCSITEMS@) { [void]$targets.Add((Join-Path $docs $n)) }
    foreach ($n in @SUPPORTITEMS@) { [void]$targets.Add((Join-Path $support $n)) }
    if (Test-Path -LiteralPath $support -PathType Container) {
      foreach ($f in @(Get-ChildItem -LiteralPath $support -File -ErrorAction SilentlyContinue)) {
        if ($f.Name.StartsWith(@SECUREPREFIX@) -and $f.Name.EndsWith(@SECURESUFFIX@)) { [void]$targets.Add($f.FullName) }
      }
    }
    foreach ($t in $targets) {
      if (-not (Test-Path -LiteralPath $t)) { continue }
      try { Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction Stop }
      catch { Rep ('failed=could not delete ' + $t + ': ' + $_.Exception.Message); continue }
      if (Test-Path -LiteralPath $t) { Rep ('failed=still there after delete: ' + $t) }
      else { Rep ('removed=' + $t) }
    }
    $cred = @CRED@
    function Get-Creds {
      $found = New-Object System.Collections.ArrayList
      $listing = (cmdkey /list 2>&1 | Out-String)
      foreach ($ln in ($listing -split "`r?`n")) {
        if ($ln -match '^\s{0,8}[^:]{1,40}:\s{0,8}(\S.+)$') {
          $listed = $Matches[1].Trim()
          $name = $listed -replace '^(?i)LegacyGeneric:target=', ''
          if ($name.StartsWith($cred, [StringComparison]::OrdinalIgnoreCase)) {
            [void]$found.Add(@{ listed = $listed; name = $name })
          }
        }
      }
      return ,$found
    }
    $creds = Get-Creds
    foreach ($c in $creds) {
      $t = $c.listed
      $delOut = (cmdkey /delete:$t 2>&1 | Out-String).Trim()
      Rep ('cmdkey delete ' + $c.name + ': ' + ($delOut -replace '\s+', ' '))
      $c.out = $delOut
    }
    if ($creds.Count -gt 0) {
      $left = Get-Creds
      if ($left.Count -gt 0) {
        $outs = ($creds | ForEach-Object { $_.out -replace '\s+', ' ' }) -join ' / '
        $names = ($left | ForEach-Object { $_.name }) -join ', '
        Rep ('failed=credential still there after delete: ' + ($left.Count) + ' left (' + $names + '); cmdkey /delete said: ' + $outs)
      }
      foreach ($c in $creds) {
        $still = @($left | Where-Object { $_.name -eq $c.name })
        if ($still.Count -eq 0) { Rep ('removed=credential ' + $c.name) }
      }
    }
  }
} catch {
  Rep ('EXCEPTION: ' + $_.Exception.Message)
}
Rep 'END'
"""


# CONTRACT: -> the user-session script with the named items filled in
def build_script():
    def arr(items):
        return "@(" + ", ".join(G.ps_quote(i) for i in items) + ")"
    return (SCRIPT.replace("@S1TEMP@", G.SESSION1_TEMP_PS)
            .replace("@REP@", G.REP_PS)
            .replace("@USERSESSIONREP@", G.USER_SESSION_REP_PS)
            .replace("@PROCESS@", PROCESS)
            .replace("@COMPANY@", G.ps_quote(SUPPORT_DIR[0]))
            .replace("@PRODUCT@", G.ps_quote(SUPPORT_DIR[1]))
            .replace("@DOCSITEMS@", arr(DOCS_ITEMS))
            .replace("@SUPPORTITEMS@", arr(SUPPORT_ITEMS))
            .replace("@SECUREPREFIX@", G.ps_quote(SECURE_PREFIX))
            .replace("@SECURESUFFIX@", G.ps_quote(SECURE_SUFFIX))
            .replace("@CRED@", G.ps_quote(CRED_TARGET)))


# CONTRACT: report text -> (ok, text)
def judge(report):
    lines = [ln.strip() for ln in report.splitlines()]
    if "END" not in lines:
        return False, "session-1 script did not finish; report so far: " + \
            " | ".join(lines)[-300:]
    dropped = G.report_drops(report)
    if dropped:
        return False, f"session-1 report lost {dropped} line(s) (REP-DROPPED)"
    for ln in lines:
        if ln.startswith("EXCEPTION"):
            return False, "session-1 script raised: " + ln
    sess = G.report_value(lines, "session")
    user_sess = G.report_value(lines, "usersession")
    if not G.in_user_session(sess, user_sess):
        return False, (f"reset script ran in session {sess}, not the user session "
                       f"{user_sess or '?'}")
    failed = [ln[7:] for ln in lines if ln.startswith("failed=")]
    if failed:
        return False, "; ".join(failed)
    removed = [ln[8:] for ln in lines if ln.startswith("removed=")]
    where = ""
    for ln in lines:
        m = re.match(r"paths=userprofile=(.*?) docs=(.*?) roam=(.*)$", ln)
        if m:
            where = (f" (docs={m.group(2)} roam={m.group(3)} "
                     f"profile={m.group(1)})")
    if not removed:
        return True, ("nothing to remove, the state was already clean"
                      + where)
    return True, f"removed {len(removed)} item(s): " + "; ".join(removed) + where


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--run-as", default=os.environ.get("BC_GUEST_RUN_AS", ""),
                    help="DOMAIN\\user logged on in the user session (explorer.exe's session) "
                         "(or BC_GUEST_RUN_AS)")
    ap.parse_args()

    def go():
        out = G.guest_tmp() + f"\\reset{os.getpid()}"
        script = out + ".ps1"
        G.guest_mkdirs(G.guest_tmp())
        text = build_script().replace("@OUT@", G.ps_quote(out))
        report = I.session_report(
            I.START.replace("@S1TEMPPREP@", G.SESSION1_TEMP_PREP)
            .replace("@SESSION1RU@", G.SESSION1_RU)
            .replace("@SCHHELPER@", G.SCHTASKS_HELPER)
            .replace("@TASK@", I.task_name())
            .replace("@SCRIPT@", script)
            .replace("@OUTQ@", G.ps_quote(out))
            .replace("@SCRIPTQ@", G.ps_quote(script))
            .replace("@GRANTFILE@", ""), out, script,
            blob=b"\xef\xbb\xbf" + text.encode("utf-8"))
        return judge(report)

    G.run(NAME, go)


if __name__ == "__main__":
    main()
