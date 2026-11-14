#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Builds the capture APK used by the UX audit: a debug build compiled with
# -Pbarechat.screenCapture=true so MainActivity drops Android's FLAG_SECURE and
# the app can be photographed. Everything else about the build is ordinary.
#
# WHY THE GUARD BELOW EXISTS
#
# The webcrypto build hook stages its native asset through a per-target cache
# under .dart_tool/hooks_runner/shared/webcrypto/build/<target>/install/. Twice
# on this host a build failed with "Target install_code_assets failed" and the
# cause was the same: an `install/` directory that existed but held no
# libwebcrypto.so. That is a vanished artefact, not a build error - the input
# library is built and the staging step that should have copied it left an
# empty directory behind. It happens when the tree is cleaned, or when a build
# is interrupted part-way through the native step, so it is reproducible from
# ordinary life rather than from a broken checkout.
#
# Left alone, the next build inherits the empty directory and fails the same
# way every time - and the failure names a missing asset rather than a missing
# copy, so it reads like a dependency problem and sends you looking in the
# wrong place. So before building, every install directory is checked for the
# library it is supposed to contain; one that is empty or missing it is deleted
# together with the target directory around it, which is what makes the hook
# rebuild instead of trusting the cache.
#
# The staging directory is only half of the state, though. The hook runner
# also keeps a record of each finished asset build in
# .dart_tool/hooks_runner/webcrypto/<hash>/output.json, whose
# assets[].encoding.file is the absolute path of the staged library. Deleting
# the staging directory alone leaves records that point at a file that no
# longer exists, and the next build of the same mode trusts the record and
# fails with "Target install_code_assets failed ... libwebcrypto.so ... No such
# file". So every deletion of staging is followed by a sweep of the records:
# any record naming a file that does not exist is deleted (the record's whole
# <hash> directory), and one whose file exists is left alone.
#
# This is deliberately NOT a timeout or a retry. A retry would still fail
# against a poisoned cache, and a timeout would hide the same state on a slow
# machine instead of repairing it.
#
# --guard-only runs the guard and nothing else: no `flutter pub get`, no
# unconditional deletion, and it needs neither FLUTTER_ROOT nor ANDROID_HOME.
# A healthy staging directory with a matching record is left untouched.
#
# Usage:
#   scripts/build-android-capture-apk.sh              build (guard runs first)
#   scripts/build-android-capture-apk.sh --guard-only run the guard and exit
#
# Environment:
#   FLUTTER_ROOT       the Flutter SDK's bin directory (required, no default:
#                      a machine-specific path does not belong in this repo)
#   ANDROID_HOME       Android SDK root; must contain an ndk/ directory

set -euo pipefail

# Progress goes to stderr on purpose: the guard prints its verdict on stdout so
# it can be captured in a variable without the log lines riding along.
log() { printf '%s [capture-apk] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

hooks_root=".dart_tool/hooks_runner/shared/webcrypto/build"
records_root=".dart_tool/hooks_runner/webcrypto"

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

# Guards the staging directory of the webcrypto native asset. Returns the
# number of targets it had to invalidate, and prints each one, so a build log
# says why it rebuilt rather than silently doing extra work.
guard_hook_install_dirs() {
  local repaired=0
  local target_dir install_dir
  shopt -s nullglob
  for target_dir in "$hooks_root"/*/; do
    install_dir="$target_dir/install"
    if [ ! -d "$install_dir" ]; then
      continue
    fi
    if [ -e "$install_dir/libwebcrypto.so" ]; then
      continue
    fi
    log "stale staging dir: $install_dir has no libwebcrypto.so — dropping $target_dir so the hook rebuilds it"
    rm -rf "$target_dir"
    repaired=$((repaired + 1))
  done
  shopt -u nullglob
  # Whatever was removed above (or earlier, by a clean) must not leave records
  # behind that point into it.
  sweep_hook_records >/dev/null
  printf '%s' "$repaired"
}

if [ "${1:-}" = "--guard-only" ]; then
  repaired="$(guard_hook_install_dirs)"
  log "guard-only: invalidated ${repaired:-0} target(s)"
  exit 0
fi

: "${FLUTTER_ROOT:?FLUTTER_ROOT is not set — point it at the Flutter SDK bin directory}"
export PATH="$FLUTTER_ROOT:$PATH"
: "${ANDROID_HOME:?ANDROID_HOME is not set — point it at an SDK with an ndk/ directory}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
# webcrypto native assets are built with CMake, whose cache keys on the source
# path. The host keeps the pub cache under ${HOME}/.pub-cache, so pin it
# here to keep the recipe reproducible without a manual env.
export PUB_CACHE="${PUB_CACHE:-${HOME}/.pub-cache}"
# Regenerate package_config so webcrypto resolves under PUB_CACHE, then drop
# any stale CMake build cache that disagrees with it.
flutter pub get >/dev/null
rm -rf "$hooks_root"
sweep_hook_records >/dev/null
# Stamp the APK with the base commit unless the caller overrides it, so
# ui_snapshot.py / devctl build-id can tie a capture to a specific build.
: "${BARECHAT_BUILD_ID:=$(git rev-parse --short HEAD)}"
export BARECHAT_BUILD_ID

repaired="$(guard_hook_install_dirs)"
log "guard: ${repaired:-0} stale target(s) invalidated before the build"

# The build takes tens of minutes and is silent for long stretches of it, which
# reads from the outside like a hang. Echo a heartbeat so progress is visible
# in a tail of this log, and keep the build's own output going to the same file.
log "building capture APK (this takes tens of minutes; heartbeat below)"
(
  while true; do
    sleep 60
    log "still building…"
  done
) &
heartbeat_pid=$!
trap 'kill "$heartbeat_pid" 2>/dev/null || true' EXIT

flutter build apk --debug -Pbarechat.screenCapture=true -Pbarechat.devOverlay=false --dart-define=BARECHAT_BUILD_ID="$BARECHAT_BUILD_ID"
log "build finished"

# Deliver the bundle to the artifact store and (if configured) to the remote.
# Mirrors the `deliver` step in tool/linux/build.sh so android bundles land on
# the remote target the same way linux bundles do.
deliver_android() {
  local apk="build/app/outputs/flutter-apk/app-debug.apk"
  local sha short
  sha="$(git rev-parse HEAD)"
  short="$(git rev-parse --short HEAD)"
  local store="${BARECHAT_BUNDLE_STORE:-}"
  if [ -z "$store" ]; then
    log "deliver: BARECHAT_BUNDLE_STORE not set -- skipping the artifact-store delivery (set it to deliver every build)"
    return 0
  fi
  local dest="$store/android-$short"
  mkdir -p "$dest"
  cp "$apk" "$dest/app-debug.apk"
  printf 'barechat android capture bundle\ncommit: %s\nshort: %s\nbuilt: %s\nbuild: bash scripts/build-android-capture-apk.sh\nbuild_result: RC=0\nartifact: app-debug.apk\nbytes: %s\nsha256: %s\n' \
    "$sha" "$short" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "$(stat -c%s "$dest/app-debug.apk")" \
    "$(sha256sum "$dest/app-debug.apk" | cut -d' ' -f1)" \
    > "$dest/BASE.txt"
  log "delivered $apk -> $dest"
  local remote="${BARECHAT_BUNDLE_REMOTE:-}"
  if [ -n "$remote" ]; then
    rsync -a --delete "$dest/" "$remote/android-$short/"
    log "delivered $dest -> $remote/android-$short"
  fi
}
deliver_android
