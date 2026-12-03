#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_REVIEW_CHECKOUT_TEST
# purpose: Prove that a tick with every cleanup variable set never touches the canon's own
#   checkout (the normal, non-bare repository whose master is built).
# intent: The canon here is a normal checkout (git init --separate-git-dir) with master checked
#   out and a dirty file in it. After OK ticks with PB_DELETE_MERGED=1 and the old tree
#   variables set, the checkout directory, its file, its HEAD and master are unchanged, no
#   TREES line is logged, a merged task/* branch that nobody has checked out is deleted, a
#   task/* branch with a commit master lacks is kept, and so is a merged task/* branch that
#   the canon's own checkout has checked out (checked by switching it there).  A closed task never makes an unmerged branch deletable.
# context: Usage: tool/push_build/test_push_build_review_checkout.sh [script]
# END_PUSH_BUILD_REVIEW_CHECKOUT_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" = "$3" ]; then :; else fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
R="$T/review"; mkdir -p "$R"
git -c init.defaultBranch=master init -q --separate-git-dir "$T/review.gitdir" "$R"
g() { git -C "$R" -c user.email=t@t -c user.name=t "$@"; }
g commit -q --allow-empty -m base
echo precious > "$R/notes.txt"          # untracked file in the canon checkout
g branch task/merged-one
g branch task/merged-held
g branch task/sib-p9                       # a merged sibling of the same task number
g checkout -q -b task/ahead-p9; g commit -q --allow-empty -m ahead-work9; g checkout -q master
g checkout -q -b task/ahead; g commit -q --allow-empty -m ahead-work; g checkout -q master
printf '#!/bin/sh\necho "$1 $2" >> "%s/runs"\necho "STAGE stub OK"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"; chmod +x "$T/pipe.sh" "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$R" PB_STATE="$T/state" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="$T/pipe.sh" PB_HUB_CMD="$T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
printf '#!/bin/sh\necho "#$1 [x] done"\n' > "$T/hubstub.sh"; chmod +x "$T/hubstub.sh"
tick() { PB_TASK_PREFIX=pre- PB_TASK_STATUS_CMD="$T/hubstub.sh" PB_DELETE_MERGED=1 PB_TREES_ROOT="$T" PB_TREES_ROLES=review PB_TREES_PROTECT= bash "$SCRIPT"; }
tick                                      # baseline
g commit -q --allow-empty -m next; M="$(g rev-parse master)"
g branch task/merged-two
g checkout -q task/merged-held            # merged, but the canon checkout holds it
# the tick needs master to be the tip it reads; keep master moving while the checkout sits on another branch
tick
chk "the master tip was built" "$(cut -d' ' -f1 "$T/runs" 2>/dev/null | grep -c "$M")" 1
chk "canon checkout directory and its file are intact" "$(cat "$R/notes.txt" 2>/dev/null)" precious
chk "canon checkout still on the branch it was on" "$(g symbolic-ref --short HEAD)" task/merged-held
chk "master is unchanged" "$(g rev-parse master)" "$M"
chk "no TREES line" "$(grep -c TREES "$T/state/tick.log")" 0
chk "merged branch nobody holds is deleted" "$(g show-ref --verify -q refs/heads/task/merged-one && echo yes || echo no)/$(g show-ref --verify -q refs/heads/task/merged-two && echo yes || echo no)" no/no
chk "merged branch held by the canon checkout is kept" "$(g show-ref --verify -q refs/heads/task/merged-held && echo yes || echo no)" yes
chk "branch with a commit master lacks is kept" "$(g show-ref --verify -q refs/heads/task/ahead && echo yes || echo no)" yes
chk "branch with a commit master lacks is kept even when its task is closed and a sibling is merged" "$(g show-ref --verify -q refs/heads/task/ahead-p9 && echo yes || echo no)" yes
g checkout -q master
printf 'total %s, failed %s\n' "$total" "$fail"
[ "$fail" = 0 ] && echo "PASS test_push_build_review_checkout" || { echo "FAIL test_push_build_review_checkout"; exit 1; }
