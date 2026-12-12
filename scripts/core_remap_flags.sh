#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# The one place that decides which host paths a release build of the Rust core
# must not carry. Source it, then call `core_remap_apply <repo root>`: it appends
# three --remap-path-prefix pairs to CARGO_ENCODED_RUSTFLAGS (appended, never
# replaced; a plain RUSTFLAGS is folded in first, because cargo ignores RUSTFLAGS
# once the encoded variable is set):
#   $CARGO_HOME (default $HOME/.cargo)  ->  /cargo
#   `rustc --print sysroot`             ->  /rustc
#   the repository / work tree root     ->  /barechat
# Panic locations, file!() and debug info then name /cargo/registry/..., not the
# machine. The flags depend only on those three paths, so repeat builds in one
# place keep one cargo cache. A path spelled two ways (symlink, /var vs
# /private/var) is mapped under both spellings. Calling it twice adds nothing.
# The Dart twin for cargokit is native/cargokit/build_tool/lib/src/remap_flags.dart.
#
# core_remap_flags <repo root>   prints the flags, one per line (for tests).
# core_remap_apply <repo root>   exports CARGO_ENCODED_RUSTFLAGS.

# purpose: print the distinct spellings (logical, physical) of a directory.
_core_remap_spellings() {
  local p="$1" phys
  [ -n "$p" ] || return 0
  printf '%s\n' "${p%/}"
  phys="$(cd "$p" 2>/dev/null && pwd -P)" || return 0
  [ "$phys" = "${p%/}" ] || printf '%s\n' "$phys"
}

core_remap_flags() {
  local root="$1" ch sysroot p
  [ -n "$root" ] || { echo "core_remap_flags: repo root missing" >&2; return 1; }
  ch="${CARGO_HOME:-${HOME:?HOME unset and CARGO_HOME unset}/.cargo}"
  sysroot="$(rustc --print sysroot)" || { echo "core_remap_flags: rustc --print sysroot failed" >&2; return 1; }
  [ -n "$sysroot" ] || { echo "core_remap_flags: empty sysroot" >&2; return 1; }
  while IFS= read -r p; do printf -- '--remap-path-prefix=%s=/cargo\n' "$p"; done < <(_core_remap_spellings "$ch")
  while IFS= read -r p; do printf -- '--remap-path-prefix=%s=/rustc\n' "$p"; done < <(_core_remap_spellings "$sysroot")
  while IFS= read -r p; do printf -- '--remap-path-prefix=%s=/barechat\n' "$p"; done < <(_core_remap_spellings "$root")
}

core_remap_apply() {
  local flags f rf="${CARGO_ENCODED_RUSTFLAGS:-}" w
  flags="$(core_remap_flags "$1")" || return 1
  if [ -z "$rf" ] && [ -n "${RUSTFLAGS:-}" ]; then
    for w in $RUSTFLAGS; do rf="${rf:+$rf$'\x1f'}$w"; done
  fi
  while IFS= read -r f; do
    case $'\x1f'"$rf"$'\x1f' in *$'\x1f'"$f"$'\x1f'*) continue;; esac
    rf="${rf:+$rf$'\x1f'}$f"
  done <<< "$flags"
  export CARGO_ENCODED_RUSTFLAGS="$rf"
}
