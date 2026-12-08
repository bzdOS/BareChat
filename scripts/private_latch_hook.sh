#!/bin/sh
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Privacy latch: install as <gitdir>/hooks/reference-transaction. In state
# "prepared" it refuses moving refs/heads/master to commits that
# check_no_private.py --commits finds private data in. The checker and the
# private patterns file live OUTSIDE the work tree (<gitdir>/latch/), so a
# commit being checked cannot edit the checker that judges it. Fails closed.
#
# git calls: $1 = prepared|committed|aborted, stdin: "<old> <new> <refname>".
[ "$1" = "prepared" ] || exit 0

# The common dir, not --git-dir: in a linked worktree --git-dir is the
# per-worktree dir, while refs/heads/master and hooks are shared by all.
gitdir=$(git rev-parse --git-common-dir) || exit 1
checker=${BARECHAT_LATCH_CHECKER:-$gitdir/latch/check_no_private.py}
patterns=${BARECHAT_LATCH_PATTERNS:-$gitdir/latch/patterns.txt}
zeros=0000000000000000000000000000000000000000

while read -r old new ref; do
    [ "$ref" = "refs/heads/master" ] || continue
    [ "$new" != "$zeros" ] || continue
    # git passes a zero old value when the caller set none (git branch -f,
    # update-ref without <oldvalue>); then the range would be the whole history
    # behind new. The ref's current value is the real old one.
    if [ "$old" = "$zeros" ]; then
        old=$(git rev-parse -q --verify "$ref^{commit}") || old=$zeros
    fi
    if [ ! -f "$checker" ] || [ ! -f "$patterns" ]; then
        echo "private latch: checker or patterns missing, refusing" >&2
        exit 1
    fi
    if ! out=$(python3 "$checker" --patterns "$patterns" --commits "$old..$new" 2>&1); then
        printf '%s\n' "$out" | sed 's/^/private latch refused refs\/heads\/master: /' >&2
        exit 1
    fi
done
exit 0
