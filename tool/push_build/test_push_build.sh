#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_TEST
# purpose: Check push_build.sh against a throwaway canon with a stub pipeline.
# intent: One command, one summary line. Only the canon master tip is built (ec6af9bd;
#   task/* branches are not; test_push_build_master_only.sh is the reference for that).
#   Covers: a new master tip runs once, an already processed sha does not run again,
#   task number comes from the commit message, a low-memory
#   tick defers without a verdict, the state ceiling refuses with a tick.log line
#   and no journal line. The space guards: a low-disk tick defers WITH one journal
#   line and starts nothing, the sha is retried when there is room; a build tree
#   over the ceiling loses build/ in the same tick that then builds, the cleaning
#   is one journal line, and a tree under the ceiling is left alone. Then the script
#   tree: a run of a master tip (ok, failing, killed
#   by a signal) leaves the tree the script runs from on the same master sha, and the
#   next tick runs master code even when the tip rewrites push_build.sh or
#   has no tool/push_build; the build tree may not be the script tree.
# context: Usage: tool/push_build/test_push_build.sh [script]   (script defaults to the
#   push_build.sh next to this file; the falsification passes a mutated copy)
# END_PUSH_BUILD_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="${PB_KEEP:-$(mktemp -d)}"; mkdir -p "$T"; [ -n "${PB_KEEP:-}" ] || trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" = "$3" ]; then :; else fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

git init -q --bare "$T/canon.git"
git init -q "$T/w"; cd "$T/w" || exit 2
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
git push -q "$T/canon.git" HEAD:refs/heads/master
git push -q "$T/canon.git" HEAD:refs/heads/task/old-one
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m "feature work tk-4321"
S1="$(git rev-parse HEAD)"
git push -q "$T/canon.git" "$S1:refs/heads/feature/not-a-task"

cat > "$T/pipe.sh" <<EOF
#!/bin/sh
echo "\$1 \$2" >> "$T/runs"
echo "STAGE stub OK"
exit \${STUB_RC:-0}
EOF
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
chmod +x "$T/pipe.sh" "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
printf 'MemAvailable: 1000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.low"
export PB_REQUIRED_PLATFORMS=android   # this suite is about the Android pipeline; platform gating is in test_push_build_gate3.sh
export PB_DEFAULT_TASK=tk-0001 PB_TASK_REGEX='tk-[0-9]{3,5}' PB_CANON="$T/canon.git" PB_STATE="$T/state" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="$T/pipe.sh" PB_HUB_CMD="$T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
# a missing required variable is a refusal, not a default
out="$(env -u PB_CANON bash "$SCRIPT" 2>&1)"; rc=$?
chk "missing PB_CANON refuses" "$rc" 2
case "$out" in *PB_CANON*) ;; *) chk "refusal names the variable" no yes;; esac
runs() { [ -f "$T/runs" ] && wc -l < "$T/runs" || echo 0; }

bash "$SCRIPT"
chk "first tick only baselines: no run" "$(runs)" 0
chk "baseline recorded for the master tip" "$(cut -f3,4 "$T/state/journal.tsv")" "$(printf 'master\tBASELINE')"
# contract (ec6af9bd, push_build.sh header): only the canon master tip is built, task/* never is
git push -q "$T/canon.git" "$S1:refs/heads/task/probe"
bash "$SCRIPT"
chk "a task/* tip is not built" "$(runs)" 0
git push -q "$T/canon.git" "$S1:refs/heads/master"
bash "$SCRIPT"
chk "first master tick runs once" "$(runs)" 1
chk "only master ran" "$(cut -d' ' -f2 "$T/runs" | sort -u | tr '\n' ' ')" "master "
chk "verdict OK in journal" "$(tail -1 "$T/state/journal.tsv" | cut -f4)" OK
chk "task number from commit message" "$(tail -1 "$T/state/journal.tsv" | cut -f6)" tk-4321
grep -q 'tk-4321.*OK' "$T/hub"; chk "hub report names the task and verdict" "$?" 0

bash "$SCRIPT"
chk "same sha does not run again" "$(runs)" 1
chk "journal not extended" "$(wc -l < "$T/state/journal.tsv")" 2

git -c user.email=t@t -c user.name=t commit -q --allow-empty -m "second, no number"
S2="$(git rev-parse HEAD)"; git push -q "$T/canon.git" "$S2:refs/heads/master"
STUB_RC=3 bash "$SCRIPT"
chk "new sha runs" "$(runs)" 2
# the FAIL run's dir is kept: the fail-keep row follows the verdict row, so pin
# these to the verdict row by sha, not to the journal tail
chk "failing pipeline is FAIL" "$(awk -F'\t' -v s="$S2" '$2==s && $4=="FAIL"{c++} END{print c+0}' "$T/state/journal.tsv")" 1
chk "no number gives the default task" "$(awk -F'\t' -v s="$S2" '$2==s{print $6}' "$T/state/journal.tsv")" tk-0001

git -c user.email=t@t -c user.name=t commit -q --allow-empty -m third
S3="$(git rev-parse HEAD)"; git push -q "$T/canon.git" "$S3:refs/heads/master"
nl0="$(wc -l < "$T/state/journal.tsv")"
PB_MEMINFO="$T/mem.low" bash "$SCRIPT"
chk "low memory: no run" "$(runs)" 2
chk "low memory: no verdict" "$(wc -l < "$T/state/journal.tsv")" "$nl0"
# contract (push_build.sh process(), "Like a memory deferral"): over the ceiling no journal line is
# written, the refusal is a tick.log line, and the sha is tried again once there is room
nl0="$(wc -l < "$T/state/journal.tsv")"
PB_CEILING_KB=1 bash "$SCRIPT"
chk "ceiling: no run" "$(runs)" 2
chk "ceiling: no journal line" "$(wc -l < "$T/state/journal.tsv")" "$nl0"
chk "ceiling: REFUSED in tick.log" "$(grep -c "REFUSED master ${S3:0:12}" "$T/state/tick.log")" 1
bash "$SCRIPT"
chk "refused sha is retried when there is room" "$(runs)" 3
chk "refused sha: verdict recorded after the retry" "$(tail -1 "$T/state/journal.tsv" | cut -f2,4)" "$(printf '%s\tOK' "$S3")"

# START_SPACE_GUARD_TESTS
# purpose: The two space guards hold the tick when the disk cannot hold another build and keep
#   the build tree from growing without bound: the low-disk tick defers WITH one journal line
#   (the memory stop writes none), the over-ceiling tree loses build/ in the tick that builds.
# intent: PB_DF_OVERRIDE_KB stands in for the df measurement; the disk stop starts no run, names
#   the numbers in tick.log and journal.tsv, and the sha is retried once the override is gone.
#   PB_BT_CEILING_KB lowers the ceiling for a throwaway tree: the same tick removes build/,
#   writes one bt-clean line and still records its verdict; a tree under the ceiling (or one
#   without build/ at all) is left alone and writes nothing.
# context: Runs on fresh master tips pushed here (S4, S5, S6) — an already-done sha would never
#   reach process(); the run counts continue the series above (3 after the ceiling retry).
# END_SPACE_GUARD_TESTS
git -C "$T/w" -c user.email=t@t -c user.name=t commit -q --allow-empty -m fourth
S4="$(git -C "$T/w" rev-parse HEAD)"; git push -q "$T/canon.git" "$S4:refs/heads/master"
PB_DF_OVERRIDE_KB=1000 bash "$SCRIPT"
chk "low disk: no run" "$(runs)" 3
chk "low disk: disk-stop in journal" "$(grep -c 'disk-stop' "$T/state/journal.tsv")" 1
chk "low disk: journal grows only by the disk-stop line" "$(wc -l < "$T/state/journal.tsv")" 6
chk "low disk: DEFER names the numbers" "$(grep -c "DEFER master ${S4:0:12}: free 1000kB < 30720000kB" "$T/state/tick.log")" 1
bash "$SCRIPT"
chk "disk-stopped sha is retried" "$(runs)" 4
chk "disk-stopped sha: verdict after the retry" "$(tail -1 "$T/state/journal.tsv" | cut -f2,4)" "$(printf '%s\tOK' "$S4")"

git -C "$T/w" -c user.email=t@t -c user.name=t commit -q --allow-empty -m fifth
S5="$(git -C "$T/w" rev-parse HEAD)"; git push -q "$T/canon.git" "$S5:refs/heads/master"
mkdir -p "$T/wt/build/linux/x64/release/bundle"
dd if=/dev/zero of="$T/wt/build/blob" bs=1M count=2 status=none
[ "$(du -sk "$T/wt" | cut -f1)" -gt 512 ] || { echo "FAIL: fixture tree must exceed the 512 kB ceiling"; fail=$((fail+1)); }
PB_BT_CEILING_KB=512 bash "$SCRIPT"
chk "bt-clean: the tick still builds and records OK" "$(tail -1 "$T/state/journal.tsv" | cut -f2,4)" "$(printf '%s\tOK' "$S5")"
chk "bt-clean: build/ removed" "$([ -e "$T/wt/build" ] && echo kept || echo removed)" "removed"
chk "bt-clean: one journal line" "$(grep -c 'bt-clean' "$T/state/journal.tsv")" 1
chk "bt-clean: line names tree and ceiling" "$(grep -c 'build/ removed: tree .*kB > ceiling 512kB' "$T/state/journal.tsv")" 1

git -C "$T/w" -c user.email=t@t -c user.name=t commit -q --allow-empty -m sixth
S6="$(git -C "$T/w" rev-parse HEAD)"; git push -q "$T/canon.git" "$S6:refs/heads/master"
bash "$SCRIPT"
chk "bt-clean: tree under the default ceiling is untouched" "$(grep -c 'bt-clean' "$T/state/journal.tsv")" 1
chk "bt-clean: that tick still built" "$(tail -1 "$T/state/journal.tsv" | cut -f2,4)" "$(printf '%s\tOK' "$S6")"

# ---- the script tree stays on master; the branch goes to the build tree only ----
ST="$T/scripttree"; git clone -q "$T/canon.git" "$ST" 2>/dev/null
mkdir -p "$ST/tool/push_build"; cp "$SCRIPT" "$ST/tool/push_build/push_build.sh"
git -C "$ST" add -A; git -C "$ST" -c user.email=t@t -c user.name=t commit -q -m "master with script"
git -C "$ST" push -q origin HEAD:refs/heads/master; git -C "$ST" checkout -q --detach master
M="$(git -C "$ST" rev-parse HEAD)"
run_tree() { env "$@" bash "$ST/tool/push_build/push_build.sh"; }
mkbranch() { # name mode: hijack | notool | plain ; only master is built, so the commit goes onto master
  local w="$T/mk"; rm -rf "$w"; git clone -q "$T/canon.git" "$w"
  case "$2" in
    hijack) mkdir -p "$w/tool/push_build"; printf '#!/bin/sh\necho HIJACK >> "%s/hijack"\nexit 99\n' "$T" > "$w/tool/push_build/push_build.sh";;
    notool) git -C "$w" rm -rq tool/push_build;;
    plain) : > "$w/x";;
  esac
  git -C "$w" add -A; git -C "$w" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "branch $2 $RANDOM"
  git -C "$w" push -q origin "HEAD:refs/heads/master"
}
cat > "$T/pipe2.sh" <<EOF
#!/bin/sh
echo "\$1 in-build-tree:\$(git -C "$T/wt" rev-parse HEAD)" >> "$T/runs2"
[ "\${STUB_KILL:-}" != 1 ] || kill -TERM "\$(ps -o ppid= -p \$PPID | tr -d " ")"   # the pipeline runs in a subshell of the tick: kill the tick itself
exit \${STUB_RC:-0}
EOF
chmod +x "$T/pipe2.sh"
export PB_PIPELINE_CMD="$T/pipe2.sh"
rm -rf "$T/wt"; git -C "$T/canon.git" worktree prune
run_tree   # a tick with a journal already present
for mode in plain hijack notool; do
  mkbranch "t-$mode" "$mode"; B="$(git -C "$T/canon.git" rev-parse refs/heads/master)"
  run_tree
  chk "$mode: build tree got the branch" "$(tail -1 "$T/runs2" | cut -d' ' -f1)" "$B"
  chk "$mode: script tree still on master" "$(git -C "$ST" rev-parse HEAD)" "$M"
  chk "$mode: script tree clean" "$(git -C "$ST" status --porcelain | wc -l)" 0
  chk "$mode: no hijack ran" "$([ -e "$T/hijack" ] && echo yes || echo no)" no
done
mkbranch t-fail plain; FB="$(git -C "$T/canon.git" rev-parse refs/heads/master)"; run_tree STUB_RC=5
chk "failing branch: script tree on master" "$(git -C "$ST" rev-parse HEAD)" "$M"
chk "failing branch: FAIL recorded" "$(awk -F'\t' -v s="$FB" '$2==s && $4=="FAIL"{c++} END{print c+0}' "$T/state/journal.tsv")" 1
mkbranch t-kill hijack; KILLED="$(git -C "$T/canon.git" rev-parse refs/heads/master)"; run_tree STUB_KILL=1 2>/dev/null
chk "killed run: script tree on master" "$(git -C "$ST" rev-parse HEAD)" "$M"
chk "killed run: no verdict" "$(grep -c "$KILLED" "$T/state/journal.tsv")" 0
# next tick, after the hijacking commit: master code runs and builds the newest tip only
# (the killed sha is skipped: only the tip is built, push_build.sh tick() comment)
before="$(wc -l < "$T/runs2")"; mkbranch t-next plain; run_tree
chk "next tick runs master code on the newest tip" "$(( $(wc -l < "$T/runs2") - before ))" 1
chk "next tick: no hijack ran" "$([ -e "$T/hijack" ] && echo yes || echo no)" no
chk "script file equals master's" "$(git -C "$ST" diff master --stat | wc -l)" 0
# the build tree may not be the script tree
out="$(run_tree PB_BUILD_TREE="$ST" 2>&1)"; rc=$?
chk "build tree = script tree refuses" "$rc" 2
chk "refusal says so" "$(printf %s "$out" | grep -c 'tree this script runs from')" 1
chk "refusal left master" "$(git -C "$ST" rev-parse HEAD)" "$M"

# ---- pruning: task_* directories of branches gone from the canon ----
ST_DIR="$T/state"; OUT="$T/outside"; mkdir -p "$OUT"; echo keep > "$OUT/precious"
mkdir -p "$ST_DIR/task_dead-one" "$ST_DIR/task_t-plain" "$ST_DIR/build-tree" "$ST_DIR/core-store"
echo x > "$ST_DIR/task_dead-one/f"; echo x > "$ST_DIR/task_t-plain/f"
ln -s "$OUT" "$ST_DIR/task_evil"
dry="$(bash "$SCRIPT" --prune-dry-run 2>&1)"
chk "dry-run lists the dead branch dir with a size" "$(printf '%s\n' "$dry" | grep -cE "^would remove .*/task_dead-one	[0-9.]*[KMG]?$")" 1
chk "dry-run lists the dir of a live branch too (every task_* goes, ec6af9bd)" "$(printf '%s\n' "$dry" | grep -c 'would remove .*task_t-plain')" 1
chk "dry-run removes nothing" "$([ -d "$ST_DIR/task_dead-one" ] && [ -f "$OUT/precious" ] && echo yes)" yes
chk "dry-run needs only canon and state" "$(env -i PATH="$PATH" PB_CANON="$T/canon.git" PB_STATE="$ST_DIR" bash "$SCRIPT" --prune-dry-run >/dev/null 2>&1; echo $?)" 0
mkbranch t-cur plain; run_tree
chk "prune: dead branch dir is removed" "$([ -e "$ST_DIR/task_dead-one" ] && echo yes || echo no)" no
chk "prune: live branch dir is removed too" "$([ -e "$ST_DIR/task_t-plain" ] && echo yes || echo no)" no
chk "prune: master dir stays" "$([ -f "$ST_DIR/master/run.log" ] && echo yes || echo no)" yes
chk "prune: non-task dirs stay" "$([ -d "$ST_DIR/build-tree" ] && [ -d "$ST_DIR/core-store" ] && echo yes || echo no)" yes
chk "prune: symlink out is not followed, outside dir intact" "$([ -f "$OUT/precious" ] && echo yes || echo no)" yes
chk "prune: symlink itself left alone" "$([ -L "$ST_DIR/task_evil" ] && echo yes || echo no)" yes
chk "prune: removal is in tick.log" "$(grep -c 'PRUNE removed task_dead-one' "$ST_DIR/tick.log")" 1
chk "prune: refusal is in tick.log" "$(grep -c 'PRUNE refused task_evil' "$ST_DIR/tick.log")" 1
chk "empty STATE refuses" "$(env PB_STATE= bash "$SCRIPT" --prune-dry-run >/dev/null 2>&1; echo $?)" 2

# ---- keep-one step at the end of a tick ----
cat > "$T/ko.sh" <<EOF
import os, sys
open("$T/ko.calls", "a").write(" ".join(sys.argv[1:]) + "\\n")
print("tool says hello")
sys.exit(int(os.environ.get("KO_RC", "0")))
EOF
: > "$T/ko.calls"
ko_calls() { wc -l < "$T/ko.calls"; }
ko_tick() { env PB_KEEP_ONE_TOOL="$T/ko.sh" PB_STATE="$T/ko-state" PB_DEVICE_LOCK="$T/dev.lock" "$@" bash "$SCRIPT"; }
mkdir -p "$T/ko-state"; : > "$T/dev.lock"; cp "$T/state/journal.tsv" "$T/ko-state/journal.tsv"
git push -q "$T/canon.git" "$S1:refs/heads/task/ko-seed" 2>/dev/null; bash "$SCRIPT" >/dev/null 2>&1
ko_tick; KL="$T/ko-state/tick.log"
chk "keep-one: variables unset -> off line" "$(grep -c 'keep-one: off' "$KL")" 1
chk "keep-one: variables unset -> tool not called" "$(ko_calls)" 0
ko_tick PB_KEEP_ONE_ROOT="$T/kroot" PB_KEEP_ONE_ROLES=coder,lead
chk "keep-one: normal tick calls the tool once" "$(ko_calls)" 1
chk "keep-one: arguments" "$(tail -1 "$T/ko.calls")" "--root $T/kroot --roles coder,lead --state $T/ko-state --live-from $T/canon.git --apply"
chk "keep-one: tool output is in tick.log" "$(grep -c 'tool says hello' "$KL")" 1
ko_tick PB_KEEP_ONE_ROOT="$T/kroot" PB_KEEP_ONE_ROLES=coder KO_RC=3; rc=$?
chk "keep-one: tool rc 3 does not fail the tick" "$rc" 0
chk "keep-one: tool rc 3 is a line" "$(grep -c 'keep-one: tool rc=3' "$KL")" 1
# a branch ran in this tick -> skip, tool not called
mkbranch ko-run plain   # a new master tip, so this tick builds
before="$(ko_calls)"; ko_tick PB_KEEP_ONE_ROOT="$T/kroot" PB_KEEP_ONE_ROLES=coder
chk "keep-one: branch ran -> tool not called" "$(( $(ko_calls) - before ))" 0
chk "keep-one: branch ran -> skip line" "$(grep -c 'keep-one: skip, build running' "$KL")" 1
# device lock held by another process -> skip
( flock 8; sleep 4 ) 8> "$T/dev.lock" & holder=$!; sleep 1
before="$(ko_calls)"; ko_tick PB_KEEP_ONE_ROOT="$T/kroot" PB_KEEP_ONE_ROLES=coder
chk "keep-one: device lock held -> tool not called" "$(( $(ko_calls) - before ))" 0
chk "keep-one: device lock held -> skip line" "$(grep -c 'keep-one: skip, build running' "$KL")" 2
wait "$holder"
before="$(ko_calls)"; ko_tick PB_KEEP_ONE_ROOT="$T/kroot" PB_KEEP_ONE_ROLES=coder
chk "keep-one: lock released -> tool called" "$(( $(ko_calls) - before ))" 1
# continuous builds must not starve keep-one: K=3 consecutive ticks with a build -> at least one call
before="$(ko_calls)"
for i in 1 2 3; do
  mkbranch "ko-starve$i" plain
  ko_tick PB_KEEP_ONE_ROOT="$T/kroot" PB_KEEP_ONE_ROLES=coder PB_KEEP_ONE_EVERY=3
done
chk "keep-one: 3 build ticks in a row -> tool called once" "$(( $(ko_calls) - before ))" 1
chk "keep-one: forced line in tick.log" "$(grep -c 'keep-one: forced after 3 ticks' "$KL")" 1

# ---- after an OK verdict: branch delete, tree removal, bundles (all off until set) ----
C2="$T/c2.git"; W2="$T/w2"; S2D="$T/c2state"; TR="$T/trees"; BU="$T/bundles"
git -c init.defaultBranch=master init -q --bare "$C2"; git init -q "$W2"
g2() { git -C "$W2" -c user.email=t@t -c user.name=t "$@"; }
g2 commit -q --allow-empty -m base; g2 push -q "$C2" HEAD:refs/heads/master; g2 push -q "$C2" HEAD:refs/heads/task/old
run2() { env PB_CANON="$C2" PB_STATE="$S2D" PB_BUILD_TREE="$T/wt2" PB_PIPELINE_CMD="$T/pipe.sh" "$@" bash "$SCRIPT"; }
L2="$S2D/tick.log"; J2="$S2D/journal.tsv"
has_branch() { git -C "$C2" show-ref --verify -q "refs/heads/$1" && echo yes || echo no; }
run2   # baseline
mkdir -p "$TR/lead-x" "$BU"
g2 commit -q --allow-empty -m m1; M1="$(g2 rev-parse HEAD)"; g2 push -q "$C2" HEAD:refs/heads/master
g2 push -q "$C2" "$M1:refs/heads/task/merged1"
g2 commit -q --allow-empty -m a1; g2 push -q "$C2" HEAD:refs/heads/task/ahead1   # master stays at M1
git -C "$C2" worktree add -q -b task/wtn "$TR/lead-x/wt-n" master
run2
chk "flag off: ancestor branch is not deleted" "$(has_branch task/merged1)" yes
chk "flag off: would-delete line" "$(grep -c 'BRANCH would delete [0-9]* branches' "$L2")" 1
chk "flag off: no deletion line" "$(grep -c 'BRANCH delete ' "$L2")" 0
chk "flag off: non-ancestor branch stays" "$(has_branch task/ahead1)" yes
chk "trees variables unset: tree stays" "$([ -d "$TR/lead-x/wt-n" ] && echo yes || echo no)" yes
# flag on: ancestor deleted, non-ancestor stays
g2 commit -q --allow-empty -m m2; M2="$(g2 rev-parse HEAD)"; g2 push -q "$C2" HEAD:refs/heads/master
g2 push -q "$C2" "$M2:refs/heads/task/merged2"
g2 commit -q --allow-empty -m a2; g2 push -q "$C2" HEAD:refs/heads/task/ahead2
run2 PB_DELETE_MERGED=1
chk "flag on: ancestor branch deleted" "$(has_branch task/merged2)" no
chk "flag on: name and full sha are logged before the deletion" "$(grep -c "BRANCH delete task/merged2 $M2 " "$L2")" 1
chk "flag on: non-ancestor branch stays" "$(has_branch task/ahead2)" yes
chk "flag on: verdict still recorded (the master tip, as branch master)" "$(grep -c "$M2.master.OK" "$J2")" 1
# a failed delete does not fail the tick and is not retried (a stale lock on the ref makes update-ref fail)
g2 commit -q --allow-empty -m m3; M3="$(g2 rev-parse HEAD)"; g2 push -q "$C2" HEAD:refs/heads/master; g2 push -q "$C2" HEAD:refs/heads/task/merged3
LK="$(git -C "$C2" rev-parse --git-path refs/heads/task/merged3.lock)"; case "$LK" in /*) ;; *) LK="$C2/$LK";; esac; : > "$LK"
run2 PB_DELETE_MERGED=1; chk "failed delete: tick rc 0" "$?" 0
chk "failed delete: branch still there" "$(has_branch task/merged3)" yes
chk "failed delete: verdict recorded (the master tip, as branch master)" "$(grep -c "$M3.master.OK" "$J2")" 1
chk "failed delete: logged" "$(grep -c 'BRANCH delete of task/merged3 rejected' "$L2")" 1
run2 PB_DELETE_MERGED=1
chk "failed delete: no retry" "$(grep -c 'BRANCH delete of task/merged3 rejected' "$L2")" 1
rm -f "$LK"
# worktrees: a master-only tick never removes a worktree directory, with or without the old tree variables
git -C "$C2" worktree add -q -b task/wtm "$TR/lead-x/wt-m" master
git -C "$C2" worktree add -q -b task/wtd "$TR/lead-x/wt-d" master
git -C "$TR/lead-x/wt-d" -c user.email=t@t -c user.name=t commit -q --allow-empty -m unmerged-work
run2 PB_DELETE_MERGED=1 PB_TREES_ROOT="$TR" PB_TREES_ROLES=lead-x
chk "tree: no worktree directory is removed and no TREES line is logged" "$([ -d "$TR/lead-x/wt-m" ] && [ -d "$TR/lead-x/wt-d" ] && [ -d "$TR/lead-x/wt-n" ] && echo yes || echo no)/$(grep -c 'TREES' "$L2")" yes/0
chk "tree: merged branch checked out in a worktree is kept" "$(has_branch task/wtm)/$(has_branch task/wtn)" yes/yes
chk "tree: checked-out branch is never planned for deletion" "$(grep -cE 'BRANCH delete task/wt[mnd] ' "$L2")" 0
# bundles: the older build goes, the newest OK stays
g2 commit -q --allow-empty -m b1; B1="$(g2 rev-parse HEAD)"; g2 push -q "$C2" HEAD:refs/heads/master; g2 push -q "$C2" HEAD:refs/heads/task/bund1
printf '2020-01-01T00:00:00Z\t%s\ttask/ancient\tOK\t1\tt\trc=0\n' "1111111122222222333333334444444455555555" >> "$J2"
mkdir -p "$BU/11111111" "$BU/${B1:0:8}" "$BU/release-1.0.1" "$BU/old-store"
run2
chk "bundles variable unset: nothing removed" "$([ -d "$BU/11111111" ] && echo yes || echo no)" yes
sleep 1  # journal times have one-second resolution
g2 commit -q --allow-empty -m b2; B2="$(g2 rev-parse HEAD)"; g2 push -q "$C2" HEAD:refs/heads/master; g2 push -q "$C2" HEAD:refs/heads/task/bund2
mkdir -p "$BU/${B2:0:8}"
run2 PB_BUNDLES_ROOT="$BU"
chk "bundles: newest OK stays" "$([ -d "$BU/${B2:0:8}" ] && echo yes || echo no)" yes
chk "bundles: older builds removed" "$([ -d "$BU/11111111" ] || [ -d "$BU/${B1:0:8}" ] && echo yes || echo no)" no
chk "bundles: release-1.0.1 and *-store stay" "$([ -d "$BU/release-1.0.1" ] && [ -d "$BU/old-store" ] && echo yes || echo no)" yes

# ---- the rule: only a branch whose tip is in master and that no worktree holds ----
for b in q-p201 solo; do g2 push -q "$C2" "HEAD:refs/heads/task/$b"; done
g2 commit -q --allow-empty -m u1; g2 push -q "$C2" HEAD:refs/heads/task/nm-p202   # ahead of master
dry() { env PB_CANON="$C2" PB_STATE="$S2D" "$@" bash "$SCRIPT" --branch-dry-run; }
chk "rule: merged branch -> delete" "$(dry | grep -c '^would delete task/q-p201 [0-9a-f]*: tip')" 1
chk "rule: branch ahead of master is kept" "$(dry | grep -c '^kept task/nm-p202: not in master')" 1
chk "rule: no status command or hub is consulted (closed-task variables change nothing)" "$(dry PB_TASK_PREFIX=pre- PB_TASK_STATUS_CMD=/nonexistent | grep -c '^kept task/nm-p202: not in master$')" 1
chk "rule: merged branch checked out in a worktree is kept" "$(dry | grep -c '^kept task/wtm: checked out in a worktree')" 1
chk "rule: dry run deletes nothing" "$(has_branch task/q-p201)" yes
# a branch carried onto master as the same patch (rebased, master rewritten) is merged; one changed patch keeps it
MB="$(g2 rev-parse HEAD)"; g2 checkout -q -b carry "$(git -C "$C2" rev-parse refs/heads/master)"
echo one > "$W2/cf"; g2 add cf; g2 commit -q -m c1; g2 push -q "$C2" HEAD:refs/heads/task/carried
echo two > "$W2/cf2"; g2 add cf2; g2 commit -q -m c2x; g2 push -q "$C2" HEAD:refs/heads/task/carried-changed
g2 checkout -q -b carry2 "$(git -C "$C2" rev-parse refs/heads/master)"; echo m > "$W2/mo"; g2 add mo; g2 commit -q -m moved-on
echo one > "$W2/cf"; g2 add cf; g2 commit -q -m "c1 carried"; g2 push -q "$C2" HEAD:refs/heads/master
chk "rule: branch carried onto master as the same patch -> delete" "$(dry | grep -c '^would delete task/carried [0-9a-f]*: every commit of [0-9a-f]* is in master as the same patch (1 carried over)$')" 1
chk "rule: branch with one patch master lacks is kept" "$(dry | grep -c '^kept task/carried-changed: not in master$')" 1
g2 checkout -q "$MB" 2>/dev/null || g2 checkout -q --detach "$MB"
# a branch ahead of master is never deleted by a real tick, even with every flag on
run2 PB_DELETE_MERGED=1 PB_TASK_PREFIX=pre- PB_TASK_STATUS_CMD="$T/nonexistent"
chk "flag on: ahead branch stays, merged unchecked-out branch goes" "$(has_branch task/nm-p202)/$(has_branch task/q-p201)" yes/no
chk "flag on: worktree branches stay" "$(has_branch task/wtm)/$(has_branch task/wtd)/$(has_branch task/wtn)" yes/yes/yes
# the limit: at most PB_DELETE_LIMIT per tick, the rest on the next tick
for i in 1 2 3 4 5; do git -C "$C2" update-ref "refs/heads/task/lim$i" "$(git -C "$C2" rev-parse refs/heads/master)"; done
nb="$(grep -c 'BRANCH delete task/' "$L2")"
run2 PB_DELETE_LIMIT=2 PB_DELETE_MERGED=1
chk "limit 2: two deletions in the tick" "$(( $(grep -c 'BRANCH delete task/' "$L2") - nb ))" 2
chk "limit 2: the limit line is logged" "$(grep -c 'BRANCH limit 2 reached' "$L2")" 1
run2 PB_DELETE_LIMIT=2 PB_DELETE_MERGED=1
chk "limit 2: the next tick takes two more" "$(( $(grep -c 'BRANCH delete task/' "$L2") - nb ))" 4
# with none of the new variables a tick leaves bundles and trees alone and logs no such step
mkdir -p "$BU/11111111"; n0="$(wc -l < "$L2")"
g2 commit -q --allow-empty -m u5; g2 push -q "$C2" HEAD:refs/heads/task/solo
run2
chk "defaults: bundle dir stays" "$([ -d "$BU/11111111" ] && echo yes || echo no)" yes
chk "defaults: no trees/bundles line in tick.log" "$(tail -n +$((n0+1)) "$L2" | grep -cE 'TREES|BUNDLES')" 0
chk "defaults: branch stays" "$(has_branch task/solo)" yes

# ---- the build phase prepares the tree (flutter gen-l10n) before anything else ----
FB="$T/fakebin"; mkdir -p "$FB"
printf '#!/bin/sh\n[ "$1" = gen-l10n ] || exit 3\n[ "${FAKE_FLUTTER_RC:-0}" = 0 ] || exit "$FAKE_FLUTTER_RC"\nmkdir -p lib/l10n && echo gen > lib/l10n/l10n.dart\n' > "$FB/flutter"; chmod +x "$FB/flutter"
PT="$T/preptree"; mkdir -p "$PT/scripts"; cp "$HERE/../../scripts/prepare_tree.sh" "$PT/scripts/prepare_tree.sh"; : > "$PT/l10n.yaml"
mkdir -p "$T/pbdir"
phase() { env PB_BUILD_TREE="$PT" PB_EXTRA_PATH="$FB" ANDROID_HOME=x FLUTTER_ROOT=x PB_SELF_COPY=1 "$@" bash "$SCRIPT" --phase-build deadbeef task/x "$T/pbdir"; }
chk "phase-build: no l10n before" "$(ls "$PT/lib/l10n" 2>/dev/null | wc -l)" 0
phase > /dev/null 2>&1
chk "phase-build: lib/l10n generated" "$(ls "$PT/lib/l10n/l10n.dart" 2>/dev/null | wc -l)" 1
rm -rf "$PT/lib"
out="$(phase FAKE_FLUTTER_RC=5 2>&1)"; rc=$?
chk "phase-build: generator failure is a failure" "$rc" 99
case "$out" in *"STAGE prepare FAIL"*) ;; *) chk "phase-build: failure is named" no yes;; esac

# ---- schema checks in the build phase: one summary line each; drift or bad XML is red ----
cat > "$PT/scripts/check_schema_gen.py" <<'EOF'
import os, sys
if os.environ.get("SCHEMA_GEN_BAD") == "1":
    print("schema-gen: FAIL keys.g.dart differs"); sys.exit(1)
print("schema-gen: OK"); sys.exit(0)
EOF
cat > "$PT/scripts/check_schema_xsd.py" <<'EOF'
import os, sys
if os.environ.get("SCHEMA_XSD_BAD") == "1":
    print("schema: FAIL element widget: invalid"); sys.exit(1)
print("schema: OK barechat.xml"); sys.exit(0)
EOF
out="$(phase 2>&1)"; rc=$?
chk "schema: gen step runs and reports one line" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-gen OK: schema-gen: OK$')" 1
chk "schema: xsd step runs and reports one line" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-xsd OK: schema: OK barechat.xml$')" 1
out="$(phase SCHEMA_GEN_BAD=1 2>&1)"; rc=$?
chk "schema: generated drift is red" "$rc" 89
chk "schema: drift line carries the reason" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-gen FAIL: schema-gen: FAIL keys.g.dart differs$')" 1
out="$(phase SCHEMA_XSD_BAD=1 2>&1)"; rc=$?
chk "schema: invalid XML is red" "$rc" 89
chk "schema: bad XML line carries the reason" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-xsd FAIL: schema: FAIL element widget: invalid$')" 1
rm -f "$PT/scripts/check_schema_xsd.py"
out="$(phase 2>&1)"; rc=$?
chk "schema: a tree without the xsd checker is a skip, not red" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-xsd SKIP')" 1
chk "schema: skip does not fail the phase for that reason" "$rc" 91

# ---- lint guards in the same gate: lint-selectors and lint-ui-logic ----
mkdir -p "$PT/tool"
rm -f "$PT/scripts/check_schema_gen.py" "$PT/scripts/check_schema_xsd.py"
lintstub() { # path name
  cat > "$1" <<EOF2
import os, sys
rc = int(os.environ.get("$2_RC", "0"))
print("$2 first line"); print("$2 last line rc=%d" % rc); sys.exit(rc)
EOF2
}
lintstub "$PT/tool/check_selectors.py" SEL
lintstub "$PT/scripts/check_ui_logic.py" UIL
lintstub "$PT/scripts/check_route_reachability.py" RR
out="$(phase 2>&1)"; rc=$?
chk "lints: route-reach OK line" "$(printf '%s\n' "$out" | grep -c '^STAGE route-reach OK: RR last line rc=0$')" 1
out="$(phase RR_RC=1 2>&1)"; rc=$?
chk "lints: route-reach rc 1 is red" "$rc" 89
chk "lints: route-reach FAIL line names the check" "$(printf '%s\n' "$out" | grep -c '^STAGE route-reach FAIL: RR last line rc=1$')" 1
out="$(phase 2>&1)"; rc=$?
chk "lints: selectors OK line" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-selectors OK: SEL last line rc=0$')" 1
chk "lints: ui-logic OK line" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-ui-logic OK: UIL last line rc=0$')" 1
chk "lints: both OK does not fail the gate" "$rc" 91
out="$(phase SEL_RC=1 2>&1)"; rc=$?
chk "lints: selectors rc 1 is red" "$rc" 89
chk "lints: selectors FAIL line names the lint and its last line" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-selectors FAIL: SEL last line rc=1$')" 1
out="$(phase UIL_RC=2 2>&1)"; rc=$?
chk "lints: ui-logic rc 2 is red" "$rc" 89
chk "lints: ui-logic rc 2 is FAIL not SKIP" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-ui-logic FAIL: UIL last line rc=2$')" 1
chk "lints: ui-logic rc 2 is not a skip" "$(printf '%s\n' "$out" | grep -c 'lint-ui-logic SKIP')" 0
rm -f "$PT/tool/check_selectors.py" "$PT/scripts/check_ui_logic.py" "$PT/scripts/check_route_reachability.py"
out="$(phase 2>&1)"; rc=$?
chk "lints: absent selectors is SKIP" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-selectors SKIP')" 1
chk "lints: absent ui-logic is SKIP" "$(printf '%s\n' "$out" | grep -c '^STAGE lint-ui-logic SKIP')" 1
chk "lints: skips do not fail the gate" "$rc" 91

# ---- the REUSE_android branch runs the same early gate before it copies the APKs ----
# A tool/-only change skips phase_build (and its schema_checks) and goes straight to reuse +
# scenario, so the gate must run on this tree here too. REUSE_android is only reached through a
# real tick (pipeline() runs inside process()), so this section runs full ticks with the reuse
# preconditions set up directly: built.android on an older tip, its APK directory, and a
# tool/-only commit between the two. The slot build and the scenario are stubbed.
C5="$T/c5.git"; W5="$T/w5"; S5D="$T/c5state"; WT5="$T/wt5"
git -c init.defaultBranch=master init -q --bare "$C5"; git init -q "$W5"
g5() { git -C "$W5" -c user.email=t@t -c user.name=t "$@"; }
mkdir -p "$W5/scripts" "$W5/tool"
printf '#!/bin/sh\nexit 0\n' > "$W5/scripts/prepare_tree.sh"
g5 add -A; g5 commit -q -m base; g5 push -q "$C5" HEAD:refs/heads/master   # WT5 is made by prepare_tree
run5() { env -u PB_PIPELINE_CMD PB_CANON="$C5" PB_STATE="$S5D" PB_BUILD_TREE="$WT5" \
  PB_DEVICE=x PB_DEVICE_LOCK="$T/dev5.lock" PB_HOMESERVER=http://127.0.0.1:8448 PB_CONSOLE_BIN="$T/console5" \
  PB_SLOT_NAME=test5 ANDROID_HOME=x FLUTTER_ROOT=x PB_REQUIRED_PLATFORMS=android \
  PB_ANDROID_BUILD_CMD="$T/slotbuild5.sh" PB_SCENARIO_CMD="$T/scn5.sh" PB_ADB="$T/adb5.sh" "$@" bash "$SCRIPT"; }
: > "$T/dev5.lock"; printf '#!/bin/sh\nexit 0\n' > "$T/console5"; chmod +x "$T/console5"
printf '#!/bin/sh\necho "SLOT BUILD CALLED"\nexit 0\n' > "$T/slotbuild5.sh"; chmod +x "$T/slotbuild5.sh"
# the scenario stub leaves two pushed fixtures, as media_fixtures.py does under <run dir>/scn/run-*/media-fixtures
printf '#!/bin/sh\necho "PHASE_SCENARIO CALLED"\nmkdir -p "$1/scn/run-1/media-fixtures"\n: > "$1/scn/run-1/media-fixtures/send-1-media-large.bin"\n: > "$1/scn/run-1/media-fixtures/send-1-отчёт тест.pdf"\nexit 0\n' > "$T/scn5.sh"; chmod +x "$T/scn5.sh"
# the adb stub logs its arguments; with $T/adb5.forced present its screen is forced (as the stand was on 13.12)
# until `wm size reset` / `wm density reset`
cat > "$T/adb5.sh" <<EOS
#!/bin/sh
printf '%s\\n' "\$@" >> "$T/adb5.log"
case "\$*" in
  *"shell wm size reset") rm -f "$T/adb5.forced" ;;
  *"shell wm density reset") rm -f "$T/adb5.forced.d" ;;
  *"shell wm size") echo "Physical size: 400x898"; [ -e "$T/adb5.forced" ] && echo "Override size: 1280x800" ;;
  *"shell wm density") echo "Physical density: 156"; [ -e "$T/adb5.forced.d" ] && echo "Override density: 160" ;;
esac
exit 0
EOS
chmod +x "$T/adb5.sh"
run5   # baseline: the tip is recorded, nothing is built
B5="$(git -C "$C5" rev-parse refs/heads/master)"
printf '%s\n' "$B5" > "$S5D/built.android"; mkdir -p "$S5D/run-${B5:0:12}"
printf 'apk\n' > "$S5D/run-${B5:0:12}/app-x86_64-release.apk"; printf 'apk\n' > "$S5D/run-${B5:0:12}/app-arm64-v8a-release.apk"
printf 'import sys\nprint("SEL last line rc=0")\nsys.exit(0)\n' > "$W5/tool/check_selectors.py"
g5 add -A; g5 commit -q -m toolchange; g5 push -q "$C5" HEAD:refs/heads/master   # tool/-only: reuse applies
run5
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "reuse gate: the reuse path is the one taken" "$(grep -c '^STAGE android REUSED build' "$R5")" 1
chk "reuse gate: green lint is OK" "$(grep -c '^STAGE lint-selectors OK' "$R5")" 1
chk "reuse gate: green lint line comes before the REUSED line" \
  "$(awk '/^STAGE lint-selectors OK/{a=NR} /^STAGE android REUSED build/{b=NR} END{print (a && b && a < b) ? "yes" : "no"}' "$R5")" yes
chk "reuse gate: green lint reaches the scenario" "$(grep -c 'PHASE_SCENARIO CALLED' "$R5")" 1
chk "reuse gate: green lint does not rebuild" "$(grep -c 'SLOT BUILD CALLED' "$R5")" 0
# the scenario's fixtures leave the device's Download after the run, by exact name (12.12: 5 GB of past large files)
chk "fixtures drop: one rm on the device" "$(grep -c '^rm$' "$T/adb5.log" 2>/dev/null)" 1
chk "fixtures drop: the device is the run's" "$(grep -B3 '^rm$' "$T/adb5.log" | head -2 | tr '\n' ' ')" "-s x "
chk "display: an unforced screen is left alone" "$(grep -c '^reset$' "$T/adb5.log")" 0
chk "display: and the run says nothing about it" "$(grep -c '^STAGE scenario display reset' "$R5")" 0
chk "fixtures drop: exactly the pushed names, quoted" "$(grep -c "^'/sdcard/Download/send-1-media-large.bin'$\|^'/sdcard/Download/send-1-отчёт тест.pdf'$" "$T/adb5.log")" 2
chk "fixtures drop: nothing else is removed" "$(grep -c '^./sdcard/' "$T/adb5.log")" 2
chk "fixtures drop: the run says so" "$(grep -c '^STAGE scenario fixtures dropped 2 from /sdcard/Download (rc 0)$' "$R5")" 1
# a screen forced from outside the run goes back to the device's own before the scenario (13.12: 1280x800 left
# on the stand hid Delete below the message menu's visible part, delete_message_both_sides red on every run)
: > "$T/adb5.log"; : > "$T/adb5.forced"; : > "$T/adb5.forced.d"
printf '%s\n' "$B5" > "$S5D/built.android"
printf 'import sys\nprint("SEL last line rc=0")\nsys.exit(0)\n' > "$W5/tool/check_selectors.py"; echo 1 > "$W5/tool/forced"
g5 add -A; g5 commit -q -m forced; g5 push -q "$C5" HEAD:refs/heads/master
run5
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "display: the forced size is reset before the scenario" "$(awk '/^reset$/{r=NR} END{print r?"y":"n"}' "$T/adb5.log"):$([ -e "$T/adb5.forced" ] && echo n || echo y)" y:y
chk "display: the forced density is reset too" "$([ -e "$T/adb5.forced.d" ] && echo n || echo y)" y
chk "display: the run names what was forced and what it is now" "$(grep -c '^STAGE scenario display reset: forced size 1280x800, density 160; now Physical size: 400x898$' "$R5")" 1
chk "display: the reset comes before the scenario" "$(awk '/^STAGE scenario display reset/{a=NR} /PHASE_SCENARIO CALLED/{b=NR} END{print (a && b && a < b) ? "y" : "n"}' "$R5")" y
# the reuse source disappears after the run was planned (13.12: a concurrent run's PRUNE removed it and
# the master run copied no APK): the run builds instead of running the scenario on a missing APK.
# The tree's own selectors lint runs inside the reuse branch before the copy, so it removes the source.
printf 'import shutil, sys\nshutil.rmtree("%s/run-%s", ignore_errors=True)\nprint("SEL last line rc=0")\nsys.exit(0)\n' "$S5D" "${B5:0:12}" > "$W5/tool/check_selectors.py"
printf '#!/bin/sh\necho "SLOT BUILD CALLED"\nprintf apk > "$3/app-x86_64-release.apk"; printf apk > "$3/app-arm64-v8a-release.apk"\nexit 0\n' > "$T/slotbuild5b.sh"; chmod +x "$T/slotbuild5b.sh"
g5 add -A; g5 commit -q -m toolgone; g5 push -q "$C5" HEAD:refs/heads/master
run5 PB_ANDROID_BUILD_CMD="$T/slotbuild5b.sh"
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "reuse gone: the run says the source is gone" "$(grep -c '^STAGE android reuse source of .* is gone: building$' "$R5")" 1
chk "reuse gone: no REUSED line" "$(grep -c '^STAGE android REUSED build' "$R5")" 0
chk "reuse gone: the run builds" "$(grep -c 'SLOT BUILD CALLED' "$R5")" 1
chk "reuse gone: the built APK reaches the scenario" "$(grep -c 'PHASE_SCENARIO CALLED' "$R5")" 1
chk "reuse gone: the verdict does not claim a reused build" "$(grep '^ANDROID ' "$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/verdict3" 2>/dev/null | grep -c 'build=reused')" 0
printf 'import sys\nprint("SEL last line rc=1")\nsys.exit(1)\n' > "$W5/tool/check_selectors.py"
g5 add -A; g5 commit -q -m toolred; g5 push -q "$C5" HEAD:refs/heads/master
run5
R5="$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)/run.log"
chk "reuse gate: red lint names the stage" "$(grep -c '^STAGE lint-selectors FAIL: SEL last line rc=1$' "$R5")" 1
chk "reuse gate: red lint never reaches the scenario" "$(grep -c 'PHASE_SCENARIO CALLED' "$R5")" 0
chk "reuse gate: red lint copies no APK" "$(ls "$S5D/run-$(git -C "$C5" rev-parse refs/heads/master | cut -c1-12)"/app-*-release.apk 2>/dev/null | wc -l)" 0
chk "reuse gate: red lint is the failed step of the run" "$(awk -F'\t' '$4=="FAIL"{print $8}' "$S5D/journal.tsv" | tail -1 | grep -c 'lint-selectors')" 1

# ---- publish step: the master tip's Android build into PB_PUBLISH_ROOT ----
C3="$T/c3.git"; W3="$T/w3"; S3D="$T/c3state"; PUB="$T/pub"; L3="$S3D/tick.log"; J3="$S3D/journal.tsv"
git -c init.defaultBranch=master init -q --bare "$C3"; git init -q "$W3"
g3() { git -C "$W3" -c user.email=t@t -c user.name=t "$@"; }
printf '#!/bin/sh\necho "$1 $2" >> "%s/runs3"\necho "apk-of-$1" > "$3/app-x86_64-release.apk"\necho "${PB_MODE:-check}" > "$3/app-x86_64-release.apk.mode"\nexit ${STUB_RC3:-0}\n' "$T" > "$T/pipe3.sh"; chmod +x "$T/pipe3.sh"
run3() { env PB_MODE=tag PB_CANON="$C3" PB_STATE="$S3D" PB_BUILD_TREE="$T/wt3" PB_PIPELINE_CMD="$T/pipe3.sh" "$@" bash "$SCRIPT"; }
pub_n() { ls -d "$PUB"/android-* 2>/dev/null | wc -l; }
runs3() { [ -f "$T/runs3" ] && wc -l < "$T/runs3" || echo 0; }
mkdir -p "$PUB"
g3 commit -q --allow-empty -m base; g3 push -q "$C3" HEAD:refs/heads/master; g3 push -q "$C3" HEAD:refs/heads/task/old
run3   # baseline
# master tip built and OK; the variable is unset: off, nothing put out
g3 commit -q --allow-empty -m pm1; PM1="$(g3 rev-parse HEAD)"; g3 push -q "$C3" HEAD:refs/heads/master
run3
chk "publish: unset variable -> off line" "$(grep -c 'publish: off' "$L3")" 1
chk "publish: unset variable -> nothing put out" "$(pub_n)" 0
# the variable is set: OK under a foreign branch name, its directory holds the APK of that sha
run3 PB_PUBLISH_ROOT="$PUB"
chk "publish: OK under another name -> directory put out" "$([ -d "$PUB/android-${PM1:0:8}-release" ] && echo yes || echo no)" yes
chk "publish: the APK is the one of that sha" "$(cat "$PUB/android-${PM1:0:8}-release/app-x86_64-release.apk" 2>/dev/null)" "apk-of-$PM1"
chk "publish: BASE.txt has the full sha" "$(cat "$PUB/android-${PM1:0:8}-release/BASE.txt" 2>/dev/null)" "$PM1"
chk "publish: no temporary directory left" "$(ls -A "$PUB" | grep -c '^\.publish\.')" 0
chk "publish: no extra build was needed" "$(runs3)" 1
# already put out: nothing
before="$(runs3)"; run3 PB_PUBLISH_ROOT="$PUB"
chk "publish: already there -> still one directory" "$(pub_n)" 1
chk "publish: already there -> no build" "$(( $(runs3) - before ))" 0
chk "publish: already there -> line" "$(grep -c 'already there' "$L3")" 1
# a tip whose build FAILs is not an OK (its directory even holds an APK): nothing put out, the reason is a line
g3 commit -q --allow-empty -m pm2; PM2="$(g3 rev-parse HEAD)"; g3 push -q "$C3" HEAD:refs/heads/master
before="$(runs3)"; run3 PB_PUBLISH_ROOT="$PUB" STUB_RC3=1
chk "publish: FAIL is in the journal" "$(awk -F'\t' -v s="$PM2" '$2==s && $4=="FAIL"' "$J3" | wc -l)" 1
chk "publish: no OK -> nothing put out" "$(pub_n)" 1
chk "publish: no OK -> reason line" "$(grep -c "no OK for master ${PM2:0:12}" "$L3")" 1
# the next tick: the sha has its verdict, so it is neither built again nor queued by the publish step
before="$(runs3)"; run3 PB_PUBLISH_ROOT="$PUB"
chk "publish: no OK -> no build queued" "$(( $(runs3) - before ))" 0
chk "publish: FAIL only -> nothing put out" "$(pub_n)" 1
chk "publish: FAIL only -> no build queued" "$(( $(runs3) - before ))" 0
# legacy journal lines from the time branches were built: OK for the new tip under a foreign branch name,
# whose directory holds another sha's APK, and no run of its own as master. The APK left is not the tip's.
g3 commit -q --allow-empty -m pm2b; PM2B="$(g3 rev-parse HEAD)"; g3 push -q "$C3" HEAD:refs/heads/master
g3 commit -q --allow-empty -m other; PX="$(g3 rev-parse HEAD)"
printf '2026-01-01T00:00:00Z\t%s\ttask/feat-b\tOK\t1\ttk\trc=0\n2026-01-02T00:00:00Z\t%s\ttask/feat-b\tOK\t1\ttk\trc=0\n' "$PM2B" "$PX" >> "$J3"
mkdir -p "$S3D/task_feat-b"; echo "apk-of-$PX" > "$S3D/task_feat-b/app-x86_64-release.apk"
n0="$(wc -l < "$J3")"; t0="$(wc -l < "$L3")"; r0="$(runs3)"
env PB_CANON="$C3" PB_STATE="$S3D" PB_PUBLISH_ROOT="$PUB" bash "$SCRIPT" --publish-dry-run > "$T/dry3.out" 2>&1; chk "publish: dry-run rc" "$?" 0
chk "publish: dry-run says it would queue" "$(grep -c "^publish: would queue ${PM2B:0:12} for a build as branch master" "$T/dry3.out")" 1
chk "publish: dry-run writes no journal line" "$(wc -l < "$J3")" "$n0"
chk "publish: dry-run writes no log line" "$(wc -l < "$L3")" "$t0"
chk "publish: dry-run builds nothing" "$(runs3)" "$r0"
chk "publish: dry-run puts nothing out" "$(pub_n)" 1
# the real tick: the tip is built as master (the tick does it, the publish step would otherwise) and put out
run3 PB_PUBLISH_ROOT="$PUB"
chk "publish: tip built as branch master" "$(tail -1 "$T/runs3")" "$PM2B master"
chk "publish: master run has its own journal line" "$(awk -F'\t' -v s="$PM2B" '$2==s && $3=="master" && $4=="OK"' "$J3" | wc -l)" 1
chk "publish: queued build is put out" "$(cat "$PUB/android-${PM2B:0:8}-release/app-x86_64-release.apk" 2>/dev/null)" "apk-of-$PM2B"
chk "publish: the other sha's APK was not taken" "$(grep -c "apk-of-$PX" "$PUB"/android-*/app-x86_64-release.apk | grep -vc ':0$')" 0
chk "publish: nothing was deleted" "$(pub_n)" 2
# dry-run when the master directory holds the APK: names the source and writes nothing
g3 commit -q --allow-empty -m pm3; PM3="$(g3 rev-parse HEAD)"; g3 push -q "$C3" HEAD:refs/heads/master; run3
t0="$(wc -l < "$L3")"
env PB_CANON="$C3" PB_STATE="$S3D" PB_PUBLISH_ROOT="$PUB" bash "$SCRIPT" --publish-dry-run > "$T/dry3.out" 2>&1
chk "publish: dry-run names the directory it would put out" "$(grep -c "^publish: would put out android-${PM3:0:8}-release from .*/master/app-x86_64-release.apk" "$T/dry3.out")" 1
chk "publish: dry-run with a source puts nothing out" "$(pub_n)" 2
chk "publish: dry-run with a source writes no log line" "$(wc -l < "$L3")" "$t0"
chk "publish: dry-run without the variable says off" "$(env PB_CANON="$C3" PB_STATE="$S3D" bash "$SCRIPT" --publish-dry-run 2>&1)" "publish: off"

# ---- journal columns step= and delays= (a failed step, DELAY lines of the scenario log) ----
C4="$T/c4.git"; W4="$T/w4"; S4D="$T/c4state"; J4="$S4D/journal.tsv"
git -c init.defaultBranch=master init -q --bare "$C4"; git init -q "$W4"
g4() { git -C "$W4" -c user.email=t@t -c user.name=t "$@"; }
printf '#!/bin/sh\necho "$1 $2" >> "%s/runs4"\necho "apk-of-$1" > "$3/app-x86_64-release.apk"\necho tag > "$3/app-x86_64-release.apk.mode"\n[ -f "%s/scn4.log" ] && cp "%s/scn4.log" "$3/scenario.log"\n[ -f "%s/stage4" ] && cat "%s/stage4"\nexit ${STUB_RC4:-0}\n' "$T" "$T" "$T" "$T" "$T" > "$T/pipe4.sh"; chmod +x "$T/pipe4.sh"
run4() { env PB_CANON="$C4" PB_STATE="$S4D" PB_BUILD_TREE="$T/wt4" PB_PIPELINE_CMD="$T/pipe4.sh" "$@" bash "$SCRIPT"; }
runs4() { [ -f "$T/runs4" ] && wc -l < "$T/runs4" || echo 0; }
g4 commit -q --allow-empty -m base; g4 push -q "$C4" HEAD:refs/heads/master; g4 push -q "$C4" HEAD:refs/heads/task/old
run4   # baseline
# OK without any DELAY line
g4 commit -q --allow-empty -m ok1; K1="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K1:refs/heads/master"; run4
chk "journal: OK without DELAY has 9 columns" "$(awk -F'\t' -v s="$K1" '$2==s {print NF}' "$J4")" 10
chk "journal: OK without DELAY is step=- delays=-" "$(awk -F'\t' -v s="$K1" '$2==s {print $8 " " $9}' "$J4")" "step=- delays=-"
# FAIL with a named step and DELAY lines
printf 'OK a_step\nDELAY a_step 120 500\nDELAY send_message 900 500\nFAIL send_message no echo\nSCENARIO: FAIL steps=1/3 mode=release apk=x failed=send_message\n' > "$T/scn4.log"
g4 commit -q --allow-empty -m fail1; K2="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K2:refs/heads/master"; STUB_RC4=1 run4
chk "journal: FAIL verdict" "$(awk -F'\t' -v s="$K2" '$2==s {print $4}' "$J4")" FAIL
chk "journal: FAIL has the failed step" "$(awk -F'\t' -v s="$K2" '$2==s {print $8}' "$J4")" "step=send_message"
chk "journal: FAIL has the delays" "$(awk -F'\t' -v s="$K2" '$2==s {print $9}' "$J4")" "delays=a_step:120/500,send_message:900/500"
chk "journal: FAIL line has 9 columns" "$(awk -F'\t' -v s="$K2" '$2==s {print NF}' "$J4")" 10
# no failed= in the summary: the last FAIL step line is taken
printf 'DELAY s1 5 9\nFAIL s7 boom\nSCENARIO: FAIL steps=1/3\n' > "$T/scn4.log"
g4 commit -q --allow-empty -m fail2; K3="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K3:refs/heads/master"; STUB_RC4=1 run4
chk "journal: step from the last FAIL line" "$(awk -F'\t' -v s="$K3" '$2==s {print $8}' "$J4")" "step=s7"
# a build stage failure without a scenario log: the failed STAGE
rm -f "$T/scn4.log"; printf 'STAGE cores FAIL\n' > "$T/stage4"
g4 commit -q --allow-empty -m fail3; K4="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K4:refs/heads/master"; STUB_RC4=1 run4
chk "journal: step from a failed STAGE" "$(awk -F'\t' -v s="$K4" '$2==s {print $8 " " $9}' "$J4")" "step=cores delays=-"
rm -f "$T/stage4"
# OK with DELAY lines keeps them
printf 'DELAY s1 5 9\nSCENARIO: OK steps=1/1 mode=release apk=x\n' > "$T/scn4.log"
g4 commit -q --allow-empty -m ok2; K5="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K5:refs/heads/master"; run4
chk "journal: OK with DELAY" "$(awk -F'\t' -v s="$K5" '$2==s {print $8 " " $9}' "$J4")" "step=- delays=s1:5/9"
# DELAY lines with extra trailing fields: the first four are read, the rest ignored; non-integer ms is dropped
printf 'DELAY s1 5 9 load=1.23\nDELAY s2 7 8 load=0.5 extra=x\nDELAY s3 1.5 9 load=1\nSCENARIO: OK steps=1/1 mode=release apk=x\n' > "$T/scn4.log"
g4 commit -q --allow-empty -m ok3; K6="$(g4 rev-parse HEAD)"; g4 push -q "$C4" "$K6:refs/heads/master"; run4
chk "journal: DELAY with extra fields" "$(awk -F'\t' -v s="$K6" '$2==s {print $9}' "$J4")" "delays=s1:5/9,s2:7/8"
rm -f "$T/scn4.log"
# mixed journal: an old 7-column OK line (branch name master) is read like the new ones by already_done, the APK choice and the OK check of the tip
g4 commit -q --allow-empty -m m7; M7="$(g4 rev-parse HEAD)"; g4 push -q "$C4" HEAD:refs/heads/master
mkdir -p "$S4D/master"; echo apk-old7 > "$S4D/master/app-x86_64-release.apk"; echo tag > "$S4D/master/app-x86_64-release.apk.mode"; echo "$M7" > "$S4D/master/SHA"   # the published copy names its sha (parallel dispatcher); an APK of another sha is never put out
printf '2026-01-01T00:00:00Z\t%s\tmaster\tOK\t1\ttk\trc=0\n' "$M7" >> "$J4"
n0="$(runs4)"; run4
chk "journal mixed: old line counts as done" "$(( $(runs4) - n0 ))" 0
PUB4="$T/pub4"; mkdir -p "$PUB4"
env PB_CANON="$C4" PB_STATE="$S4D" PB_PUBLISH_ROOT="$PUB4" bash "$SCRIPT" --publish-dry-run > "$T/dry4.out" 2>&1
chk "journal mixed: old OK line gives the APK" "$(grep -c "^publish: would put out android-${M7:0:8}-release from .*/master/app-x86_64-release.apk" "$T/dry4.out")" 1
g4 commit -q --allow-empty -m m9; M9="$(g4 rev-parse HEAD)"; g4 push -q "$C4" HEAD:refs/heads/master; run4
env PB_CANON="$C4" PB_STATE="$S4D" PB_PUBLISH_ROOT="$PUB4" bash "$SCRIPT" --publish-dry-run > "$T/dry4.out" 2>&1
chk "journal mixed: new OK line gives the APK" "$(grep -c "^publish: would put out android-${M9:0:8}-release from .*/master/app-x86_64-release.apk" "$T/dry4.out")" 1

# ---- single nesting: core target dir base is passed without /$t (build-core appends by-target/$t) ----
if grep -Fq 'BARECHAT_CORE_TARGET_DIR="$PB_CORE_TARGET_BASE/$t"' "$SCRIPT"; then
  chk "push_build: core target dir base without target suffix (no double by-target nesting)" bad ok
elif grep -Fq 'BARECHAT_CORE_TARGET_DIR="$PB_CORE_TARGET_BASE"' "$SCRIPT"; then
  chk "push_build: core target dir base without target suffix (no double by-target nesting)" ok ok
else
  chk "push_build: core target dir base without target suffix (no double by-target nesting)" missing ok
fi

if [ "$fail" = 0 ]; then echo "test_push_build: $total/$total ok"; else echo "test_push_build: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
