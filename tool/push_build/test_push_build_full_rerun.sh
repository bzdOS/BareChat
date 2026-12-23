#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_FULL_RERUN_TEST
# purpose: Check push_build.sh --full-rerun with stubs; nothing real is built or touched.
# intent: Covers: a normal tick on a sha that has a verdict runs nothing; --full-rerun on the same
#   sha runs the pipeline once with build reuse off (a tool-only change that a normal tick reuses is
#   built again); it does not run publish, branches or keep-one (each is seen running in a normal
#   tick first); a busy lock gives exit 0 and no run.
# context: Usage: tool/push_build/test_push_build_full_rerun.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
# END_PUSH_BUILD_FULL_RERUN_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
G() { GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" "$@"; }
newc() { # a commit adding one file at the given path (or an empty root) on top of master
  local p t n b ix="$T/ix"
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then
    b="$(printf '%s' "$RANDOM" | git -C "$C" hash-object -w --stdin)"
    rm -f "$ix"; GIT_INDEX_FILE="$ix" git -C "$C" read-tree "$p"
    GIT_INDEX_FILE="$ix" git -C "$C" update-index --add --cacheinfo "100644,$b,$1"
    t="$(GIT_INDEX_FILE="$ix" git -C "$C" write-tree)"
    n="$(G commit-tree "$t" -p "$p" -m "c $1")"
  else
    t="$(git -C "$C" hash-object -t tree -w /dev/null)"; n="$(G commit-tree "$t" -m root)"
  fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
printf '#!/bin/sh\necho "$1 $2" >> "%s/procs"\nexit 0\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf 'echo abuild >> "%s/alog"\necho apk > "$3/app-x86_64-release.apk"\necho apk > "$3/app-arm64-v8a-release.apk"\n' "$T" > "$T/abuild.sh"
printf 'echo ascn >> "%s/alog"\n' "$T" > "$T/ascn.sh"
printf 'echo "$@" >> "%s/keepone"\n' "$T" > "$T/keepone.py"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
mkdir -p "$T/pub"
export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_PUBLISH_ROOT="$T/pub" PB_DELETE_MERGED=1 PB_KEEP_ONE_ROOT="$T/ko" PB_KEEP_ONE_ROLES=x PB_KEEP_ONE_TOOL="$T/keepone.py"
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x
# the run checks the device's screen before the scenario: this adb names the expected one
printf '#!/bin/sh\ncase "$*" in *"shell wm size"*) echo "Physical size: 400x898" ;; *"shell wm density"*) echo "Physical density: 156" ;; esac\n' > "$T/adb.sh"; chmod +x "$T/adb.sh"; export PB_ADB="$T/adb.sh"
export PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/ascn.sh"
# python3 is replaced by a logging stand-in for keep-one only
mkdir -p "$T/bin"; printf '#!/bin/sh\ncase "$1" in *keepone.py) shift; echo "$@" >> "%s/keepone";; *) exec /usr/bin/python3 "$@";; esac\n' "$T" > "$T/bin/python3"; chmod +x "$T/bin/python3"
export PATH="$T/bin:$PATH"
J="$S/journal.tsv"
n() { grep -c "^$2\$" "$1" 2>/dev/null || true; }
tl() { cat "$S/tick.log" 2>/dev/null; }

newc a >/dev/null; bash "$SCRIPT"   # baseline
M1="$(newc lib/a.dart)"
G update-ref refs/heads/task/merged "$(git -C "$C" rev-parse "$M1^")"
export PB_PIPELINE_CMD="bash $T/pipe.sh"
bash "$SCRIPT"                       # builds M1 once: pipeline stub, a verdict row
chk "setup: one run for M1" "$(wc -l < "$T/procs")" 1
chk "setup: verdict row for M1" "$(cut -f2,4 "$J" | grep -c "^$M1	OK")" 1
chk "control: a normal tick runs publish" "$(tl | grep -c 'publish:')" 1
chk "control: a normal tick runs branches (merged task branch deleted)" "$(git -C "$C" rev-parse -q --verify refs/heads/task/merged >/dev/null && echo kept || echo gone)" gone

# (1) normal tick on a sha with a verdict runs nothing
: > "$T/procs"; bash "$SCRIPT"
chk "(1) normal tick on a done sha: no process" "$(wc -l < "$T/procs")" 0
chk "control: a normal tick with no build runs keep-one" "$(wc -l < "$T/keepone" 2>/dev/null || echo 0)" 1

# (2)+(3) full rerun on the same sha: one run, journal row, no publish/branches/keep-one
# (0) a hand run outside the service (no INVOCATION_ID) refuses and records nothing
: > "$T/procs"; rows0="$(wc -l < "$J")"
env -u INVOCATION_ID -u PB_HAND_RERUN bash "$SCRIPT" --full-rerun 2> "$T/hand.err"; rc=$?
chk "(0) hand full rerun outside the service: exit" "$rc" 2
chk "(0) hand full rerun: no process" "$(wc -l < "$T/procs")" 0
chk "(0) hand full rerun: no journal row" "$(wc -l < "$J")" "$rows0"
chk "(0) hand full rerun: says how to order it" "$(grep -c 'full_rerun.request' "$T/hand.err")" 1
export INVOCATION_ID=test-service

G update-ref refs/heads/task/merged2 "$(git -C "$C" rev-parse "$M1^")"
: > "$T/keepone"; rm -f "$S/tick.log"; rows0="$(wc -l < "$J")"
bash "$SCRIPT" --full-rerun; rc=$?
chk "(2) full rerun exit" "$rc" 0
chk "(2) full rerun: process called once" "$(wc -l < "$T/procs")" 1
chk "(2) full rerun: same sha, master" "$(cat "$T/procs")" "$M1 master"
chk "(2) full rerun: log line" "$(tl | grep -c "full rerun of master ${M1:0:12}: reuse off, already_done ignored")" 1
chk "(2) full rerun: one more journal row for the sha" "$(( $(wc -l < "$J") - rows0 )):$(tail -1 "$J" | cut -f2,3,4)" "1:$M1	master	OK"
chk "(3) full rerun: no publish" "$(tl | grep -c 'publish:')" 0
chk "(3) full rerun: no keep-one" "$(tl | grep -c 'keep-one'):$(wc -l < "$T/keepone")" 0:0
chk "(3) full rerun: no branches step (merged task branch kept)" "$(git -C "$C" rev-parse -q --verify refs/heads/task/merged2 >/dev/null && echo kept || echo gone)" kept
chk "(3) full rerun: no BRANCH line" "$(tl | grep -c 'BRANCH')" 0

# (2b) reuse is off: a tool-only change that a normal tick reuses builds again in a rerun
unset PB_PIPELINE_CMD; export PB_LINUX=0 PB_WINDOWS=0
rm -f "$T/alog"; M2="$(newc lib/b.dart)"; bash "$SCRIPT"          # real stub build of M2, writes built.android
rm -f "$T/alog"; M3="$(newc tool/x.sh)"; bash "$SCRIPT"
chk "reuse control: tool-only change is reused by a normal tick" "$(n "$T/alog" abuild):$(n "$T/alog" ascn)" 0:1
rm -f "$T/alog"; bash "$SCRIPT" --full-rerun
chk "(2) full rerun of the done tool-only sha builds (reuse off)" "$(n "$T/alog" abuild):$(n "$T/alog" ascn)" 1:1
rm -f "$T/alog"; M4="$(newc tool/y.sh)"; bash "$SCRIPT"
chk "after a rerun a normal tool-only tick reuses again" "$(n "$T/alog" abuild)" 0

# (4) busy lock: exit 0, nothing runs
export PB_PIPELINE_CMD="bash $T/pipe.sh"; : > "$T/procs"; rows0="$(wc -l < "$J")"
( exec 9> "$S/lock"; flock -n 9 && bash "$SCRIPT" --full-rerun; echo $? > "$T/rc_busy" )
chk "(4) lock busy: exit 0" "$(cat "$T/rc_busy")" 0
chk "(4) lock busy: no process, no row" "$(wc -l < "$T/procs"):$(( $(wc -l < "$J") - rows0 ))" 0:0

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
