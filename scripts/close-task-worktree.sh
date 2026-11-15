#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Close a task: remove its worktree after dropping build leftovers.
#
#   scripts/close-task-worktree.sh [--dry-run] <worktree-path>
#
# Refuses when the path is not a linked worktree, is a build tree (has
# .barechat-build-tree), has modified tracked files, has commits that no origin
# branch contains, or has untracked non-ignored files (listed: may be work).
# Otherwise removes build/, .dart_tool/ and native/*/target/, then the worktree.
# BARECHAT_REPO (optional): the main checkout the worktree must belong to.
set -euo pipefail

die() { printf '%s\n' "$*" >&2; exit 1; }

dry=
path=
for a in "$@"; do
  case "$a" in
    --dry-run) dry=1 ;;
    -*) die "unknown flag: $a" ;;
    *) [ -z "$path" ] || die "usage: $0 [--dry-run] <worktree-path>"; path="$a" ;;
  esac
done
[ -n "$path" ] || die "usage: $0 [--dry-run] <worktree-path>"
[ -d "$path" ] || die "no such directory: $path"
root="$(cd "$path" && pwd -P)"
top="$(git -C "$root" rev-parse --show-toplevel 2>/dev/null)" || die "not a git checkout: $root"
[ "$(cd "$top" && pwd -P)" = "$root" ] || die "not the root of a worktree: $root (root is $top)"
gitdir="$(cd "$root" && cd "$(git rev-parse --git-dir)" && pwd -P)"
common="$(cd "$root" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
[ "$gitdir" != "$common" ] || die "refusing: $root is the main checkout, not a linked worktree"
if [ -n "${BARECHAT_REPO:-}" ]; then
  want="$(cd "$BARECHAT_REPO" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
  [ "$want" = "$common" ] || die "refusing: $root belongs to another repository"
fi
[ ! -e "$root/.barechat-build-tree" ] || die "refusing: $root is a build tree (.barechat-build-tree present)"

dirty="$(git -C "$root" status --porcelain --untracked-files=no)"
[ -z "$dirty" ] || die "refusing: uncommitted changes to tracked files:
$dirty"
if [ -z "$(git -C "$root" branch -r --contains HEAD 2>/dev/null)" ]; then
  die "refusing: HEAD is in no origin branch (unpushed commits); push first"
fi
untracked="$(git -C "$root" ls-files --others --exclude-standard)"
[ -z "$untracked" ] || die "refusing: untracked files that are not ignored (may be work):
$untracked"

main="$(git -C "$root" worktree list --porcelain | sed -n '1s/^worktree //p')"
size_kb="$(du -sk -- "$root" | cut -f1)"
for d in "${root:?}/build" "${root:?}/.dart_tool" "${root:?}"/native/*/target; do
  [ -e "$d" ] && [ ! -L "$d" ] || continue
  if [ -n "$dry" ]; then printf 'would remove %s\n' "$d"; else rm -rf -- "$d"; printf 'removed %s\n' "$d"; fi
done
if [ -n "$dry" ]; then
  printf 'would run: git worktree remove %s\n' "$root"
  printf 'would free about %s MB\n' "$((size_kb / 1024))"
else
  git -C "$main" worktree remove "$root"
  printf 'worktree removed: %s; freed about %s MB\n' "$root" "$((size_kb / 1024))"
fi
