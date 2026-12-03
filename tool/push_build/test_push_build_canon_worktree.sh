#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_CANON_WORKTREE_TEST
# purpose: Check that push_build.sh reads the canon with a real git dir when PB_CANON is a checkout.
# intent: push_build.sh must not contain git --git-dir="$CANON"; the CANON_GIT line it computes is
#   run against a bare repo and a checkout whose .git is a FILE (as in a git worktree), and
#   git --git-dir=$CANON_GIT log must return the commit message in both.
# context: Usage: tool/push_build/test_push_build_canon_worktree.sh [script]   (script defaults
#   to the push_build.sh next to this file). The checkout is made with --separate-git-dir, which
#   gives the same "gitdir: ..." file as a worktree.
# END_PUSH_BUILD_CANON_WORKTREE_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" = "$3" ]; then :; else fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git -c init.defaultBranch=master init -q --separate-git-dir "$T/wt.gitdir" "$T/wt"
git -C "$T/wt" commit -q --allow-empty -m "fix thing #123"
git -c init.defaultBranch=master init -q --bare "$T/bare.git"
git -C "$T/wt" push -q "$T/bare.git" master
sha="$(git -C "$T/wt" rev-parse HEAD)"
chk wt-dotgit-is-file "$([ -f "$T/wt/.git" ] && echo y || echo n)" y

chk no-bare-gitdir-canon "$(grep -c -- '--git-dir="\$CANON"' "$SCRIPT")" 0
line="$(grep '^CANON_GIT=' "$SCRIPT")"
chk canon-git-line-present "$([ -n "$line" ] && echo y || echo n)" y
for kind in bare.git wt; do
  CANON="$T/$kind"; CANON_GIT="$CANON"   # old script: --git-dir="$CANON" directly
  [ -z "$line" ] || eval "$line"
  chk "msg-$kind" "$(git --git-dir="$CANON_GIT" log -1 --format=%s "$sha" 2>/dev/null)" "fix thing #123"
done
echo "canon_worktree: $((total-fail))/$total passed"
[ "$fail" = 0 ]
