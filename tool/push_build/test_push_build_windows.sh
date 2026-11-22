#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_WINDOWS_TEST
# purpose: Check the Windows step of push_build.sh with stubs for the guest ping, the guest
#   retention and the guest build. No guest is touched.
# intent: Covers: off by default; one master sha gives the Android verdict and a Windows line; the
#   prune runs after the ping and before the build; a silent guest gives a FAIL line step=guest with
#   a reason and no prune, no build, no reboot; a failed build names its step and reason; a failed
#   prune is named (prune=FAIL) and the build still runs; the Android verdict stays OK in every
#   case; a red Android pipeline does not stop the Windows line; the script text has no reboot,
#   reset, destroy or shutdown of the guest.
# context: Usage: tool/push_build/test_push_build_windows.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
# END_PUSH_BUILD_WINDOWS_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
newm() {
  local p t n
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then
    t="$(git -C "$C" rev-parse "$p^{tree}")"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "m $RANDOM")"
  else
    t="$(git -C "$C" hash-object -t tree -w /dev/null)"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -m root)"
  fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
printf '#!/bin/sh\necho "STAGE stub $1"\nexit "$(cat "%s/android_rc" 2>/dev/null || echo 0)"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
# guest stubs: each logs its name to $T/winlog
printf 'echo ping >> "%s/winlog"\nif [ -f "%s/ping_fail" ]; then echo "virsh: timed out"; exit 1; fi\n' "$T" "$T" > "$T/ping.sh"
printf 'echo retention >> "%s/winlog"\n[ ! -f "%s/prune_fail" ]\n' "$T" "$T" > "$T/ret.sh"
printf 'echo build >> "%s/winlog"\nif [ -f "%s/build_fail" ]; then echo "FAIL guest_release: build.ps1 exited 1"; exit 1; fi\necho "OK guest_release: sha=abc zip=z sha256=00"\n' "$T" "$T" > "$T/winbuild.sh"
printf 'x\n' > "$T/stand.acc"   # stand accounts file stand-in; content is never read by the stubs
export STAND_ACCOUNTS_FILE="$T/stand.acc"
printf 'echo scenario >> "%s/winlog"\nprintf "%%s" "$STAND_HOMESERVER" > "%s/scn_hs"\nprintf "%%s" "$STAND_ACCOUNTS_FILE" > "%s/scn_acc"\nm="$(cat "%s/scn_mode" 2>/dev/null || echo ok)"\ncase "$m" in ok) echo "OK sign-in"; echo "SCENARIO: OK steps=7/7"; exit 0;; fail) echo "SCENARIO: FAIL step=restart app did not return"; exit 1;; rcfail) echo "SCENARIO: OK steps=7/7"; exit 3;; none) echo "crashed"; exit 1;; esac\n' "$T" "$T" "$T" "$T" > "$T/winscn.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_REQUIRED_PLATFORMS=android   # these checks look at the Windows step alone; the run status is in test_push_build_gate3.sh
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_SCENARIO_CMD="bash $T/winscn.sh"
J="$S/journal.tsv"
# the Android row of the run's verdict3 (the journal status now covers all platforms)
verdict() { sed -n 1p "$S/master/verdict3" | cut -d' ' -f2; }
winlog() { tr '\n' ' ' < "$T/winlog" 2>/dev/null; }
wline() { cut -d' ' -f1,2,3,4 "$S/master/windows.line"; }
reset() { rm -f "$T/winlog" "$T/hub" "$T/ping_fail" "$T/prune_fail" "$T/build_fail" "$T/android_rc" "$T/scn_mode"; }

newm >/dev/null; bash "$SCRIPT"   # baseline

reset; M1="$(newm)"; unset PB_WINDOWS
bash "$SCRIPT"
chk "off: Android verdict" "$(verdict "$M1")" OK
chk "off: guest stubs not called" "$(winlog)" ""
chk "off: no windows line" "$(ls "$S"/master/windows.line 2>/dev/null | wc -l)" 0

export PB_WINDOWS=1
reset; M2="$(newm)"
bash "$SCRIPT"
chk "on: Android verdict" "$(verdict "$M2")" OK
chk "on: ping, prune, build, then scenario" "$(winlog)" "ping retention build scenario "
chk "on: windows line" "$(wline)" "WINDOWS OK step=- prune=ok"
chk "on: line carries the scenario result" "$(grep -c 'scenario=OK steps=7/7' "$S/master/windows.line")" 1
chk "on: verdict3 row carries it" "$(sed -n 3p "$S/master/verdict3" | grep -c 'scenario=OK steps=7/7')" 1
chk "on: android row unchanged" "$(sed -n 1p "$S/master/verdict3" | cut -d' ' -f1,2)" "ANDROID OK"
chk "on: no linux line" "$(ls "$S"/master/linux.line 2>/dev/null | wc -l)" 0
chk "on: hub note" "$(grep -c 'push_build windows .*: OK' "$T/hub")" 1
chk "on: scenario got the configured stand accounts file, not a per-build one" "$(cat "$T/scn_acc")" "$T/stand.acc"

# no stand accounts file: early red line with the reason, the scenario is never run
reset; rm -f "$T/scn_acc"; newm >/dev/null; STAND_ACCOUNTS_FILE= bash "$SCRIPT"
chk "unset accounts: step=accounts" "$(cut -d' ' -f2,3 "$S/master/windows.line")" "FAIL step=accounts"
chk "unset accounts: reason" "$(grep -c 'stand accounts file not configured' "$S/master/windows.line")" 1
chk "unset accounts: scenario not run" "$(winlog)" ""
chk "unset accounts: scenario stub never saw a file" "$(ls "$T/scn_acc" 2>/dev/null | wc -l)" 0
reset; newm >/dev/null; STAND_ACCOUNTS_FILE="$T/nonexistent.acc" bash "$SCRIPT"
chk "unreadable accounts: step=accounts" "$(cut -d' ' -f2,3 "$S/master/windows.line")" "FAIL step=accounts"
chk "unreadable accounts: reason" "$(grep -c 'stand accounts file not readable' "$S/master/windows.line")" 1
chk "unreadable accounts: scenario not run" "$(winlog)" ""

# homeserver the scenario types into the guest app: PB_WIN_HOMESERVER wins, loopback is refused early
reset; rm -f "$T/scn_hs"; newm >/dev/null
PB_HOMESERVER=http://127.0.0.1:18449 PB_WIN_HOMESERVER=http://hs.example:8008 bash "$SCRIPT"
chk "win homeserver: PB_WIN_HOMESERVER wins" "$(cat "$T/scn_hs" 2>/dev/null)" "http://hs.example:8008"
chk "win homeserver: line OK" "$(wline)" "WINDOWS OK step=- prune=ok"
reset; rm -f "$T/scn_hs"; newm >/dev/null
PB_HOMESERVER=http://hs.example:8449 bash "$SCRIPT"
chk "win homeserver: falls back to PB_HOMESERVER" "$(cat "$T/scn_hs" 2>/dev/null)" "http://hs.example:8449"
for lb in http://127.0.0.1:18449 http://localhost:8008 http://[::1]:8008 http://127.1.2.3/; do
  reset; rm -f "$T/scn_hs"; newm >/dev/null
  PB_HOMESERVER="$lb" bash "$SCRIPT"
  chk "loopback $lb: step=homeserver" "$(cut -d' ' -f2,3 "$S/master/windows.line")" "FAIL step=homeserver"
  chk "loopback $lb: reason" "$(grep -c 'host-loopback address, unreachable from the guest; set PB_WIN_HOMESERVER' "$S/master/windows.line")" 1
  chk "loopback $lb: no guest stub called" "$(winlog)" ""
done
reset; newm >/dev/null
PB_HOMESERVER=http://hs.example:8449 PB_WIN_HOMESERVER=http://localhost:1 bash "$SCRIPT"
chk "loopback PB_WIN_HOMESERVER refused even with good PB_HOMESERVER" "$(cut -d' ' -f2,3 "$S/master/windows.line")" "FAIL step=homeserver"
reset; newm >/dev/null
PB_HOMESERVER=http://127.0.0.1:18449 PB_WIN_HOMESERVER=http://hs.example:8008 bash "$SCRIPT"
chk "loopback PB_HOMESERVER ok when PB_WIN_HOMESERVER is set" "$(winlog)" "ping retention build scenario "

# a silent guest: red line with the reason, nothing else touched
reset; : > "$T/ping_fail"; M3="$(newm)"
bash "$SCRIPT"
chk "silent guest: Android verdict intact" "$(verdict "$M3")" OK
chk "silent guest: FAIL step=guest" "$(wline)" "WINDOWS FAIL step=guest prune=ok"
chk "silent guest: reason says not rebooted" "$(grep -c 'not rebooted' "$S/master/windows.line")" 1
chk "silent guest: no prune, no build" "$(winlog)" "ping "

# a failed build
reset; : > "$T/build_fail"; M4="$(newm)"
bash "$SCRIPT"
chk "build fail: Android verdict intact" "$(verdict "$M4")" OK
chk "build fail: FAIL step=build" "$(wline)" "WINDOWS FAIL step=build prune=ok"
chk "build fail: reason from the build's last line" "$(grep -c 'build.ps1 exited 1' "$S/master/windows.line")" 1

# scenario failures
reset; echo fail > "$T/scn_mode"; M7="$(newm)"
bash "$SCRIPT"
chk "scenario fail: Android verdict intact" "$(verdict "$M7")" OK
chk "scenario fail: WINDOWS FAIL with its step" "$(wline)" "WINDOWS FAIL step=restart prune=ok"
chk "scenario fail: verdict3 row says step" "$(sed -n 3p "$S/master/verdict3" | grep -c 'FAIL step=restart')" 1
chk "scenario fail: tick still ran, no other line" "$(ls "$S"/master/linux.line 2>/dev/null | wc -l)" 0
reset; echo none > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "no SCENARIO line: FAIL step=scenario-noline" "$(wline)" "WINDOWS FAIL step=scenario-noline prune=ok"
reset; echo rcfail > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "OK line but nonzero rc: FAIL" "$(wline)" "WINDOWS FAIL step=scenario-rc prune=ok"
reset; : > "$T/build_fail"; newm >/dev/null; bash "$SCRIPT"
chk "build fail: scenario not run" "$(winlog)" "ping retention build "

# a failed prune does not stop the build and is named
reset; : > "$T/prune_fail"; M5="$(newm)"
bash "$SCRIPT"
chk "prune fail: build still ran" "$(winlog)" "ping retention build scenario "
chk "prune fail: named in the line" "$(wline)" "WINDOWS OK step=- prune=FAIL"

# Android red does not stop Windows
reset; echo 1 > "$T/android_rc"; M6="$(newm)"
bash "$SCRIPT"
chk "android red: verdict FAIL" "$(verdict "$M6")" FAIL
chk "android red: Windows ran" "$(winlog)" "ping retention build scenario "

# the script never touches the guest's power
chk "no reboot/reset/destroy/shutdown of the guest in code" "$(grep -v '^ *#' "$SCRIPT" | grep -cE 'virsh.*(reset|destroy|shutdown|reboot)|[^t]reboot ')" 0

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
