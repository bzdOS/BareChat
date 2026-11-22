#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_ACCEPT_IN_TREE
# purpose: Prove scripts/accept_in_tree.sh removes its tree on success, failure
#   and signal. Builds a scratch repo; never touches the real one.
# input: none. ACCEPT_TREE_TEST_MUTATE=1 makes the script skip its trap so
#   the test must go red.
# output: PASS/FAIL lines and `RESULT: FAIL n of N` or `RESULT: PASS N of N`.
# sideEffects: temp directory, removed at exit.
# END_TEST_ACCEPT_IN_TREE
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$here/accept_in_tree.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
repo="$work/repo"; parent="$work/parent"
mkdir "$repo" "$parent"
git -C "$repo" init -q
git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init
total=0; failed=0
check() { # name, condition-rc
  total=$((total+1))
  if [ "$2" -eq 0 ]; then echo "PASS $1"; else echo "FAIL $1"; failed=$((failed+1)); fi
}
leftovers() { ls -A "$parent" | wc -l; }

out="$("$script" -C "$repo" --dir "$parent" HEAD -- true 2>&1)"; rc=$?
check "success: rc 0" "$rc"
check "success: tree gone" "$([ "$(leftovers)" = 0 ]; echo $?)"
check "success: summary says removed" "$(printf '%s' "$out" | grep -q 'tree=removed'; echo $?)"

"$script" -C "$repo" --dir "$parent" HEAD -- bash -c 'exit 7' >/dev/null 2>&1; rc=$?
check "failure: rc 7" "$([ "$rc" = 7 ]; echo $?)"
check "failure: tree gone" "$([ "$(leftovers)" = 0 ]; echo $?)"

"$script" -C "$repo" --dir "$parent" HEAD -- bash -c 'kill -TERM $PPID; sleep 5' >/dev/null 2>&1
check "signal from command: tree gone" "$([ "$(leftovers)" = 0 ]; echo $?)"
# leftover from a mutated run would poison later cases: clean via git, not rm
for d in "$parent"/*; do [ -e "$d" ] && git -C "$repo" worktree remove --force "$d"; done 2>/dev/null

"$script" -C "$repo" --dir "$parent" HEAD -- sleep 30 >/dev/null 2>&1 &
pid=$!
for _ in $(seq 50); do [ "$(leftovers)" != 0 ] && break; sleep 0.1; done
kill -TERM "$pid"; wait "$pid" 2>/dev/null
check "background kill: tree gone" "$([ "$(leftovers)" = 0 ]; echo $?)"

n="$(git -C "$repo" worktree list | wc -l)"
check "worktree list shows only main tree" "$([ "$n" = 1 ]; echo $?)"

# the tree is prepared (flutter gen-l10n) before the command runs; a fake flutter stands in
fb="$work/fakebin"; mkdir "$fb"
printf '#!/bin/sh\n[ "$1" = gen-l10n ] || exit 3\n[ "${FAKE_FLUTTER_RC:-0}" = 0 ] || exit "$FAKE_FLUTTER_RC"\nmkdir -p lib/l10n && echo gen > lib/l10n/l10n.dart\n' > "$fb/flutter"; chmod +x "$fb/flutter"
lrepo="$work/lrepo"; mkdir "$lrepo"; git -C "$lrepo" init -q; : > "$lrepo/l10n.yaml"; git -C "$lrepo" add l10n.yaml
git -C "$lrepo" -c user.name=t -c user.email=t@example.invalid commit -q -m init
PATH="$fb:$PATH" "$script" -C "$lrepo" --dir "$parent" HEAD -- test -f lib/l10n/l10n.dart >/dev/null 2>&1; rc=$?
check "prepare: l10n exists when the command runs" "$rc"
FAKE_FLUTTER_RC=5 PATH="$fb:$PATH" "$script" -C "$lrepo" --dir "$parent" HEAD -- true >/dev/null 2>&1; rc=$?
check "prepare: generator failure fails the run" "$([ "$rc" = 5 ]; echo $?)"
check "prepare: failed run leaves no tree" "$([ "$(leftovers)" = 0 ]; echo $?)"

if [ "$failed" -eq 0 ]; then echo "RESULT: PASS $total of $total"; else echo "RESULT: FAIL $failed of $total"; fi
[ "$failed" -eq 0 ]
