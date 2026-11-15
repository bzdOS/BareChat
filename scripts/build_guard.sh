#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Shared guards for build recipes. Source it, do not execute it:
#
#   . "$(dirname "$0")/../../scripts/build_guard.sh"
#
# Functions (each prints a plain message on stderr and returns non-zero on refusal):
#
#   bg_require_free_space <dir> [min_gb]
#       Refuse when the filesystem holding <dir> has fewer free GB than the
#       threshold: argument, else $BARECHAT_MIN_FREE_GB, else 25.
#       Tests replace the measurement with $BG_DF_OVERRIDE_GB (free GB, integer).
#   bg_require_build_tree <repo_root>
#       Refuse unless <repo_root>/.barechat-build-tree exists (the platform build
#       tree). BARECHAT_ALLOW_TASK_TREE_BUILD=1 is an explicit bypass with a warning.
#   bg_prune_store <store_dir> <keep_name...>
#       Keep only the named entries and `latest`. Only directories that look like
#       a bundle of this recipe are removed: they hold the file $BG_BUNDLE_MARKER
#       (default BASE.txt) whose first line equals $BG_BUNDLE_HEADER (default: the
#       Linux bundle provenance header). Everything else is left and reported.
#       The name kept alongside is $BG_LATEST_NAME (default latest).
#       Self-contained on purpose: `declare -f bg_prune_store` is shipped over ssh.
#   bg_set_latest <store_dir> <name>
#       Atomically point <store_dir>/$BG_LATEST_NAME (default latest) at <name> (relative symlink). Also
#       self-contained.

BG_DEFAULT_MIN_FREE_GB=25
BG_LINUX_BUNDLE_HEADER='# BareChat Linux bundle — provenance'

bg_require_free_space() {
  local dir="${1:-}" min="${2:-${BARECHAT_MIN_FREE_GB:-$BG_DEFAULT_MIN_FREE_GB}}"
  [ -n "$dir" ] || { printf 'bg_require_free_space: пустой каталог\n' >&2; return 2; }
  case "$min" in ''|*[!0-9]*) printf 'bg_require_free_space: порог должен быть целым числом ГБ, получено "%s"\n' "$min" >&2; return 2;; esac
  local probe="$dir"
  while [ ! -e "$probe" ] && [ "$probe" != / ] && [ "$probe" != . ]; do probe="$(dirname -- "$probe")"; done
  local line mount free
  line="$(df -Pk -- "$probe" | awk 'NR==2 {print $4 " " $6}')" || true
  [ -n "$line" ] || { printf 'bg_require_free_space: df не смог измерить %s\n' "$probe" >&2; return 2; }
  mount="${line#* }"
  free=$(( ${line%% *} / 1024 / 1024 ))
  [ -z "${BG_DF_OVERRIDE_GB:-}" ] || free="$BG_DF_OVERRIDE_GB"
  if [ "$free" -lt "$min" ]; then
    printf 'свободно %s ГБ < порог %s ГБ на %s; освободите место или задайте BARECHAT_MIN_FREE_GB\n' \
      "$free" "$min" "$mount" >&2
    return 1
  fi
  printf 'свободно %s ГБ (порог %s ГБ) на %s\n' "$free" "$min" "$mount"
}

bg_require_build_tree() {
  local root="${1:-}"
  [ -n "$root" ] || { printf 'bg_require_build_tree: пустой корень\n' >&2; return 2; }
  if [ -f "$root/.barechat-build-tree" ]; then return 0; fi
  if [ "${BARECHAT_ALLOW_TASK_TREE_BUILD:-}" = 1 ]; then
    printf 'ВНИМАНИЕ: сборка в дереве без маркера .barechat-build-tree (%s) разрешена через BARECHAT_ALLOW_TASK_TREE_BUILD=1\n' "$root" >&2
    return 0
  fi
  printf 'Отказ: %s не является деревом сборки платформы (нет файла .barechat-build-tree).\n' "$root" >&2
  printf 'Это похоже на worktree задачи: собирать нужно в дереве сборки платформы, переключив его на нужный sha.\n' >&2
  printf 'Если это и есть дерево сборки, создайте маркер осознанно: touch %s/.barechat-build-tree\n' "$root" >&2
  printf 'Разовое исключение: BARECHAT_ALLOW_TASK_TREE_BUILD=1\n' >&2
  return 1
}

bg_prune_store() {
  local store="${1:-}" marker="${BG_BUNDLE_MARKER:-BASE.txt}" latest="${BG_LATEST_NAME:-latest}"
  local header="${BG_BUNDLE_HEADER:-# BareChat Linux bundle — provenance}"
  [ -n "$store" ] || { printf 'bg_prune_store: пустой каталог хранилища\n' >&2; return 2; }
  [ -d "$store" ] || { printf 'bg_prune_store: нет каталога %s\n' "$store" >&2; return 2; }
  [ -n "$marker" ] && [ -n "$header" ] || { printf 'bg_prune_store: пустой признак бандла\n' >&2; return 2; }
  shift
  [ "$#" -ge 1 ] || { printf 'bg_prune_store: не заданы имена, которые нужно оставить\n' >&2; return 2; }
  local keep=() k
  for k in "$@"; do
    case "$k" in ''|.|..|*/*) printf 'bg_prune_store: недопустимое имя "%s"\n' "$k" >&2; return 2;; esac
    keep+=("$k")
  done
  local entry name kept first removed=0
  for entry in "$store"/* "$store"/.[!.]*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    name="${entry##*/}"
    [ "$name" = "$latest" ] && continue
    kept=
    for k in "${keep[@]}"; do [ "$k" = "$name" ] && kept=1; done
    if [ -n "$kept" ]; then printf 'оставлено: %s (нужен)\n' "$name"; continue; fi
    first=
    if [ -d "$entry" ] && [ ! -L "$entry" ] && [ -f "$entry/$marker" ]; then
      IFS= read -r first < "$entry/$marker" || true
    fi
    if [ -n "$first" ] && [ "$first" = "$header" ]; then
      rm -rf -- "${store:?}/${name:?}"
      printf 'удалено: %s\n' "$name"
      removed=$((removed + 1))
    else
      printf 'оставлено: не бандл: %s\n' "$name"
    fi
  done
  printf 'bg_prune_store: удалено бандлов: %d\n' "$removed"
}

bg_set_latest() {
  local store="${1:-}" name="${2:-}" latest="${BG_LATEST_NAME:-latest}"
  [ -n "$store" ] && [ -n "$name" ] && [ -n "$latest" ] || { printf 'bg_set_latest: пустой аргумент\n' >&2; return 2; }
  [ -d "${store:?}/${name:?}" ] || { printf 'bg_set_latest: нет %s/%s\n' "$store" "$name" >&2; return 2; }
  ln -sfn -- "$name" "$store/.latest.tmp.$$"
  mv -T -- "$store/.latest.tmp.$$" "$store/$latest"
}
