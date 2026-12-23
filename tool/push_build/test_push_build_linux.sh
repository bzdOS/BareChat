#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_LINUX_TEST
# purpose: Check the Linux step of push_build.sh with a stub spare_node.sh and stub build.
# intent: Covers: off by default (no call, no line); one master sha gives the Android verdict in the
#   journal and a Linux line (build, then push, run, pull of that sha, the scn id taken from the
#   GATE line); a Linux run that fails, a failing build and a failing push each give a FAIL Linux
#   line naming the step while the Android verdict stays OK; a guard refusal and a failing build
#   quote their reason from the build log instead of the bare no-GATE-line stub; a failing Android pipeline does not
#   stop the Linux line; the evidence is pulled even after a red run; the pulled copy's path
#   (the pull's "pulled: <id> -> <dest>" line) rides in the line (evidence=) and the hub note
#   (Evidence:), on a red run and a green one, and without a pulled line there is no field. A run
#   refused by the node's lock waits for it; a lock still held gives LINUX BUSY and a YELLOW row
#   that the next tick runs again.
# context: Usage: tool/push_build/test_push_build_linux.sh [script]   (defaults to the push_build.sh
#   next to this file; a falsification passes a mutated copy). Prints one summary line.
# END_PUSH_BUILD_LINUX_TEST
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
# Android pipeline stub: rc from $T/android_rc (default 0)
printf '#!/bin/sh\n: > "$3/cores.done"\necho "STAGE stub $1"\nexit "$(cat "%s/android_rc" 2>/dev/null || echo 0)"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
# Linux build stub: fails when $T/build_fail exists (a log line like a real build writes)
printf '#!/bin/sh\necho "lbuild: compile error at src/lib.rs:7"\n[ ! -f "%s/build_fail" ]\n' "$T" > "$T/lbuild.sh"
# spare_node.sh stub: logs the verb and its argument; push fails when $T/push_fail exists; run prints a
# GATE line and returns $T/run_rc (default 0); pull echoes $T/pull_out when it exists (the real
# spare_node.sh pull ends with "pulled: <id> -> <dest>")
cat > "$T/fed.sh" <<EOF
echo "\$1 \$2" >> "$T/fedlog"
[ "\$1" != run ] || echo "\${SPARE_MODE-unset}" >> "$T/modelog"
case "\$1" in
  push) [ ! -f "$T/push_fail" ] ;;
  run) n="\$(cat "$T/busy_n" 2>/dev/null || echo 0)"
       if [ "\$n" -gt 0 ]; then echo \$((n - 1)) > "$T/busy_n"; echo "spare_node_run: another run is active on the node (/var/tmp/wl-runs/.run.lock held); not starting" >&2; exit 2; fi
       echo "\$(cat "$T/gate_line" 2>/dev/null || echo "GATE=1 REPEAT=3 SCENARIO=OK steps=9") table=/var/tmp/wl-runs/scn-20260101-101010/steps.tsv"; exit "\$(cat "$T/run_rc" 2>/dev/null || echo 0)" ;;
  pull) [ ! -f "$T/pull_out" ] || cat "$T/pull_out"; exit 0 ;;
esac
EOF
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_REQUIRED_PLATFORMS=android   # these checks look at the Linux step alone; the run status is in test_push_build_gate3.sh
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
# guard stub: refuses with the rc in $T/guard_rc (a REFUSED line like the real guarded_build.sh
# writes), else runs the build command it is given
printf '[ -f "%s/guard_rc" ] && { echo "guarded_build: REFUSED: stub guard stopped the run" >&2; exit "$(cat "%s/guard_rc")"; }\nexec "$@"\n' "$T" "$T" > "$T/guard.sh"
export PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh"
J="$S/journal.tsv"
# the Android row of the run's verdict3 (the journal status now covers all platforms)
verdict() { sed -n 1p "$S/master/verdict3" | cut -d' ' -f2; }
fedverbs() { cut -d' ' -f1 "$T/fedlog" 2>/dev/null | tr '\n' ' '; }
reset() { rm -f "$T/modelog" "$T/fedlog" "$T/hub" "$T/build_fail" "$T/push_fail" "$T/run_rc" "$T/android_rc" "$T/guard_rc" "$T/canary" "$T/pull_out"; }

newm >/dev/null; bash "$SCRIPT"   # baseline

# off by default
reset; M1="$(newm)"; unset PB_LINUX
bash "$SCRIPT"
chk "off: Android verdict" "$(verdict "$M1")" OK
chk "off: spare_node.sh not called" "$(fedverbs)" ""
chk "off: no linux line" "$(ls "$S"/master/linux.line 2>/dev/null | wc -l)" 0

# on, all green: one sha, an Android line and a Linux line
reset; export PB_LINUX=1; M2="$(newm)"
bash "$SCRIPT"
chk "on: Android verdict" "$(verdict "$M2")" OK
chk "on: spare node verbs in order" "$(fedverbs)" "push run pull "
chk "on: push and run got the same sha" "$(awk '$1!="pull" {print $2}' "$T/fedlog" | sort -u)" "$M2"
chk "on: run was started in full mode by default" "$(cat "$T/modelog")" full
chk "on: pull got the scn id from the GATE line" "$(grep '^pull' "$T/fedlog")" "pull scn-20260101-101010"
chk "on: linux line OK" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX OK step=-"
chk "on: hub has the Android note and the Linux note" "$(grep -c 'push_build master' "$T/hub"):$(grep -c 'push_build linux .*: OK' "$T/hub")" "1:1"

# Linux run red: Android stays OK, evidence still pulled
reset; echo 1 > "$T/run_rc"; M3="$(newm)"
bash "$SCRIPT"
chk "run red: Android verdict intact" "$(verdict "$M3")" OK
chk "run red: linux FAIL step=run" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX FAIL step=run"
chk "run red: pull still done" "$(fedverbs)" "push run pull "

# Linux build red: nothing pushed
reset; : > "$T/build_fail"; M4="$(newm)"
bash "$SCRIPT"
chk "build red: Android verdict intact" "$(verdict "$M4")" OK
chk "build red: linux FAIL step=build" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX FAIL step=build"
chk "build red: spare node not called" "$(fedverbs)" ""
chk "build red: reason quoted in the line" "$(grep -c 'lbuild: compile error at src/lib.rs:7' "$S/master/linux.line")" 1

# push red
reset; : > "$T/push_fail"; M5="$(newm)"
bash "$SCRIPT"
chk "push red: Android verdict intact" "$(verdict "$M5")" OK
chk "push red: linux FAIL step=push" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX FAIL step=push"
chk "push red: no run" "$(fedverbs)" "push "

# Android red does not stop Linux
reset; echo 1 > "$T/android_rc"; M6="$(newm)"
bash "$SCRIPT"
chk "android red: verdict FAIL" "$(verdict "$M6")" FAIL
chk "android red: Linux still ran" "$(fedverbs)" "push run pull "
chk "android red: linux line OK" "$(cut -d' ' -f1,2 "$S/master/linux.line")" "LINUX OK"

# guard refusal (stub exit 2): step guard, Android intact, nothing built or pushed
reset; echo 2 > "$T/guard_rc"; M7="$(newm)"
bash "$SCRIPT"
chk "guard stub refusal: Android verdict intact" "$(verdict "$M7")" OK
chk "guard stub refusal: linux FAIL step=guard" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX FAIL step=guard"
chk "guard stub refusal: spare node not called" "$(fedverbs)" ""
chk "guard stub refusal: reason quoted in the line" "$(grep -c 'guarded_build: REFUSED: stub guard stopped the run' "$S/master/linux.line")" 1
chk "guard stub refusal: bare stub absent" "$(grep -c 'no GATE line' "$S/master/linux.line")" 0

# the real guarded_build.sh: it needs a running parent (this test itself), no ffmpeg, a fake thermal zone
# (the stub build tree is empty, so the wrapper is named by path; the real default is the tree's own copy)
export PB_LINUX_GUARD_CMD="bash $HERE/../linux/guarded_build.sh --nvr-parent ^bash.[^.]*test_push_build_linux --"
mkdir -p "$T/thermal/thermal_zone0"; echo x86_pkg_temp > "$T/thermal/thermal_zone0/type"; echo 50000 > "$T/thermal/thermal_zone0/temp"
export GUARD_MIN_AGE=0 GUARD_MIN_FFMPEG=0 GUARD_WAIT_MAX=0 \
  GUARD_CANARY="$T/canary" GUARD_THERMAL_ROOT="$T/thermal" GUARD_LOG="$T/guard.tsv"
reset; M8="$(newm)"
bash "$SCRIPT"
chk "real guard, clear: linux line OK" "$(cut -d' ' -f1,2 "$S/master/linux.line")" "LINUX OK"
reset; : > "$T/canary"; M9="$(newm)"
bash "$SCRIPT"
chk "canary: Android verdict intact" "$(verdict "$M9")" OK
chk "canary: linux FAIL step=guard" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX FAIL step=guard"
chk "canary: spare node not called" "$(fedverbs)" ""
reset; echo 90000 > "$T/thermal/thermal_zone0/temp"; M10="$(newm)"
bash "$SCRIPT"
chk "heat: Android verdict intact" "$(verdict "$M10")" OK
chk "heat: linux FAIL step=guard" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX FAIL step=guard"
echo 50000 > "$T/thermal/thermal_zone0/temp"
reset; : > "$T/build_fail"; M11="$(newm)"
bash "$SCRIPT"
chk "real guard, build fails: step=build not guard" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX FAIL step=build"

# full mode needs a gated green GATE line; the stub prints what $T/gate_line holds
gl() { printf '%s' "$1" > "$T/gate_line"; }
lv() { cut -d' ' -f1,2,3 "$S/master/linux.line"; }
reset; gl "GATE=0 REPEAT=20 SCENARIO=OK steps=9"; M12="$(newm)"; bash "$SCRIPT"
chk "full, GATE=0: LINUX FAIL step=ungated" "$(lv)" "LINUX FAIL step=ungated"
chk "full, GATE=0: Android verdict intact" "$(verdict "$M12")" OK
reset; gl "GATE=1 REPEAT=0 SCENARIO=OK steps=9"; M13="$(newm)"; bash "$SCRIPT"
chk "full, REPEAT=0: ungated" "$(lv)" "LINUX FAIL step=ungated"
reset; gl "GATE=1 REPEAT=20 SCENARIO=FAIL step=x steps=9"; M14="$(newm)"; bash "$SCRIPT"
chk "full, SCENARIO=FAIL on rc 0: not OK" "$(lv | cut -d' ' -f1,2)" "LINUX FAIL"
reset; gl "GATE=1 REPEAT=20 SCENARIO=OK steps=9"; M15="$(newm)"; bash "$SCRIPT"
chk "full, gated green: LINUX OK" "$(lv)" "LINUX OK step=-"
# explicit lite keeps the short run and accepts GATE=0 REPEAT=1
reset; gl "GATE=0 REPEAT=1 SCENARIO=OK steps=3"; M16="$(newm)"; PB_SPARE_MODE=lite bash "$SCRIPT"
chk "lite explicit: mode passed" "$(cat "$T/modelog")" lite
chk "lite explicit: GATE=0 accepted" "$(lv)" "LINUX OK step=-"
rm -f "$T/gate_line"

# the pulled copy's path (the pull's own "pulled: <id> -> <dest>") rides in the line and the
# note: the GATE line's table= path is the node's wl-runs and nothing on this side keeps it
reset; printf 'pulled: scn-20260101-101010 -> /x/pulled/scn-20260101-101010\n' > "$T/pull_out"
echo 1 > "$T/run_rc"; M17="$(newm)"
bash "$SCRIPT"
chk "red run: evidence path in the line" "$(grep -c ' evidence=/x/pulled/scn-20260101-101010' "$S/master/linux.line")" 1
chk "red run: evidence path in the hub note" "$(grep -c 'Evidence: /x/pulled/scn-20260101-101010' "$T/hub")" 1
chk "red run: line fields unchanged" "$(cut -d' ' -f1,2,3 "$S/master/linux.line")" "LINUX FAIL step=run"
reset; printf 'pulled: scn-20260101-101010 -> /x/pulled/scn-20260101-101010\n' > "$T/pull_out"; M18="$(newm)"
bash "$SCRIPT"
chk "green run: evidence path in the line" "$(grep -c ' evidence=/x/pulled/scn-20260101-101010' "$S/master/linux.line")" 1
reset; M19="$(newm)"
bash "$SCRIPT"
chk "no pulled line: no evidence field" "$(grep -c ' evidence=' "$S/master/linux.line")" 0
rm -f "$T/pull_out"

# BUSY (owner 30.11: a busy screen is a yellow master): the node refuses because another run holds
# its lock. Freed while waiting: the run goes on and is judged as usual. Still held: LINUX BUSY,
# the journal row YELLOW (not OK, not FAIL), and the same sha runs again on the next tick.
export PB_LINUX_BUSY_POLL=0
reset; rm -f "$T/busy_n"; echo 2 > "$T/busy_n"; M20="$(newm)"; PB_LINUX_BUSY_WAIT=5 bash "$SCRIPT"
chk "busy, freed while waiting: LINUX OK" "$(lv)" "LINUX OK step=-"
chk "busy, freed while waiting: three run calls" "$(grep -c '^run ' "$T/fedlog")" 3
chk "busy, freed while waiting: journal OK" "$(awk -F'\t' -v s="$M20" '$2==s {v=$4} END {print v}' "$J")" OK
reset; echo 99 > "$T/busy_n"; M21="$(newm)"; PB_LINUX_BUSY_WAIT=0 bash "$SCRIPT"
chk "busy, still held: LINUX BUSY step=busy" "$(lv)" "LINUX BUSY step=busy"
chk "busy, still held: no pull" "$(grep -c '^pull ' "$T/fedlog")" 0
chk "busy, still held: journal YELLOW" "$(awk -F'\t' -v s="$M21" '$2==s {v=$4} END {print v}' "$J")" YELLOW
chk "busy, still held: hub says busy, not failed" "$(grep -c 'LINUX BUSY' "$T/hub"):$(grep -c 'LINUX FAIL' "$T/hub")" 1:0
chk "busy, still held: Android verdict intact" "$(verdict "$M21")" OK
reset; echo 0 > "$T/busy_n"; PB_LINUX_BUSY_WAIT=0 bash "$SCRIPT"
chk "yellow sha runs again on the next tick" "$(grep -c '^run ' "$T/fedlog")" 1
chk "yellow sha rerun: now LINUX OK" "$(lv)" "LINUX OK step=-"
rm -f "$T/busy_n"; unset PB_LINUX_BUSY_POLL

# the reused bundle is carried into the run and pushed from there, whatever the build tree holds by then
printf 'echo built >> "%s/lbuilds"\nmkdir -p build/linux/x64/release/bundle && echo bin > build/linux/x64/release/bundle/barechat\n' "$T" > "$T/lbuild.sh"
printf 'echo "$SPARE_BUNDLE" > "%s/pushed"\n' "$T" > "$T/seen.sh"; sed -i "s#^  push) #  push) sh \"$T/seen.sh\"; #" "$T/fed.sh"
toolc() { # a commit that adds one file under tool/
  local p n b ix="$T/ix"
  p="$(git -C "$C" rev-parse refs/heads/master)"; b="$(printf '%s' "$1" | git -C "$C" hash-object -w --stdin)"
  rm -f "$ix"; GIT_INDEX_FILE="$ix" git -C "$C" read-tree "$p"; GIT_INDEX_FILE="$ix" git -C "$C" update-index --add --cacheinfo "100644,$b,tool/$1"
  n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$(GIT_INDEX_FILE="$ix" git -C "$C" write-tree)" -p "$p" -m "tool $1")"
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
reset; M22="$(newm)"; bash "$SCRIPT"
rm -rf "$T/wt/build"
reset; M23="$(toolc a.sh)"; bash "$SCRIPT"
chk "reuse: no second build" "$(wc -l < "$T/lbuilds")" 1
chk "reuse: the bundle is in the run that reused it" "$([ -f "$S/run-${M23:0:12}/linux-bundle/barechat" ] && echo y || echo n)" y
chk "reuse: pushed from the run directory" "$(cat "$T/pushed")" "$S/run-${M23:0:12}/linux-bundle"
chk "reuse: line names the built sha" "$(grep -c "build=reused:${M22:0:12}" "$S/master/linux.line")" 1

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
