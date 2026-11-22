#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_MASTER_ONLY_TEST
# purpose: Check that push_build.sh builds only the tip of the canon master.
# intent: One command, one summary line. Covers: a task/* tip is not built, a master tip
#   is built once, a repeated tick on the same sha does not build, two commits between
#   ticks give one build of the newest, task_* directories are removed while the master
#   directory stays, a symlink task_* pointing outside is not followed, and the run.log
#   of the last verdict lives while the next run builds and until its verdict.
# context: Usage: tool/push_build/test_push_build_master_only.sh [script]   (script defaults
#   to the push_build.sh next to this file; a falsification passes a mutated copy)
# END_PUSH_BUILD_MASTER_ONLY_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" = "$3" ]; then :; else fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
newm() { # a new empty commit on top of the canon master (or a root one), prints its sha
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
printf '#!/bin/sh\necho "$1 $2" >> "%s/runs"\n[ -f "%s/state/master/run.log" ] && cat "%s/state/master/run.log" > "%s/during"\necho "STAGE stub $1"\nexit 0\n' "$T" "$T" "$T" "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
chmod +x "$T/pipe.sh" "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_REQUIRED_PLATFORMS=android   # Android-only suite; platform gating is in test_push_build_gate3.sh
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="$T/pipe.sh" PB_HUB_CMD="$T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
runs() { [ -f "$T/runs" ] && wc -l < "$T/runs" || echo 0; }
J="$S/journal.tsv"

M0="$(newm)"
git -C "$C" update-ref refs/heads/task/old "$M0"
bash "$SCRIPT"
chk "first tick builds nothing" "$(runs)" 0
chk "first tick baselines the master tip only" "$(cut -f2,3,4 "$J")" "$(printf '%s\tmaster\tBASELINE' "$M0")"

# a task/* branch is not built
git -C "$C" update-ref refs/heads/task/probe "$(newm)"
git -C "$C" update-ref refs/heads/master "$M0"
git -C "$C" update-ref refs/heads/task/probe2 "$(git -C "$C" rev-parse refs/heads/task/probe)"
bash "$SCRIPT"
chk "a task/* tip is not built" "$(runs)" 0
chk "a task/* tip writes no journal line" "$(wc -l < "$J")" 1
chk "a task/* tip makes no task_ directory" "$(ls -d "$S"/task_* 2>/dev/null | wc -l)" 0

# master is built once
M1="$(newm)"
bash "$SCRIPT"
chk "master tip is built" "$(runs)" 1
chk "built sha and name" "$(cut -d' ' -f1,2 "$T/runs")" "$M1 master"
chk "verdict OK recorded for master" "$(awk -F'\t' -v s="$M1" '$2==s && $3=="master" && $4=="OK"' "$J" | wc -l)" 1
bash "$SCRIPT"
chk "same sha: no second build" "$(runs)" 1
chk "same sha: journal not extended" "$(wc -l < "$J")" 2

# two commits between ticks: only the newest is built
M2="$(newm)"; M3="$(newm)"
bash "$SCRIPT"
chk "two commits: one build" "$(runs)" 2
chk "two commits: the newest" "$(tail -1 "$T/runs" | cut -d' ' -f1)" "$M3"
chk "two commits: the one in between has no journal line" "$(grep -c "$M2" "$J")" 0

# task_* directories go, master stays; a symlink out is not followed
OUT="$T/outside"; mkdir -p "$OUT"; echo keep > "$OUT/precious"
mkdir -p "$S/task_dead" "$S/task_probe" "$S/build-tree" "$S/core-store"; echo x > "$S/task_dead/f"; echo x > "$S/task_probe/f"
ln -s "$OUT" "$S/task_evil"
dry="$(bash "$SCRIPT" --prune-dry-run 2>&1)"
chk "dry-run lists a dead branch dir" "$(printf '%s\n' "$dry" | grep -c '^would remove .*/task_dead')" 1
chk "dry-run lists the dir of a live branch too" "$(printf '%s\n' "$dry" | grep -c '^would remove .*/task_probe')" 1
chk "dry-run does not list master" "$(printf '%s\n' "$dry" | grep -c 'would remove .*/master')" 0
chk "dry-run removes nothing" "$([ -d "$S/task_dead" ] && [ -d "$S/task_probe" ] && echo yes || echo no)" yes
M4="$(newm)"
bash "$SCRIPT"
chk "task_ dir of a dead branch is removed" "$([ -e "$S/task_dead" ] && echo yes || echo no)" no
chk "task_ dir of a live branch is removed" "$([ -e "$S/task_probe" ] && echo yes || echo no)" no
chk "master directory stays" "$([ -f "$S/master/run.log" ] && echo yes || echo no)" yes
chk "non-task dirs stay" "$([ -d "$S/build-tree" ] && [ -d "$S/core-store" ] && echo yes || echo no)" yes
chk "symlink out: target intact" "$([ -f "$OUT/precious" ] && echo yes || echo no)" yes
chk "symlink out: link left alone" "$([ -L "$S/task_evil" ] && echo yes || echo no)" yes
chk "refusal is in tick.log" "$(grep -c 'PRUNE refused task_evil' "$S/tick.log")" 1

# the run.log of the last verdict lives while the next run builds, and until its verdict
chk "last verdict's run.log names its sha" "$(grep -c "STAGE stub $M4" "$S/master/run.log")" 1
rm -f "$T/during"
M5="$(newm)"
bash "$SCRIPT"
chk "during the next build the old run.log was there" "$(grep -c "STAGE stub $M4" "$T/during" 2>/dev/null)" 1
chk "after the verdict the run.log is the new one" "$(grep -c "STAGE stub $M5" "$S/master/run.log")" 1
chk "no leftover run directory" "$(ls -d "$S"/master.* 2>/dev/null | wc -l)" 0
# a deferred run keeps the old run.log
printf 'MemAvailable: 1000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.low"
M6="$(newm)"; PB_MEMINFO="$T/mem.low" bash "$SCRIPT"
chk "deferred run keeps the last verdict's run.log" "$(grep -c "STAGE stub $M5" "$S/master/run.log")" 1
chk "deferred run records nothing" "$(grep -c "$M6" "$J")" 0

# the ceiling: leftover task_* directories are removed before it is checked
base="$(du -sk "$S" | cut -f1)"; ceil=$((base + 300))
mkdir -p "$S/task_big"; head -c 600000 /dev/zero > "$S/task_big/blob"
M7="$(newm)"; PB_CEILING_KB="$ceil" bash "$SCRIPT"
chk "ceiling exceeded only by task_*: they are gone" "$([ -e "$S/task_big" ] && echo yes || echo no)" no
chk "ceiling exceeded only by task_*: master is built" "$(awk -F'\t' -v s="$M7" '$2==s && $3=="master" && $4=="OK"' "$J" | wc -l)" 1
# above the ceiling after the cleanup: no verdict, the old run.log stays, the sha is built once there is room
M8="$(newm)"; n0="$(runs)"
PB_CEILING_KB=1 bash "$SCRIPT"; PB_CEILING_KB=1 bash "$SCRIPT"
chk "ceiling: no build" "$(( $(runs) - n0 ))" 0
chk "ceiling: no journal line closes the sha" "$(grep -c "$M8" "$J")" 0
chk "ceiling: refusal is in tick.log" "$(grep -c "REFUSED master ${M8:0:12}" "$S/tick.log")" 2
chk "ceiling: the hub is told once" "$(grep -c "${M8:0:12} REFUSED" "$T/hub")" 1
chk "ceiling: the last verdict's run.log survives" "$(grep -c "STAGE stub $M7" "$S/master/run.log")" 1
bash "$SCRIPT"
chk "after the ceiling: the same sha is built" "$(awk -F'\t' -v s="$M8" '$2==s && $3=="master" && $4=="OK"' "$J" | wc -l)" 1
chk "after the ceiling: run.log is the new one" "$(grep -c "STAGE stub $M8" "$S/master/run.log")" 1

if [ "$fail" = 0 ]; then echo "test_push_build_master_only: $total/$total ok"; else echo "test_push_build_master_only: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
