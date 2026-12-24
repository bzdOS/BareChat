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
#   Shared setup: tick_test_lib.sh. The build phase, reuse gate, publish step and journal columns
#   are in test_push_build_phase.sh.
# END_PUSH_BUILD_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/tick_test_lib.sh"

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
chmod +x "$T/pipe.sh"
printf 'MemAvailable: 1000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.low"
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
C2="$T/c2.git"; W2="$T/w2"; S2D="$T/c2state"; TR="$T/trees"
# keep_one holds every path under the data disk, where a build slot puts TMPDIR: the bundles live in /tmp
BU="$(mktemp -d /tmp/pb-bundles.XXXXXX)"
trap 'rm -rf "$BU"; [ -n "${PB_KEEP:-}" ] || rm -rf "$T"' EXIT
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

finish test_push_build
