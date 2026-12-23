# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# shellcheck shell=bash
# START_CORE_SHARED_TREE
# purpose: Make one cargo target dir safe to share between work trees of the check profiles.
# intent: Members of the core workspace (barechat_core, vendor/matrix-hs) get the same unit
#   directory in every tree and cargo compares their sources by mtime only: a tree checked out
#   before another tree's build finished would be taken as already built, and a broken branch
#   would pass. When the dir was last used by another tree, their fingerprints are dropped;
#   registry units stay, their sources are the same in every tree.
# context: `core_shared_tree <cargo dir> <profile> <repo root>`, right before cargo, in the shell
#   that runs cargo: the lock is held until that shell exits.
# END_CORE_SHARED_TREE
core_shared_tree() {
  local dir="$1" profile="$2" root="$3" name fp
  mkdir -p "$dir" || return 1
  exec {CORE_TREE_FD}>"$dir/.tree.lock" || return 1
  flock "$CORE_TREE_FD" || return 1
  [ "$(cat "$dir/.tree-$profile" 2>/dev/null)" != "$root" ] || return 0
  while IFS= read -r name; do
    for fp in "$dir/$profile/.fingerprint/$name"-* "$dir"/*/"$profile/.fingerprint/$name"-*; do
      # exactly <name>-<16 hex>: "hub" must not take "hub-rooms" with it
      [[ "${fp##*/}" =~ ^"$name"-[0-9a-f]{16}$ ]] && rm -rf -- "$fp"
    done
  done < <(find "$root/native/barechat_core" -name target -prune -o -name Cargo.toml -type f -print0 \
             | xargs -0 -r sed -n '/^\[package\]/,/^name[[:space:]]*=/s/^name[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p')
  printf '%s\n' "$root" > "$dir/.tree-$profile"
}
