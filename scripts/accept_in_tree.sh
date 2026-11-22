#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_ACCEPT_IN_TREE
# purpose: Run an acceptance command against a revision in a throwaway detached
#   worktree that always removes itself (git worktree remove, never rm -rf).
# input: [-C <repo>] [--dir <parent>] <rev> -- <command...>. Parent dir comes
#   from --dir or ACCEPT_TREE_DIR, default ${TMPDIR:-/var/tmp}. Repo comes from
#   -C or ACCEPT_TREE_REPO, default the git toplevel of the cwd.
# output: the command's own output, then one line
#   `ACCEPT-TREE: rev=<sha> rc=<n> tree=removed|LEFT <path>`; exit code is the
#   command's, or non-zero if the tree could not be removed.
# sideEffects: creates and removes a worktree and a mktemp directory.
# context: scripts/close-task-worktree.sh closes long-lived task trees; this is
#   the ephemeral counterpart. ACCEPT_TREE_TEST_MUTATE=1 skips the cleanup trap
#   (test hook only, proves the test can fail).
# END_ACCEPT_IN_TREE
set -euo pipefail

die() { printf '%s\n' "$*" >&2; exit 2; }
usage="usage: $0 [-C <repo>] [--dir <parent>] <rev> -- <command...>"

repo="${ACCEPT_TREE_REPO:-}"
parent="${ACCEPT_TREE_DIR:-${TMPDIR:-/var/tmp}}"
while [ $# -gt 0 ]; do
  case "$1" in
    -C) [ $# -ge 2 ] || die "$usage"; repo="$2"; shift 2 ;;
    --dir) [ $# -ge 2 ] || die "$usage"; parent="$2"; shift 2 ;;
    *) break ;;
  esac
done
[ $# -ge 3 ] && [ "$2" = "--" ] || die "$usage"
rev="$1"; shift 2
[ -n "$repo" ] || repo="$(git rev-parse --show-toplevel)" || die "not in a git checkout"
sha="$(git -C "$repo" rev-parse --verify "$rev^{commit}")" || die "unknown rev: $rev"
[ -d "$parent" ] || die "no such parent directory: $parent"

tree="$(mktemp -d "${parent%/}/accept-tree.XXXXXX")"
rc=0; child=
state="LEFT $tree"
finish() {
  trap - EXIT
  local rm_rc=0
  [ -z "${child:-}" ] || kill "$child" 2>/dev/null || true
  if git -C "$repo" worktree remove --force "$tree" 2>/dev/null; then
    git -C "$repo" worktree prune || true
    state=removed
  else
    rm_rc=1
    printf 'ACCEPT-TREE: ERROR: git worktree remove failed for %s\n' "$tree" >&2
  fi
  printf 'ACCEPT-TREE: rev=%s rc=%s tree=%s\n' "$sha" "$rc" "$state"
  [ "$rc" -ne 0 ] && exit "$rc"
  exit "$rm_rc"
}
on_exit() { rc=$?; finish; }
if [ "${ACCEPT_TREE_TEST_MUTATE:-}" != 1 ]; then
  trap on_exit EXIT
  trap 'rc=143; exit 143' TERM
  trap 'rc=130; exit 130' INT
  trap 'rc=129; exit 129' HUP
fi

# mktemp made the directory; worktree add needs it empty or absent: it accepts empty.
git -C "$repo" worktree add --detach "$tree" "$sha" >/dev/null
cd "$tree"
bash "$(dirname "${BASH_SOURCE[0]}")/prepare_tree.sh" "$tree" || exit $?
# Run as a child so a signal to this script is handled between commands.
"$@" &
child=$!
set +e
wait "$child"; rc=$?
# A trapped signal interrupts wait; the trap exits, so reaching here means a normal end.
exit "$rc"
