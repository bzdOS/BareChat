#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_GATE3_TEST
# purpose: Check that the master run status of push_build.sh (journal row and hub line) is decided
#   by the three platform builds and the headless gate, that a screen scenario failure is an audit
#   finding, that a required platform or gate that is off fails the run, and that a changed set of
#   enabled platforms runs the same commit again.
# intent: A: Android OK with a Linux or Windows that was not built gives FAIL in the journal and in
#   the hub line, and the line names platform and step; all three green gives OK. B: with
#   PB_REQUIRED_PLATFORMS unset (default android,linux,windows,headless) a platform that is off gives
#   FAIL with step off/disabled; PB_REQUIRED_PLATFORMS=android lets it stay OK. D: a red Linux node run
#   or Windows guest scenario after the build leaves the run OK, marks the row audit=screen and names
#   the step in the journal note and the hub line; a red or missing gate fails the run. C: the journal row ends with platforms=<set>; the
#   same commit with the same set is not run again, with another set it is; an old row without the
#   field counts as platforms=android; a BASELINE row matches any set.
# context: Usage: tool/push_build/test_push_build_gate3.sh [script]   (a falsification passes the old
#   script). All platform commands are stubs; no device, node or guest is touched.
# END_PUSH_BUILD_GATE3_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"; J="$S/journal.tsv"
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
printf '#!/bin/sh\necho "STAGE stub $1"\nexit 0\n' > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '[ ! -f "%s/lbuild_fail" ]\n' "$T" > "$T/lbuild.sh"
printf 'exec "$@"\n' > "$T/guard.sh"
printf 'case "$1" in run) if [ -f "%s/lrun_fail" ]; then echo "GATE=1 REPEAT=1 SCENARIO=FAIL step=g2_react table=/x/scn-20260101-101010/steps.tsv"; exit 1; fi; echo "GATE=1 REPEAT=1 SCENARIO=OK steps=9 table=/x/scn-20260101-101010/steps.tsv";; esac\nexit 0\n' "$T" > "$T/fed.sh"
printf '[ ! -f "%s/ping_fail" ] || { echo "no answer"; exit 1; }\n' "$T" > "$T/ping.sh"
printf 'exit 0\n' > "$T/ret.sh"
printf '[ ! -f "%s/wscn_fail" ] || { echo "SCENARIO: FAIL step=reconnect"; exit 1; }\necho "SCENARIO: OK steps=7/7"\nexit 0\n' "$T" > "$T/winscn.sh"
printf '[ ! -f "%s/gate_fail" ] || { echo "HEADLESS GATE: FAIL stub"; exit 1; }\necho "HEADLESS GATE: OK stub"\n' "$T" > "$T/hl.sh"
printf 'echo "OK guest_release: sha=abc"\n' > "$T/winbuild.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" PB_SPARE_CMD="bash $T/fed.sh"
printf 'x\n' > "$T/stand.acc"; export STAND_ACCOUNTS_FILE="$T/stand.acc"   # the Windows step needs a readable stand accounts file
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_SCENARIO_CMD="bash $T/winscn.sh"
export PB_HEADLESS_CMD="sh $T/hl.sh"   # the gate is required by default; green unless a case says otherwise
unset PB_REQUIRED_PLATFORMS PB_LINUX PB_WINDOWS PB_HEADLESS
reset() { rm -f "$T/hub" "$T/lbuild_fail" "$T/ping_fail" "$T/lrun_fail" "$T/wscn_fail" "$T/gate_fail"; }
jnote() { awk -F'\t' -v s="$1" '$2==s && $3=="master" {v=$7} END {print v}' "$J"; }
jv() { awk -F'\t' -v s="$1" '$2==s && $3=="master" {v=$4} END {print v}' "$J"; }   # last journal verdict of a sha
jstep() { awk -F'\t' -v s="$1" '$2==s && $3=="master" {v=$8} END {print v}' "$J"; }
rows() { awk -F'\t' -v s="$1" '$2==s' "$J" | wc -l; }
runline() { grep "push_build master ${1:0:12}:" "$T/hub"; }
newm >/dev/null; bash "$SCRIPT"   # baseline

# ---- A: the run status covers all three platforms ----
export PB_LINUX=1 PB_WINDOWS=1
reset; MA="$(newm)"; bash "$SCRIPT"
chk "A green: journal OK" "$(jv "$MA")" OK
chk "A green: hub line OK" "$(runline "$MA" | grep -c ': OK (')" 1
reset; : > "$T/lbuild_fail"; MB="$(newm)"; bash "$SCRIPT"
chk "A linux red: journal FAIL" "$(jv "$MB")" FAIL
chk "A linux red: journal step names platform and step" "$(jstep "$MB")" "step=linux:build"
chk "A linux red: hub line FAIL naming linux:build" "$(runline "$MB" | grep -c ': FAIL (.*linux:build')" 1
reset; : > "$T/ping_fail"; MC="$(newm)"; bash "$SCRIPT"
chk "A windows red: journal FAIL" "$(jv "$MC")" FAIL
chk "A windows red: hub line FAIL naming windows:guest" "$(runline "$MC" | grep -c ': FAIL (.*windows:guest')" 1

# ---- D: a screen scenario failure is an audit finding; the gate decides ----
reset; : > "$T/lrun_fail"; : > "$T/wscn_fail"; MS="$(newm)"; bash "$SCRIPT"
chk "D screen red: journal OK" "$(jv "$MS")" OK
chk "D screen red: step column empty" "$(jstep "$MS")" "step=-"
chk "D screen red: note names both steps" "$(jnote "$MS" | grep -c 'audit=linux:g2_react,windows:reconnect')" 1
chk "D screen red: hub line OK with the audit" "$(runline "$MS" | grep -c ': OK (.*Screen audit red (not part of the verdict): linux:g2_react,windows:reconnect')" 1
chk "D screen red: rows keep FAIL and gain audit=screen" "$(grep -cE '^(LINUX|WINDOWS) FAIL .* audit=screen' "$S/master/verdict3")" 2
reset; : > "$T/gate_fail"; MT="$(newm)"; bash "$SCRIPT"
chk "D gate red: journal FAIL" "$(jv "$MT")" FAIL
chk "D gate red: step names the gate" "$(jstep "$MT")" "step=headless:gate"
reset; : > "$T/gate_fail"; : > "$T/wscn_fail"; MU="$(newm)"; bash "$SCRIPT"
chk "D gate red with a screen red: FAIL names only the gate" "$(jstep "$MU")" "step=headless:gate"
chk "D gate red with a screen red: audit still noted" "$(jnote "$MU" | grep -c 'audit=windows:reconnect')" 1
reset; MV="$(newm)"; ( unset PB_HEADLESS_CMD; bash "$SCRIPT" )
chk "D gate missing: journal FAIL" "$(jv "$MV")" FAIL
chk "D gate missing: step off/disabled" "$(jstep "$MV")" "step=headless:off/disabled"
reset; MW="$(newm)"; ( unset PB_HEADLESS_CMD; export PB_REQUIRED_PLATFORMS=android,linux,windows; bash "$SCRIPT" )
chk "D gate missing but not required: journal OK" "$(jv "$MW")" OK

# ---- B: a required platform that is off fails the run ----
unset PB_LINUX PB_WINDOWS
reset; MD="$(newm)"; bash "$SCRIPT"
chk "B default required, both off: journal FAIL" "$(jv "$MD")" FAIL
chk "B step names both off platforms" "$(jstep "$MD")" "step=linux:off/disabled,windows:off/disabled"
chk "B hub line names LINUX off step" "$(runline "$MD" | grep -c ': FAIL (.*linux:off/disabled')" 1
export PB_LINUX=1
reset; ME="$(newm)"; bash "$SCRIPT"
chk "B only windows off: journal FAIL" "$(jv "$ME")" FAIL
chk "B only windows off: step" "$(jstep "$ME")" "step=windows:off/disabled"
unset PB_LINUX
export PB_REQUIRED_PLATFORMS=android
reset; MF="$(newm)"; bash "$SCRIPT"
chk "B required=android, others off: journal OK" "$(jv "$MF")" OK
unset PB_REQUIRED_PLATFORMS

# ---- C: a changed platform set runs the same commit again ----
export PB_REQUIRED_PLATFORMS=android
reset; MG="$(newm)"; bash "$SCRIPT"
chk "C first run: one row" "$(rows "$MG")" 1
chk "C first run: platforms=android in the row" "$(awk -F'\t' -v s="$MG" '$2==s {print $10}' "$J")" "platforms=android"
bash "$SCRIPT"
chk "C same set: not run again" "$(rows "$MG")" 1
export PB_LINUX=1
bash "$SCRIPT"
chk "C linux switched on: same commit run again" "$(rows "$MG")" 2
chk "C second row records android,linux" "$(awk -F'\t' -v s="$MG" '$2==s {p=$10} END {print p}' "$J")" "platforms=android,linux"
bash "$SCRIPT"
chk "C same new set: not run again" "$(rows "$MG")" 2
# old row without the field: read as platforms=android
unset PB_LINUX
reset; MH="$(newm)"
printf '2026-01-01T00:00:00Z\t%s\tmaster\tOK\t5\ttk-0001\trc=0\tstep=-\tdelays=-\n' "$MH" >> "$J"
bash "$SCRIPT"
chk "C old row, android set: counts as done" "$(rows "$MH")" 1
export PB_LINUX=1
bash "$SCRIPT"
chk "C old row, linux on: run again (old row is android)" "$(rows "$MH")" 2
# BASELINE row matches any set
MI="$(newm)"
printf '2026-01-01T00:00:00Z\t%s\tmaster\tBASELINE\t0\t-\tfirst tick\n' "$MI" >> "$J"
bash "$SCRIPT"
chk "C BASELINE row: matches any set, nothing built" "$(rows "$MI")" 1

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
