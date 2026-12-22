#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_VERDICT3_TEST
# purpose: Check the five-row verdict of push_build.sh (<branch dir>/verdict3 and one hub NOTE).
# intent: Covers: platforms that are off show `off`, not OK; all three on and green give three OK
#   rows; a failing Linux and a silent Windows show their reasons while ANDROID stays OK; a red
#   Android shows FAIL with its rc while the others still report; exactly one verdict NOTE per sha.
# context: Usage: tool/push_build/test_push_build_verdict3.sh [script]   (a falsification passes a
#   mutated copy). All platform commands are stubs; no device, node or guest is touched.
# END_PUSH_BUILD_VERDICT3_TEST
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
printf '#!/bin/sh\n: > "$3/cores.done"\necho "STAGE stub $1"\nexit "$(cat "%s/android_rc" 2>/dev/null || echo 0)"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '[ ! -f "%s/lbuild_fail" ]\n' "$T" > "$T/lbuild.sh"
printf '[ -f "%s/guard_rc" ] && exit "$(cat "%s/guard_rc")"\nexec "$@"\n' "$T" "$T" > "$T/guard.sh"
printf 'case "$1" in run) echo "GATE=1 REPEAT=1 SCENARIO=OK steps=9 table=/x/scn-20260101-101010/steps.tsv";; esac\nexit 0\n' > "$T/fed.sh"
printf '[ ! -f "%s/ping_fail" ] || { echo "no answer"; exit 1; }\n' "$T" > "$T/ping.sh"
printf 'exit 0\n' > "$T/ret.sh"
printf 'echo "OK guest_release: sha=abc"\n' > "$T/winbuild.sh"
printf 'case "$(cat "%s/scn_mode" 2>/dev/null || echo ok)" in ok) echo "SCENARIO: OK steps=7/7";; fail) echo "SCENARIO: FAIL step=reconnect"; exit 1;; none) echo crashed; exit 1;; esac\n' "$T" > "$T/winscn.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" PB_SPARE_CMD="bash $T/fed.sh"
printf 'x\n' > "$T/stand.acc"; export STAND_ACCOUNTS_FILE="$T/stand.acc"   # the Windows step needs a readable stand accounts file
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_EXIT_GUARD_CMD=true PB_WIN_SCENARIO_CMD="bash $T/winscn.sh"
reset() { rm -f "$T/scn_mode" "$T/hub" "$T/android_rc" "$T/lbuild_fail" "$T/guard_rc" "$T/ping_fail"; }
row() { sed -n "$1p" "$S/master/verdict3" | cut -d' ' -f1,2; }
newm >/dev/null; bash "$SCRIPT"   # baseline

# both optional platforms off: shown as off
reset; unset PB_LINUX PB_WINDOWS; newm >/dev/null; bash "$SCRIPT"
chk "off: five rows" "$(wc -l < "$S/master/verdict3")" 5
chk "off: fourth row is HEADLESS" "$(sed -n 4p "$S/master/verdict3" | cut -d" " -f1,2)" "HEADLESS off"
chk "off: fifth row is HUBFIXTURE" "$(sed -n 5p "$S/master/verdict3" | cut -d' ' -f1,2)" "HUBFIXTURE off"
chk "off: android row" "$(row 1)" "ANDROID OK"
chk "off: linux row" "$(row 2)" "LINUX off"
chk "off: windows row" "$(row 3)" "WINDOWS off"
chk "off: no OK for an off platform" "$(grep -cE '^(LINUX|WINDOWS) OK' "$S/master/verdict3")" 0
chk "off: one verdict note" "$(grep -c 'push_build verdict' "$T/hub")" 1

# all on and green
reset; export PB_LINUX=1 PB_WINDOWS=1; newm >/dev/null; bash "$SCRIPT"
chk "green: rows" "$(row 1)|$(row 2)|$(row 3)" "ANDROID OK|LINUX OK|WINDOWS OK"
chk "green: five rows" "$(wc -l < "$S/master/verdict3")" 5
chk "green: fifth row is HUBFIXTURE" "$(sed -n 5p "$S/master/verdict3" | cut -d' ' -f1,2)" "HUBFIXTURE off"
chk "green: one verdict note with all three rows" "$(grep 'push_build verdict' "$T/hub" | grep -c 'ANDROID OK.*LINUX OK.*WINDOWS OK')" 1

chk "green: windows row has the scenario result" "$(sed -n 3p "$S/master/verdict3" | grep -c 'scenario=OK steps=7/7')" 1

# Windows scenario red, then no SCENARIO line: WINDOWS FAIL with step, other rows unchanged
reset; echo fail > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "scenario red: rows" "$(row 1)|$(row 2)|$(row 3)" "ANDROID OK|LINUX OK|WINDOWS FAIL"
chk "scenario red: step on the windows row" "$(sed -n 3p "$S/master/verdict3" | grep -c 'step=reconnect')" 1
reset; echo none > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "no SCENARIO line: windows FAIL" "$(sed -n 3p "$S/master/verdict3" | grep -c 'WINDOWS FAIL step=scenario-noline')" 1

# Linux guard refusal and silent guest: reasons shown, Android OK
reset; echo 2 > "$T/guard_rc"; : > "$T/ping_fail"; newm >/dev/null; bash "$SCRIPT"
chk "reds: rows" "$(row 1)|$(row 2)|$(row 3)" "ANDROID OK|LINUX FAIL|WINDOWS BUSY"
chk "reds: linux reason" "$(sed -n 2p "$S/master/verdict3" | grep -c 'step=guard')" 1
chk "reds: windows reason" "$(sed -n 3p "$S/master/verdict3" | grep -c 'step=guest')" 1

# red Android
reset; echo 7 > "$T/android_rc"; newm >/dev/null; bash "$SCRIPT"
chk "android red: row with rc" "$(sed -n 1p "$S/master/verdict3" | grep -c 'ANDROID FAIL .*rc=7')" 1
chk "android red: others still report" "$(row 2)|$(row 3)" "LINUX OK|WINDOWS OK"

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
