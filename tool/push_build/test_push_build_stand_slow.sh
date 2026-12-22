#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_STAND_SLOW_TEST
# purpose: Check the STAND-SLOW verdict of push_build.sh with stubbed probes. No stand, guest or
#   spare node is touched.
# intent: Covers: a Linux sign-in failure with a fast stand keeps FAIL and carries the measurement
#   in the line; a slow or absent stand renames the verdict STAND-SLOW (still red: the journal row
#   stays, a second tick does not rerun, the run status names the platform and step instead of
#   off/disabled); no probe channel keeps FAIL with stand:unprobed; a non-sign-in failure is never
#   probed; the Windows login failure is probed the same way.
# context: Usage: tool/push_build/test_push_build_stand_slow.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
# END_PUSH_BUILD_STAND_SLOW_TEST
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
printf '#!/bin/sh\nexit 0\n' > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
# headless gate stub: both parts ran and passed (headless is required by default)
printf 'echo "HEADLESS GATE: OK app=ok core=console:ok"\n' > "$T/hl.sh"; export PB_HEADLESS_CMD="sh $T/hl.sh"
# probe stub: prints the file's content and marks that it ran
printf 'touch "%s/probe_called"\ncat "%s/probe_out" 2>/dev/null || printf "200 0.01\\n"\n' "$T" "$T" > "$T/probe.sh"
# spare stub: push/pull ok; run prints the GATE line of its mode and fails
printf '#!/bin/sh\ncase "$1" in\n  push) exit 0 ;;\n  pull) exit 0 ;;\n  run)\n    m="$(cat "%s/spare_mode" 2>/dev/null || echo login)"\n    case "$m" in\n      login) echo "GATE=1 REPEAT=20 SCENARIO=FAIL step=login_a table=/var/tmp/x/scn-t1/steps.tsv"; exit 1 ;;\n      restart) echo "GATE=1 REPEAT=20 SCENARIO=FAIL step=restart app did not return"; exit 1 ;;\n    esac ;;\nesac\nexit 0\n' "$T" "$T" "$T" > "$T/spare.sh"
# windows stubs
printf '#!/bin/sh\nexit 0\n' > "$T/ret.sh"
printf 'echo build ok\n' > "$T/winbuild.sh"
printf 'm="$(cat "%s/scn_mode" 2>/dev/null || echo ok)"\ncase "$m" in\n  ok) echo "SCENARIO: OK steps=7/7"; exit 0 ;;\n  login) echo "SCENARIO: FAIL step=login sign-in refused: server did not answer in time"; exit 1 ;;\n  restart) echo "SCENARIO: FAIL step=restart app did not return"; exit 1 ;;\nesac\nexit 1\n' "$T" "$T" > "$T/winscn.sh"
printf 'x\n' > "$T/stand.acc"; export STAND_ACCOUNTS_FILE="$T/stand.acc"

export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_LINUX=1 PB_WINDOWS=1
export PB_LINUX_GUARD_CMD="bash $T/noop_guard.sh" PB_LINUX_BUILD_CMD="bash $T/noop_build.sh" PB_SPARE_CMD="bash $T/spare.sh"
export PB_WIN_PING_CMD="true" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_EXIT_GUARD_CMD=true PB_WIN_SCENARIO_CMD="bash $T/winscn.sh"
printf '#!/bin/sh\nexit 0\n' > "$T/noop_guard.sh"; printf '#!/bin/sh\nexit 0\n' > "$T/noop_build.sh"
unset SPARE_SSH FR_ENV_FILE PB_LINUX_PROBE_CMD PB_WIN_PROBE_CMD || true
export PB_PIN_FILE="$T/pinned-runs.txt"   # never the live pin list
J="$S/journal.tsv"
lstate() { awk '{print $2}' "$S/master/linux.line" 2>/dev/null; }
wstate() { awk '{print $2}' "$S/master/windows.line" 2>/dev/null; }
lstand() { grep -o 'stand:[^=]*' "$S/master/linux.line" 2>/dev/null | tr -s ' '; }
rows() { wc -l < "$J" 2>/dev/null; }
reset() { rm -f "$T/spare_mode" "$T/scn_mode" "$T/probe_out" "$T/probe_called" "$T/hub"; }

newm >/dev/null; bash "$SCRIPT"   # baseline
mkdir -p "$T/wt"

# 1: Linux sign-in failure, fast stand -> FAIL keeps, measurement in the line
reset; echo login > "$T/spare_mode"; echo "200 0.01" > "$T/probe_out"; export PB_LINUX_PROBE_CMD="bash $T/probe.sh"
M1="$(newm)"; bash "$SCRIPT"
chk "linux fast: state" "$(lstate)" FAIL
chk "linux fast: measurement" "$(lstand)" "stand: 0.01s/200 0.01s/200 0.01s/200"

# 2: slow stand (timeout code) -> STAND-SLOW, still red, no rerun
reset; rm -f "$PB_PIN_FILE"; echo "000 5.60" > "$T/probe_out"
M2="$(newm)"; bash "$SCRIPT"; r2="$(rows)"
chk "linux slow: state" "$(lstate)" STAND-SLOW
chk "linux slow: measurement" "$(lstand)" "stand: 5.60s/000 5.60s/000 5.60s/000"
chk "linux slow: run status names platform" "$(grep -c 'linux:login_a' "$T/hub")" 1
chk "linux slow: no off/disabled" "$(grep -c 'off/disabled' "$T/hub")" 0
chk "linux slow: run is pinned" "$(grep -cx 'scn-t1' "$PB_PIN_FILE" 2>/dev/null)" 1
bash "$SCRIPT"; chk "linux slow: no rerun" "$(rows)" "$r2"

# 3: no probe channel -> FAIL with stand:unprobed
reset; unset PB_LINUX_PROBE_CMD
M3="$(newm)"; bash "$SCRIPT"
chk "linux unprobed: state" "$(lstate)" FAIL
chk "linux unprobed: note" "$(lstand)" "stand:unprobed"

# 4: non-sign-in failure is never probed
reset; echo restart > "$T/spare_mode"; export PB_LINUX_PROBE_CMD="bash $T/probe.sh"
M4="$(newm)"; bash "$SCRIPT"
chk "linux restart: state" "$(lstate)" FAIL
chk "linux restart: probe not called" "$(ls "$T/probe_called" 2>/dev/null | wc -l)" 0
chk "linux restart: no stand text" "$(grep -c 'stand:' "$S/master/linux.line")" 0

# 5: Windows sign-in failure, slow stand -> STAND-SLOW with the measurement in the reason
reset; echo login > "$T/scn_mode"; echo "200 3.20" > "$T/probe_out"; export PB_WIN_PROBE_CMD="bash $T/probe.sh"
M5="$(newm)"; bash "$SCRIPT"
chk "win slow: state" "$(wstate)" STAND-SLOW
chk "win slow: measurement" "$(grep -o 'stand:[^=]*' "$S/master/windows.line" | tr -s ' ')" "stand: 3.20s/200 3.20s/200 3.20s/200"
chk "win slow: run status names platform" "$(grep -c 'windows:login' "$T/hub")" 1

# 6: Windows sign-in failure, fast stand -> FAIL keeps, measurement still in the line
reset; echo login > "$T/scn_mode"; echo "200 0.02" > "$T/probe_out"
M6="$(newm)"; bash "$SCRIPT"
chk "win fast: state" "$(wstate)" FAIL
chk "win fast: measurement" "$(grep -o 'stand:[^=]*' "$S/master/windows.line" | tr -s ' ')" "stand: 0.02s/200 0.02s/200 0.02s/200"

# 7: Windows non-sign-in failure is never probed
reset; echo restart > "$T/scn_mode"; echo restart > "$T/spare_mode"
M7="$(newm)"; bash "$SCRIPT"
chk "win restart: state" "$(wstate)" FAIL
chk "win restart: probe not called" "$(ls "$T/probe_called" 2>/dev/null | wc -l)" 0

# 8: Windows sign-in failure with no stand address -> FAIL with stand:unprobed, nothing probed
reset; echo login > "$T/scn_mode"; unset PB_WIN_PROBE_CMD PB_WIN_HOMESERVER PB_HOMESERVER
M8="$(newm)"; bash "$SCRIPT"
chk "win unprobed: state" "$(wstate)" FAIL
chk "win unprobed: note" "$(grep -c 'stand:unprobed' "$S/master/windows.line")" 1

rm -f "$T/probe_called"
printf 'TEST: %s %d/%d\n' "$([ "$fail" = 0 ] && echo OK || echo FAIL)" "$((total - fail))" "$total"
[ "$fail" = 0 ]
