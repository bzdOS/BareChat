# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Shared steps of the Android build recipes (build-android-capture-apk.sh and
# build-android-release.sh). Sourced, never executed. The sourcing script must
# set `repo_root` (absolute path of the tree it builds in) and `LOG_TAG`, and
# have done `cd "$repo_root"` before calling anything here.
#
# What lives here, and why it is shared rather than copied:
#
#  * the hook-cache guard (see the long note in build-android-capture-apk.sh)
#  * dropping Flutter's build-id markers before a build (a build under another
#    spelling of the tree's path would delete its own outputs, see
#    drop_flutter_build_markers)
#  * refusing to build in a task worktree: every worktree that builds grows its
#    own build/ (tens of GB). One tree per platform builds, incrementally.
#  * a free-space check before the build starts
#  * pruning of build/ state the shipped variants do not need
#  * the artifact-store retention: only the *-latest bundles and an explicitly
#    named candidate stay; every other android-* directory is deleted.

log() { printf '%s [%s] %s\n' "$(date -u +%H:%M:%S)" "${LOG_TAG:-android-build}" "$*" >&2; }

hooks_root=".dart_tool/hooks_runner/shared/webcrypto/build"

# ---- stage journal ----------------------------------------------------------

# Every build stage appends one line to the tree's build journal (a path
# relative to the tree, overridable with BARECHAT_STAGE_LOG):
#   stage=<name> started_at=<UTC ISO 8601> duration_s=<whole seconds>
# The line is written whether the stage succeeded or failed, and the stage's
# exit status is passed through unchanged.
stage_log_file() { printf '%s' "${BARECHAT_STAGE_LOG:-.buildlogs/android-stages.log}"; }

# stage_run <name> <command...>
stage_run() {
  local name="${1:?}" t0 iso rc=0 f
  shift
  t0="$(date +%s)"
  iso="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  "$@" || rc=$?
  f="$(stage_log_file)"
  mkdir -p "$(dirname "$f")"
  printf 'stage=%s started_at=%s duration_s=%s\n' "$name" "$iso" "$(( $(date +%s) - t0 ))" >> "$f"
  return "$rc"
}
records_root=".dart_tool/hooks_runner/webcrypto"

# ---- hook-cache guard ------------------------------------------------------

# Deletes every hook-runner record of the webcrypto asset whose staged file no
# longer exists. Prints the number of records removed. A record that cannot be
# parsed is treated as dangling: the runner cannot trust it either.
sweep_hook_records() {
  python3 - "$records_root" <<'PY'
import json, os, shutil, sys
root = sys.argv[1]
removed = 0
if os.path.isdir(root):
    for name in sorted(os.listdir(root)):
        rec = os.path.join(root, name)
        out = os.path.join(rec, 'output.json')
        if not os.path.isfile(out):
            continue
        try:
            with open(out) as fh:
                data = json.load(fh)
            files = [a['encoding']['file'] for a in data.get('assets', [])
                     if isinstance(a, dict)
                     and isinstance(a.get('encoding'), dict)
                     and 'file' in a['encoding']]
            dangling = any(not os.path.exists(f) for f in files)
        except (OSError, ValueError, KeyError, TypeError):
            dangling = True
        if dangling:
            shutil.rmtree(rec)
            print('dropped hook record %s (its staged file is gone)' % rec,
                  file=sys.stderr)
            removed += 1
print(removed)
PY
}

# Prints why the CMake cache under <target dir> no longer matches its inputs,
# or nothing when it matches (or there is no cache to judge).
cmake_cache_problem() {
  local dir="${1%/}" cache home cdir
  cache="$dir/CMakeCache.txt"
  [ -f "$cache" ] || return 0
  home="$(sed -n 's/^CMAKE_HOME_DIRECTORY:[A-Z]*=//p' "$cache" | head -n 1)"
  cdir="$(sed -n 's/^CMAKE_CACHEFILE_DIR:[A-Z]*=//p' "$cache" | head -n 1)"
  if [ -n "$home" ] && [ ! -d "$home" ]; then
    printf 'its source directory %s is gone' "$home"
    return 0
  fi
  if [ -n "$cdir" ] && [ "$(cd "$dir" && pwd -P)" != "$(cd "$cdir" 2>/dev/null && pwd -P || printf '%s' "$cdir")" ]; then
    printf 'it was configured in %s, not here' "$cdir"
  fi
}

# Guards the staging directory of the webcrypto native asset. Prints the number
# of targets it had to invalidate, and logs each one.
guard_hook_install_dirs() {
  local repaired=0
  local target_dir install_dir reason
  shopt -s nullglob
  for target_dir in "$hooks_root"/*/; do
    install_dir="$target_dir/install"
    if [ ! -d "$install_dir" ]; then
      continue
    fi
    if [ ! -e "$install_dir/libwebcrypto.so" ]; then
      log "stale staging dir: $install_dir has no libwebcrypto.so — dropping $target_dir so the hook rebuilds it"
      rm -rf "${target_dir:?}"
      repaired=$((repaired + 1))
      continue
    fi
    # CMake refuses a cache whose source or build directory is not where it
    # was configured (pub cache moved, tree moved). That, and only that, is a
    # cache that disagrees with its inputs; a matching cache is kept.
    reason="$(cmake_cache_problem "$target_dir")"
    if [ -n "$reason" ]; then
      log "stale CMake cache in $target_dir: $reason — dropping it so the hook rebuilds it"
      rm -rf "${target_dir:?}"
      repaired=$((repaired + 1))
    fi
  done
  shopt -u nullglob
  # Whatever was removed above (or earlier, by a clean) must not leave records
  # behind that point into it.
  sweep_hook_records >/dev/null
  printf '%s' "$repaired"
}

# ---- Flutter build-id markers ----------------------------------------------

# Flutter keeps one marker per output directory:
# build/app/intermediates/flutter/<mode>/.last_build_id names the build
# configuration that wrote the directory last. When a build starts under a
# different id, Flutter deletes, at the end, every file that the LAST build
# listed in its outputs.json and the current build does not list. The two
# lists are compared as path STRINGS. The autobuild host reaches this tree
# under two spellings (a check tick builds through one path, a tag run through
# another: a bind mount, one directory with one device and inode), so a build
# that follows a build under the other spelling finds all of the last build's
# outputs "not listed" and deletes the files it has just written. 12.12 tag run
# of 29de3697: the arm64
# and x86_64 APKs left Gradle without lib/<abi>/libapp.so (the Dart snapshot)
# while the log said "Built ..."; the app died at start with "VM snapshot
# invalid and could not be inferred from settings" and the Android scenario
# failed at login, 2 of 68 steps. Without the marker Flutter treats the
# directory as clean and deletes nothing. What the marker protects (outputs of
# another ABI set lingering in the directory) does not matter here: every build
# is split per ABI and an ABI that is not built is not packed.
# Prints the number of markers it removed.
drop_flutter_build_markers() {
  local f n=0
  shopt -s nullglob
  for f in build/app/intermediates/flutter/*/.last_build_id; do
    rm -f "${f:?}"
    n=$((n + 1))
  done
  shopt -u nullglob
  printf '%s' "$n"
}

# ---- worktree refusal ------------------------------------------------------

# A linked worktree has a git dir different from the common one. Some hosts keep
# the platform build tree itself as a linked worktree, so the git layout alone
# cannot tell it from a task worktree: a tree is the build tree when it carries
# the marker file .barechat-build-tree (untracked, git-ignored). Decision order:
# explicit flag, marker, main (not linked) checkout, else refuse. Outside any git
# repository there is nothing to refuse.
refuse_task_worktree() {
  if [ "${BARECHAT_ALLOW_WORKTREE_BUILD:-}" = "1" ]; then
    log "BARECHAT_ALLOW_WORKTREE_BUILD=1: building in a task worktree on explicit request"
    return 0
  fi
  if [ -f "$repo_root/.barechat-build-tree" ]; then
    return 0
  fi
  local gd common
  gd="$(git rev-parse --git-dir 2>/dev/null)" || return 0
  common="$(git rev-parse --git-common-dir 2>/dev/null)" || return 0
  gd="$(cd "$gd" && pwd -P)"
  common="$(cd "$common" && pwd -P)"
  if [ "$gd" != "$common" ]; then
    log "REFUSING to build: собирать только в основном дереве платформы; здесь worktree задачи ($repo_root)."
    log "If this IS the platform build tree, mark it once: touch $repo_root/.barechat-build-tree"
    log "One-off exception: BARECHAT_ALLOW_WORKTREE_BUILD=1"
    exit 3
  fi
}

# ---- free space ------------------------------------------------------------

check_free_space() {
  local min_gb="${BARECHAT_MIN_FREE_GB:-25}"
  local avail_kb avail_gb
  avail_kb="$(df -P "$repo_root" | awk 'NR==2 {print $4}')"
  case "$avail_kb" in
    ''|*[!0-9]*) log "REFUSING to build: cannot read free space of $repo_root from df (got '$avail_kb')"; exit 4 ;;
  esac
  avail_gb=$((avail_kb / 1048576))
  if [ "$avail_kb" -lt $((min_gb * 1048576)) ]; then
    log "REFUSING to build: only ${avail_gb} GB free on the filesystem of $repo_root, need at least ${min_gb} GB (BARECHAT_MIN_FREE_GB)"
    exit 4
  fi
  log "free space: ${avail_gb} GB (threshold ${min_gb} GB)"
}

# ---- heavy steps -----------------------------------------------------------

# Runs a long, IO- and CPU-heavy command at the lowest priority so it cannot
# starve the rest of the host.
heavy() {
  if command -v ionice >/dev/null 2>&1; then
    nice -n 19 ionice -c3 "$@"
  else
    nice -n 19 "$@"
  fi
}

# ---- build/ pruning --------------------------------------------------------

release_targets="aarch64-linux-android armv7-linux-androideabi x86_64-linux-android"

du_kb() { du -sk "$1" 2>/dev/null | awk '{print $1}'; }

# Before a build: drop cargo target directories for ABIs outside the release
# set (a stale i686 build alone is several GB, and nothing ships it).
prune_build_targets() {
  local base="build/rust_builder/build" d name t keep freed_kb=0 n=0 sz
  [ -d "$base" ] || return 0
  shopt -s nullglob
  for d in "$base"/*-linux-android* "$base"/*-androideabi*; do
    [ -d "$d" ] || continue
    name="$(basename "$d")"
    keep=0
    for t in $release_targets; do
      if [ "$t" = "$name" ]; then keep=1; fi
    done
    if [ "$keep" = 1 ]; then continue; fi
    sz="$(du_kb "$d")"
    rm -rf "${d:?}"
    freed_kb=$((freed_kb + ${sz:-0}))
    n=$((n + 1))
    log "prune: removed non-release rust target $d (${sz:-0} KB)"
  done
  shopt -u nullglob
  log "prune: $n non-release rust target dir(s) removed, $((freed_kb / 1024)) MB freed"
}

# After a build: gradle's apk/<variant>/*.apk is the original that flutter copies
# to flutter-apk/ under the same name. Once the copy exists the original is a
# duplicate (hundreds of MB per ABI); delete it. Outputs of the OTHER variant
# are deliberately left alone: from here we cannot prove they were delivered, and
# the bulk of build/ is intermediates that the next incremental build of either
# variant reuses.
prune_duplicate_apks() {
  local dir f name freed_kb=0 n=0 sz
  shopt -s nullglob
  for dir in build/app/outputs/apk/*/; do
    for f in "$dir"*.apk; do
      name="$(basename "$f")"
      [ -f "build/app/outputs/flutter-apk/$name" ] || continue
      sz="$(du_kb "$f")"
      rm -f "${f:?}"
      freed_kb=$((freed_kb + ${sz:-0}))
      n=$((n + 1))
      log "prune: removed duplicate $f (the copy in flutter-apk/ stays)"
    done
  done
  shopt -u nullglob
  log "prune: $n duplicate apk(s) removed, $((freed_kb / 1024)) MB freed"
}

# ---- artifact store --------------------------------------------------------

# Names the retention keeps, one per line: both recipes share one store, so each
# must keep the other's latest and the candidate of both kinds.
store_keep_names() {
  printf '%s\n' android-latest android-release-latest
  if [ -n "${BARECHAT_CANDIDATE_SHA:-}" ]; then
    printf '%s\n' "android-${BARECHAT_CANDIDATE_SHA}" "android-${BARECHAT_CANDIDATE_SHA}-release"
  fi
  # A recipe may name one more directory it delivers (the capture recipe's
  # android-<sha>-capture); unset for the release recipe.
  if [ -n "${STORE_EXTRA_KEEP:-}" ]; then printf '%s\n' "$STORE_EXTRA_KEEP"; fi
}

# require_bundle_store: refuse before a long build when there is nowhere to
# deliver it. No default path is assumed.
require_bundle_store() {
  if [ -z "${BARECHAT_BUNDLE_STORE:-}" ]; then
    log "REFUSING to build: BARECHAT_BUNDLE_STORE is not set, so the finished build would be delivered nowhere."
    log "Set it to the artifact store directory, e.g. BARECHAT_BUNDLE_STORE=<directory> bash $0"
    exit 2
  fi
}

# The membership test reads a here-string, not a pipe: under pipefail
# `printf ... | grep -q` fails when grep exits on the first match and printf
# gets SIGPIPE, and a kept entry (android-latest) was deleted as stale.
# Deletes every android-* entry in the store that is not kept. Entries whose
# name does not start with android- are never looked at.
prune_store() {
  local store="${1:?}" keep entry name n=0
  keep="$(store_keep_names)"
  shopt -s nullglob
  for entry in "$store"/android-*; do
    name="$(basename "$entry")"
    if grep -qxF -- "$name" <<<"$keep"; then
      continue
    fi
    log "store: deleting $entry"
    rm -rf -- "${entry:?}"
    n=$((n + 1))
  done
  shopt -u nullglob
  log "store: $n stale android-* entries deleted; kept: $(printf '%s ' $keep)"
}

# Same rule on the remote, using only rsync: the remote's android-* names are
# listed (--list-only) and each stale one is removed by syncing an empty source
# with a filter that matches that one name and nothing else (--delete removes
# what the sender lacks, here the whole entry). Needs no shell on the remote.
prune_remote() {
  local remote="${1:?}" keep names name empty rc=0
  keep="$(store_keep_names)"
  names="$(rsync --list-only "$remote/" 2>/dev/null | awk '{print $NF}' | grep -E '^android-[A-Za-z0-9._-]+$' || true)"
  empty="$(mktemp -d)"
  for name in $names; do
    if grep -qxF -- "$name" <<<"$keep"; then
      continue
    fi
    log "remote: deleting $remote/$name"
    rsync -r --delete --include="/$name" --include="/$name/***" --exclude='*' "$empty/" "$remote/" || rc=1
  done
  rm -rf "${empty:?}"
  if [ "$rc" != 0 ]; then log "remote: some stale entries could not be deleted (see above)"; fi
}

# deliver_to_store <latest-name> <candidate-name> <staging-dir>
# <staging-dir> already holds the finished bundle plus BASE.txt. It becomes
# <store>/<latest-name> (replacing the previous one). The candidate directory is
# a hardlink copy (same bytes on disk), made only when the explicitly named
# candidate is this very build; an existing candidate of another build is kept.
deliver_to_store() {
  local latest="${1:?}" cand="${2:?}" staged="${3:?}" store="${BARECHAT_BUNDLE_STORE:-}"
  if [ -z "$store" ]; then
    log "deliver: FAILED - BARECHAT_BUNDLE_STORE is not set, so the finished build would be delivered nowhere; set it to the artifact store directory"
    exit 2
  fi
  mkdir -p "$store"
  rm -rf "${store:?}/.${latest}.new"
  cp -a "$staged" "$store/.${latest}.new"
  rm -rf "${store:?}/${latest:?}"
  mv "$store/.${latest}.new" "$store/$latest"
  log "delivered -> $store/$latest"
  if [ -z "${BARECHAT_CANDIDATE_SHA:-}" ]; then
    log "deliver: BARECHAT_CANDIDATE_SHA not set -- no candidate directory is kept, only $latest"
  elif [ "${BARECHAT_CANDIDATE_SHA}" = "$(git rev-parse --short HEAD)" ]; then
    rm -rf "${store:?}/${cand:?}"
    cp -al "$store/$latest" "$store/$cand" 2>/dev/null || cp -a "$store/$latest" "$store/$cand"
    log "deliver: candidate $cand kept (hardlinked to $latest)"
  else
    log "deliver: candidate ${BARECHAT_CANDIDATE_SHA} is not this build ($(git rev-parse --short HEAD)); $cand is left as it is"
  fi
  if [ -n "${STORE_EXTRA_KEEP:-}" ]; then
    rm -rf "${store:?}/${STORE_EXTRA_KEEP:?}"
    cp -al "$store/$latest" "$store/$STORE_EXTRA_KEEP" 2>/dev/null || cp -a "$store/$latest" "$store/$STORE_EXTRA_KEEP"
    log "deliver: $STORE_EXTRA_KEEP kept (hardlinked to $latest)"
  fi
  prune_store "$store"
  local remote="${BARECHAT_BUNDLE_REMOTE:-}"
  if [ -n "$remote" ]; then
    rsync -a --delete "$store/$latest/" "$remote/$latest/"
    log "delivered -> $remote/$latest"
    if [ -n "${BARECHAT_CANDIDATE_SHA:-}" ] && [ -d "$store/$cand" ]; then
      rsync -a --delete "$store/$cand/" "$remote/$cand/"
    fi
    if [ -n "${STORE_EXTRA_KEEP:-}" ]; then
      rsync -a --delete "$store/$STORE_EXTRA_KEEP/" "$remote/$STORE_EXTRA_KEEP/"
    fi
    prune_remote "$remote"
  fi
}
