#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_GUEST_KEEP_AWAKE_MODULE
# MODULE: guest_keep_awake.py
# purpose: Keep the guest's interactive session 1 from locking by itself:
#   no display/sleep/hibernate timeout on AC, no screensaver (and none that
#   asks for a password), no inactivity lock, no lock screen.
# intent: A locked session 1 paints LogonUI/LockApp over the app, every frame
#   is black and the scenario fails at sign-in for a reason that has nothing
#   to do with the app. The step is idempotent: it sets each value, reads it
#   back and compares; a value that did not stick is named in the verdict.
#   It also reports whether session 1 is locked right now (LogonUI or LockApp
#   in session 1); a locked session is `ENVIRONMENT: guest session locked`
#   because the settings cannot unlock it (that needs a sign-in on the console).
#   DisableLockWorkstation=1 is set as well: the guest is an unattended
#   scenario machine, nobody needs Win+L or a lock request from software
#   there, and no scenario step uses LockWorkStation.
#   The post-update Windows setup screen (CloudExperienceHost, "choose privacy
#   settings for this device", wwahost -ServerName:App.wwa) also covers the
#   desktop and made sign-in fail. Policy OOBE DisablePrivacyExperience=1 is
#   set so it does not come back, and any such WWAHost in the user session is
#   stopped; one that is still there afterwards is `ENVIRONMENT: Windows setup
#   screen ...`. A probe only counts it.
#   A Windows Update "restart required" toast once sat over the app's Create
#   button; the scenario's click landed in the toast and opened the Windows
#   Settings window over the app. The update notification policy (Display
#   options for update notifications: all off, restart warnings included; no
#   auto-restart notifications) is set so the toast does not come back, and a
#   Settings window (SystemSettings) in the user session is closed: nothing in
#   a scenario opens it. One that is still there is `ENVIRONMENT: Windows
#   Settings window ...`. A probe only counts it.
#   Autologon is only reported (yes/no), never changed and never printed.
# input:
#   --probe: read only, change nothing, print every value
#   BC_GUEST_DOMAIN: env, required
# output:
#   one line `OK guest_keep_awake: KEEPAWAKE ok ...` or
#   `FAIL guest_keep_awake: <what failed>`; with --probe the values go before it
# sideEffects:
#   - powercfg /change on the active scheme, HKLM Policies keys (including
#     OOBE DisablePrivacyExperience and the WindowsUpdate notification values),
#     stops the setup-screen WWAHost and the SystemSettings process in the user
#     session, the screensaver values of the session-1 user's hive (under HKU)
# usedBy: [stand_scenario]
# END_GUEST_KEEP_AWAKE_MODULE
"""Keep the guest session from locking.

  guest_keep_awake.py [--probe]
"""
import argparse
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import guest_agent as G  # noqa: E402

NAME = "guest_keep_awake"
LOCKED_MSG = ("ENVIRONMENT: guest session locked (LogonUI/LockApp in session "
              "1); the settings cannot unlock it, sign in on the guest console")

OOBE_MSG = ("ENVIRONMENT: Windows setup screen (CloudExperienceHost, wwahost "
            "-ServerName:App.wwa) covers the guest session and could not be "
            "closed")

SETTINGS_MSG = ("ENVIRONMENT: Windows Settings window (SystemSettings) covers "
                "the guest session and could not be closed")

# name -> wanted value (as the script prints it); the read-back is compared to
# these, so a setter that silently did nothing is found.
WANT = {
    "monitor_ac": "0",
    "standby_ac": "0",
    "hibernate_ac": "0",
    "ScreenSaveActive": "0",
    "ScreenSaverIsSecure": "0",
    "InactivityTimeoutSecs": "0",
    "DisableLockWorkstation": "1",
    "NoLockScreen": "1",
    "DisablePrivacyExperience": "1",
    "SetUpdateNotificationLevel": "1",
    "UpdateNotificationLevel": "2",
    "SetAutoRestartNotificationDisable": "1",
}

SCRIPT = r"""
$ErrorActionPreference = 'Continue'
$set = @SET@
function Out-Kv($k, $v) { Write-Output ('kv ' + $k + '=' + $v) }
function Get-AcIndex($sub, $setting) {
  $t = (powercfg /query SCHEME_CURRENT $sub $setting 2>&1 | Out-String)
  # the labels are localized; the layout is not: the two last 0x values are
  # the AC index, then the DC (battery) index
  $hex = @([regex]::Matches($t, '0x([0-9a-fA-F]{8})\s*(\r?\n|$)') | ForEach-Object { $_.Groups[1].Value })
  if ($hex.Count -ge 2) { return [Convert]::ToInt64($hex[$hex.Count - 2], 16) }
  return 'unreadable'
}
function Get-Reg($path, $name) {
  try { $v = (Get-ItemProperty -LiteralPath $path -Name $name -ErrorAction Stop).$name; return [string]$v }
  catch { return 'unset' }
}
function Set-Reg($path, $name, $value, $type) {
  try {
    if (-not (Test-Path -LiteralPath $path)) { New-Item -Path $path -Force | Out-Null }
    New-ItemProperty -LiteralPath $path -Name $name -Value $value -PropertyType $type -Force -ErrorAction Stop | Out-Null
  } catch { Write-Output ('error set ' + $name + ': ' + $_.Exception.Message) }
}
# the user session: lowest SessionId > 0 with an explorer.exe; its user is
# that explorer's owner
$sid = ''
$us = $null
try {
  $ex = @(Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" | Where-Object { $_.SessionId -gt 0 } | Sort-Object SessionId)
  if ($ex.Count -gt 0) {
    $us = [int]$ex[0].SessionId
    $sid = [string](Invoke-CimMethod -InputObject $ex[0] -MethodName GetOwnerSid).Sid
  }
} catch { }
Out-Kv 'user_sid' ($(if ($sid) { 'found' } else { 'none' }))
$pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Personalization'
$sys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System'
$sys2 = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
$oobe = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE'
$wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
$desk = if ($sid) { 'Registry::HKEY_USERS\' + $sid + '\Control Panel\Desktop' } else { '' }
if ($set) {
  powercfg /change monitor-timeout-ac 0 | Out-Null
  powercfg /change standby-timeout-ac 0 | Out-Null
  powercfg /change hibernate-timeout-ac 0 | Out-Null
  Set-Reg $sys 'InactivityTimeoutSecs' 0 'DWord'
  Set-Reg $sys 'DisableLockWorkstation' 1 'DWord'
  Set-Reg $pol 'NoLockScreen' 1 'DWord'
  Set-Reg $oobe 'DisablePrivacyExperience' 1 'DWord'
  Set-Reg $wu 'SetUpdateNotificationLevel' 1 'DWord'
  Set-Reg $wu 'UpdateNotificationLevel' 2 'DWord'
  Set-Reg $wu 'SetAutoRestartNotificationDisable' 1 'DWord'
  if ($desk) {
    Set-Reg $desk 'ScreenSaveActive' '0' 'String'
    Set-Reg $desk 'ScreenSaverIsSecure' '0' 'String'
  }
}
Out-Kv 'monitor_ac' (Get-AcIndex 'SUB_VIDEO' 'VIDEOIDLE')
Out-Kv 'standby_ac' (Get-AcIndex 'SUB_SLEEP' 'STANDBYIDLE')
Out-Kv 'hibernate_ac' (Get-AcIndex 'SUB_SLEEP' 'HIBERNATEIDLE')
Out-Kv 'InactivityTimeoutSecs' (Get-Reg $sys 'InactivityTimeoutSecs')
Out-Kv 'DisableLockWorkstation' (Get-Reg $sys 'DisableLockWorkstation')
Out-Kv 'NoLockScreen' (Get-Reg $pol 'NoLockScreen')
Out-Kv 'DisablePrivacyExperience' (Get-Reg $oobe 'DisablePrivacyExperience')
Out-Kv 'SetUpdateNotificationLevel' (Get-Reg $wu 'SetUpdateNotificationLevel')
Out-Kv 'UpdateNotificationLevel' (Get-Reg $wu 'UpdateNotificationLevel')
Out-Kv 'SetAutoRestartNotificationDisable' (Get-Reg $wu 'SetAutoRestartNotificationDisable')
if ($desk) {
  Out-Kv 'ScreenSaveActive' (Get-Reg $desk 'ScreenSaveActive')
  Out-Kv 'ScreenSaverIsSecure' (Get-Reg $desk 'ScreenSaverIsSecure')
  Out-Kv 'ScreenSaveTimeOut' (Get-Reg $desk 'ScreenSaveTimeOut')
} else {
  Out-Kv 'ScreenSaveActive' 'no user session'
  Out-Kv 'ScreenSaverIsSecure' 'no user session'
}
Out-Kv 'policy_System_InactivityTimeoutSecs' (Get-Reg $sys2 'InactivityTimeoutSecs')
$aal = Get-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' 'AutoAdminLogon'
Out-Kv 'autologon' ($(if ($aal -eq '1') { 'yes' } else { 'no' }))
# key names keep the historic _s1 suffix; the count is in the user session
# (any session above 0 when there is no user session)
$inUs = { if ($null -ne $us) { $_.SessionId -eq $us } else { $_.SessionId -gt 0 } }
Out-Kv 'LogonUI_s1' @(Get-Process LogonUI -ErrorAction SilentlyContinue | Where-Object $inUs).Count
Out-Kv 'LockApp_s1' @(Get-Process LockApp -ErrorAction SilentlyContinue | Where-Object $inUs).Count
# the setup screen (CloudExperienceHost) in the user session
function Get-Oobe {
  @(Get-CimInstance Win32_Process -Filter "Name='WWAHost.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -match '-ServerName:App\.wwa' } | Where-Object $inUs)
}
$oobeN = @(Get-Oobe).Count
Out-Kv 'oobe_s1' $oobeN
if ($set -and $oobeN -gt 0) {
  foreach ($p in @(Get-Oobe)) {
    try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop } catch { }
  }
  Start-Sleep -Seconds 2
  Out-Kv 'oobe_s1_after' @(Get-Oobe).Count
} else {
  Out-Kv 'oobe_s1_after' $oobeN
}
# the Windows Settings window in the user session
function Get-Settings {
  @(Get-Process SystemSettings -ErrorAction SilentlyContinue | Where-Object $inUs)
}
$setN = @(Get-Settings).Count
Out-Kv 'settings_s1' $setN
if ($set -and $setN -gt 0) {
  foreach ($p in @(Get-Settings)) {
    try { Stop-Process -Id $p.Id -Force -ErrorAction Stop } catch { }
  }
  Start-Sleep -Seconds 2
  Out-Kv 'settings_s1_after' @(Get-Settings).Count
} else {
  Out-Kv 'settings_s1_after' $setN
}
Write-Output 'END'
"""


# CONTRACT: bool -> the guest script text
def build_script(set_values):
    return SCRIPT.replace("@SET@", "$true" if set_values else "$false")


# CONTRACT: script output -> dict of name -> value (last one wins)
def parse(text):
    kv = {}
    for m in re.finditer(r"^kv ([^=\s]+)=(.*?)\s*$", text or "", re.M):
        kv[m.group(1)] = m.group(2)
    return kv


# CONTRACT: output text -> list of "name (got X, want Y)" that did not stick
def mismatches(kv):
    bad = []
    for name, want in WANT.items():
        got = kv.get(name, "missing")
        if got != want:
            bad.append(f"{name} (got {got}, want {want})")
    return bad


# CONTRACT: output text -> True when LogonUI or LockApp runs in session 1
def is_locked(kv):
    return any(kv.get(k, "0").isdigit() and int(kv[k]) > 0
               for k in ("LogonUI_s1", "LockApp_s1"))


# CONTRACT: output kv -> True when the setup screen is still there after closing
def oobe_open(kv):
    v = kv.get("oobe_s1_after", "0")
    return v.isdigit() and int(v) > 0


# CONTRACT: output kv -> True when the Settings window is still there after closing
def settings_open(kv):
    v = kv.get("settings_s1_after", "0")
    return v.isdigit() and int(v) > 0


# CONTRACT: (rc, text, set_values) -> (ok, verdict text)
def judge(text, set_values=True):
    if not re.search(r"^END\s*$", text or "", re.M):
        return False, "guest script did not finish: " + " ".join(
            (text or "").split())[-200:]
    errs = re.findall(r"^error set .*$", text, re.M)
    kv = parse(text)
    if set_values:
        bad = mismatches(kv)
        if bad or errs:
            return False, "not kept: " + "; ".join(bad + errs)
    if oobe_open(kv):
        return False, OOBE_MSG
    if settings_open(kv):
        return False, SETTINGS_MSG
    locked = is_locked(kv)
    if locked:
        return False, LOCKED_MSG
    state = (f"autologon={kv.get('autologon', '?')} "
             f"locked=0 oobe_closed={kv.get('oobe_s1', '0')} "
             f"settings_closed={kv.get('settings_s1', '0')}")
    if not set_values:
        return True, "probe only; " + state
    return True, "KEEPAWAKE ok " + state


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--probe", action="store_true",
                    help="read only: print the values, change nothing")
    args = ap.parse_args()

    def go():
        rc, text = G.guest_ps(build_script(not args.probe), timeout=120)
        if args.probe:
            for ln in (text or "").splitlines():
                if ln.startswith("kv "):
                    print(ln)
        return judge(text, set_values=not args.probe)

    G.run(NAME, go)


if __name__ == "__main__":
    main()
