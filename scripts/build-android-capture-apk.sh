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
#   BARECHAT_BUNDLE_STORE   artifact store (required, no default; the build is
#                      refused before it starts without it). Delivery adds
#                      android-<short sha>-capture; after delivery only
#                      android-latest, android-release-latest, that directory
#                      and the candidate stay in it
#   BARECHAT_CANDIDATE_SHA  short sha of the candidate to keep as
#                      android-<sha> (and android-<sha>-release); unset means
#                      no candidate is kept
#   BARECHAT_BUNDLE_REMOTE  rsync target receiving the same layout
#   BARECHAT_MIN_FREE_GB    minimum free space before building (default 25)
#   BARECHAT_ALLOW_WORKTREE_BUILD=1  allow building in a linked task worktree
#                      (refused by default; --guard-only is always allowed)
#
# The shared steps live in scripts/lib/android_build_common.sh.

set -euo pipefail

LOG_TAG=capture-apk
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
# shellcheck source=lib/android_build_common.sh
. "$repo_root/scripts/lib/android_build_common.sh"

if [ "${1:-}" = "--guard-only" ]; then
  repaired="$(guard_hook_install_dirs)"
  log "guard-only: invalidated ${repaired:-0} target(s)"
  exit 0
fi

refuse_task_worktree
require_bundle_store
check_free_space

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
stage_run pub_get flutter pub get >/dev/null
# No unconditional deletion of the hook cache: the guard below drops exactly
# the targets whose staging or CMake cache no longer matches its inputs.
sweep_hook_records >/dev/null
# Stamp the APK with the base commit unless the caller overrides it, so
# ui_snapshot.py / devctl build-id can tie a capture to a specific build.
: "${BARECHAT_BUILD_ID:=$(git rev-parse --short HEAD)}"
export BARECHAT_BUILD_ID

prepare_core() {
  prune_build_targets
  repaired="$(guard_hook_install_dirs)"
  log "guard: ${repaired:-0} stale target(s) invalidated before the build"
  dropped="$(drop_flutter_build_markers)"
  log "guard: ${dropped:-0} Flutter build-id marker(s) dropped before the build"
}
stage_run core_prepare prepare_core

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

cmd_build="flutter build apk --debug -Pbarechat.screenCapture=true -Pbarechat.devOverlay=false --dart-define=BARECHAT_BUILD_ID=$BARECHAT_BUILD_ID"
# shellcheck disable=SC2086
stage_run apk_debug_capture heavy $cmd_build
log "build finished"
prune_duplicate_apks

# Deliver the bundle to the artifact store (and, if configured, the remote):
# android-latest plus the explicitly named candidate; everything else goes.
deliver_android() {
  local apk="build/app/outputs/flutter-apk/app-debug.apk"
  local sha short stage
  sha="$(git rev-parse HEAD)"
  short="$(git rev-parse --short HEAD)"
  stage="$(mktemp -d)"
  cp "$apk" "$stage/app-debug.apk"
  printf 'barechat android capture bundle\nkind: debug build, FLAG_SECURE removed, for screenshots only\ncommit: %s\nshort: %s\nbuilt: %s\nbuild: %s\nbuild_result: RC=0\nartifact: app-debug.apk\nbytes: %s\nsha256: %s\n' \
    "$sha" "$short" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$cmd_build" \
    "$(stat -c%s "$stage/app-debug.apk")" \
    "$(sha256sum "$stage/app-debug.apk" | cut -d' ' -f1)" \
    > "$stage/BASE.txt"
  STORE_EXTRA_KEEP="android-${short}-capture"
  deliver_to_store android-latest "android-${BARECHAT_CANDIDATE_SHA:-none}" "$stage"
  rm -rf "${stage:?}"
}
stage_run deliver deliver_android
