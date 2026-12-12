#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_HEADLESS_TEST
# purpose: Check the fourth HEADLESS row of the push_build verdict (<branch dir>/verdict3) and that it
#   decides the run status together with the platform builds.
# intent: gate exit 0 gives HEADLESS OK as row 4; exit 1 gives HEADLESS FAIL and fails the run with
#   step headless:gate while the three platform rows stay as the platforms say; PB_HEADLESS=0 gives
#   HEADLESS off, the gate is never called and the run fails with headless:off/disabled; a missing
#   headless.line (no gate, no switch) gives HEADLESS off; a timeout is FAIL.
# context: Usage: tool/push_build/test_push_build_headless.sh [script]. The gate is a stub
#   (PB_HEADLESS_CMD); no flutter, no device, no node is touched.
# END_PUSH_BUILD_HEADLESS_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
trap 'cp -r "$T/state" /var/tmp/barechat-test/hs_state 2>/dev/null; cp "$T/hub" /var/tmp/barechat-test/hs_hub 2>/dev/null; rm -rf "$T"' EXIT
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
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '#!/bin/sh\necho "STAGE stub $1"\nexit "$(cat "%s/android_rc" 2>/dev/null || echo 0)"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
printf 'exit 0\n' > "$T/lbuild.sh"; printf 'exec "$@"\n' > "$T/guard.sh"
printf 'case "$1" in run) echo "GATE=1 REPEAT=1 SCENARIO=OK steps=9 table=/x/scn-20260101-101010/steps.tsv";; esac\nexit 0\n' > "$T/fed.sh"
printf 'exit 0\n' > "$T/ping.sh"; printf 'exit 0\n' > "$T/ret.sh"
printf 'echo "OK guest_release: sha=abc"\n' > "$T/winbuild.sh"
printf 'echo "SCENARIO: OK steps=7/7"\n' > "$T/winscn.sh"
export PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX=1 PB_WINDOWS=1
printf 'x\n' > "$T/stand.acc"; export STAND_ACCOUNTS_FILE="$T/stand.acc"
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_SCENARIO_CMD="bash $T/winscn.sh"
# stub gate: marks the call, prints a verdict line, exits with the chosen code
cat > "$T/gate.sh" <<EOG
#!/bin/sh
echo called >> "$T/gate_called"
echo "HG_OUT=\$HG_OUT" > "$T/gate_env"
echo "args=\$*" > "$T/gate_args"
echo "some progress"
case "\$(cat "$T/gate_mode" 2>/dev/null || echo ok)" in
  ok) echo "HEADLESS GATE: OK app=ok core=skip"; exit 0;;
  fail) echo "HEADLESS GATE: app FAIL Some tests failed"; exit 1;;
  usage) echo "headless_gate: bad usage" >&2; exit 2;;
  slow) sleep 5; exit 0;;
esac
EOG
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_HEADLESS_CMD="sh $T/gate.sh"
unset PB_HEADLESS PB_HEADLESS_TIMEOUT BC_CONSOLE_BIN
reset() { rm -f "$T/hub" "$T/android_rc" "$T/gate_called" "$T/gate_env" "$T/gate_mode"; }
V="$S/master/verdict3"
row() { sed -n "$1p" "$V" | cut -d" " -f1,2; }
row4() { sed -n 4p "$V" | cut -d' ' -f1,2; }
tickres() { grep -E " (OK|FAIL|YELLOW) master " "$S/tick.log" | tail -1 | cut -d" " -f2; }
newm >/dev/null; bash "$SCRIPT"   # baseline tick

# (a) gate exit 0: four rows, the fourth is HEADLESS OK with the gate's last line
reset; newm >/dev/null; bash "$SCRIPT"
chk "a: four rows" "$(wc -l < "$V")" 4
chk "a: fourth row" "$(row4)" "HEADLESS OK"
chk "a: last gate line in the row" "$(sed -n 4p "$V" | grep -c 'HEADLESS GATE: OK app=ok')" 1
chk "a: gate ran once" "$(wc -l < "$T/gate_called")" 1
chk "a: HG_OUT is the branch dir headless" "$(cat "$T/gate_env")" "HG_OUT=$S/run-$(cut -c1-12 "$S/master/SHA")/headless"   # per-run directory since the parallel dispatcher
chk "a: hub note has the row" "$(grep 'push_build verdict' "$T/hub" | grep -c ' | HEADLESS OK')" 1
chk "a: first rows unchanged" "$(row 1)|$(row 2)|$(row 3)" "ANDROID OK|LINUX OK|WINDOWS OK"

# (b) gate exit 1: HEADLESS FAIL, and the run fails on it
reset; echo fail > "$T/gate_mode"; newm >/dev/null; bash "$SCRIPT"
chk "b: fourth row" "$(row4)" "HEADLESS FAIL"
chk "b: reason" "$(sed -n 4p "$V" | grep -c 'Some tests failed')" 1
chk "b: the gate fails the run" "$(tickres)" "FAIL"
chk "b: the hub run note names the gate" "$(grep -c 'push_build master .*: FAIL.*headless:gate' "$T/hub")" 1
# a platform that was not built still fails the run with the gate green
reset; echo 7 > "$T/android_rc"; newm >/dev/null; bash "$SCRIPT"
chk "b2: android red is FAIL with headless ok" "$(sed -n 1p "$V" | cut -d' ' -f1,2)|$(row4)" "ANDROID FAIL|HEADLESS OK"
chk "b2: tick says FAIL" "$(tickres)" "FAIL"

# gate exit 2: off, not FAIL
reset; echo usage > "$T/gate_mode"; newm >/dev/null; bash "$SCRIPT"
chk "exit2: off" "$(row4)" "HEADLESS off"

# timeout: FAIL with the word timeout
reset; echo slow > "$T/gate_mode"; export PB_HEADLESS_TIMEOUT=1; newm >/dev/null; bash "$SCRIPT"
chk "timeout: FAIL" "$(row4)" "HEADLESS FAIL"
chk "timeout: reason says timeout" "$(sed -n 4p "$V" | grep -c timeout)" 1
unset PB_HEADLESS_TIMEOUT

# (c) PB_HEADLESS=0: off, the gate is never called
reset; export PB_HEADLESS=0; newm >/dev/null; bash "$SCRIPT"
chk "c: row off" "$(row4)" "HEADLESS off"
chk "c: gate never called" "$(ls "$T/gate_called" 2>/dev/null | wc -l)" 0
chk "c: four rows" "$(wc -l < "$V")" 4
chk "c: a required gate that is off fails the run" "$(grep -c 'push_build master .*: FAIL.*headless:off/disabled' "$T/hub")" 1
unset PB_HEADLESS

# (d) no headless.line (no stub, the build tree has no gate script): HEADLESS off
reset; unset PB_HEADLESS_CMD; newm >/dev/null; bash "$SCRIPT"
chk "d: row off" "$(row4)" "HEADLESS off"
chk "d: four rows" "$(wc -l < "$V")" 4
chk "d: gate never called" "$(ls "$T/gate_called" 2>/dev/null | wc -l)" 0
rm -f "$S/master/headless.line"; chk "d: line removed" "$(ls "$S/master/headless.line" 2>/dev/null | wc -l)" 0

# (e) an executable console without the console env: the gate is called without --core (core=skip), not with a usage error
printf '#!/bin/sh\nexit 0\n' > "$T/con"; chmod +x "$T/con"
reset; rm -f "$T/gate_args"; newm >/dev/null
( export PB_HEADLESS_CMD="sh $T/gate.sh" BC_CONSOLE_BIN="$T/con" PB_CONSOLE_FROM_SHA=0; unset BARECHAT_HS WL_USER_A WL_USER_B; bash "$SCRIPT" )
chk "e: gate args without console env" "$(cat "$T/gate_args")" "args="
chk "e: fourth row" "$(row4)" "HEADLESS OK"
# (f) console plus its env: --core console
reset; rm -f "$T/gate_args"; newm >/dev/null
( export PB_HEADLESS_CMD="sh $T/gate.sh" BC_CONSOLE_BIN="$T/con" PB_CONSOLE_FROM_SHA=0 BARECHAT_HS=http://hs.example WL_USER_A=a WL_USER_B=b; bash "$SCRIPT" )
chk "f: gate args with console env" "$(cat "$T/gate_args")" "args=--core console"

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
