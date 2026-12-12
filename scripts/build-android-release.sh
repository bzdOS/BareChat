#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Builds the Android release artefacts: per-ABI split APKs (and, with
# --with-aab, an app bundle for the final release),
# checks them against Google Play's 16 KB page-size rule, and delivers them to
# the artifact store as android-release-latest (plus the explicitly named
# candidate android-<sha>-release).
#
# Steps, in order:
#   pub get -> guard -> [--with-aab: flutter build appbundle --release ->
#   guard] -> flutter build apk --release --split-per-abi ->
#   check_16kb_alignment.py -> delivery with BASE.txt
#
# The guard is the webcrypto hook-cache repair described in
# build-android-capture-apk.sh; with --with-aab it runs again between the two
# builds because the first build can leave staging in the state it repairs.
# Without the flag only the split APKs are built (one flutter build).
#
# Each stage appends a line to the build journal (.buildlogs/android-stages.log,
# or BARECHAT_STAGE_LOG): stage=<name> started_at=<UTC> duration_s=<N>.
# scripts/android_incremental_check.sh turns three builds into a table.
#
# check_16kb_alignment.py exits 0 both for "all aligned" and for "SKIPPED,
# nothing measured". Only the first is a pass, so a SKIPPED verdict stops this
# recipe too.
#
# check_apk_core.py: every APK built here must contain lib/<abi>/libbarechat_core.so
# (always checked, also with BARECHAT_CORE_BUILD_FROM_SOURCE=1) and
# lib/<abi>/libapp.so, the Dart snapshot of the release build; an APK without
# either stops the recipe with exit 6 before delivery. A release APK without the
# snapshot starts and dies at once ("VM snapshot invalid"): Flutter deletes the
# snapshot of a build that follows a build of the same tree under another path
# spelling, which drop_flutter_build_markers (scripts/lib/android_build_common.sh)
# prevents before every flutter build here.
#
# Signing: with android/key.properties present the build is signed with the
# release key, without it the build falls back to the DEBUG key. BASE.txt says
# which. The key material itself is never read or printed here.
#
# Usage:
#   scripts/build-android-release.sh [--with-aab]
#
# Environment: BARECHAT_ANDROID_TARGET_PLATFORMS (flutter --target-platform list,
# default android-arm,android-arm64,android-x64), and as build-android-capture-apk.sh (FLUTTER_ROOT, ANDROID_HOME,
# BARECHAT_BUNDLE_STORE, BARECHAT_CANDIDATE_SHA, BARECHAT_BUNDLE_REMOTE,
# BARECHAT_MIN_FREE_GB, BARECHAT_ALLOW_WORKTREE_BUILD, BARECHAT_BUILD_ID).

set -euo pipefail

LOG_TAG=release
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
# shellcheck source=lib/android_build_common.sh
. "$repo_root/scripts/lib/android_build_common.sh"

with_aab=0
for arg in "$@"; do
  case "$arg" in
    --with-aab) with_aab=1 ;;
    *) log "unknown argument: $arg (only --with-aab is accepted)"; exit 2 ;;
  esac
done

refuse_task_worktree
check_free_space

: "${FLUTTER_ROOT:?FLUTTER_ROOT is not set — point it at the Flutter SDK bin directory}"
export PATH="$FLUTTER_ROOT:$PATH"
: "${ANDROID_HOME:?ANDROID_HOME is not set — point it at an SDK with an ndk/ directory}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PUB_CACHE="${PUB_CACHE:-${HOME}/.pub-cache}"
: "${BARECHAT_BUILD_ID:=$(git rev-parse --short HEAD)}"
export BARECHAT_BUILD_ID

stage_run pub_get flutter pub get >/dev/null
prepare_core() {
  prune_build_targets
  repaired="$(guard_hook_install_dirs)"
  log "guard: ${repaired:-0} stale target(s) invalidated before ${1:-the build}"
  dropped="$(drop_flutter_build_markers)"
  log "guard: ${dropped:-0} Flutter build-id marker(s) dropped before ${1:-the build}"
}
stage_run core_prepare prepare_core

cmd_bundle="not built (pass --with-aab for the app bundle)"
if [ "$with_aab" = 1 ]; then
  cmd_bundle="flutter build appbundle --release --dart-define=BARECHAT_BUILD_ID=$BARECHAT_BUILD_ID"
  log "building: $cmd_bundle"
  stage_run appbundle heavy $cmd_bundle
  stage_run core_prepare prepare_core "the split APKs"
fi
# The ABIs built: all three unless BARECHAT_ANDROID_TARGET_PLATFORMS narrows them
# (the master autobuild builds only the stand's android-x64; release and tag
# builds leave it unset and get all three).
target_platforms="${BARECHAT_ANDROID_TARGET_PLATFORMS:-android-arm,android-arm64,android-x64}"
case "$target_platforms" in
  *[!a-z0-9,-]*|"") log "bad BARECHAT_ANDROID_TARGET_PLATFORMS: $target_platforms"; exit 2 ;;
esac
cmd_apk="flutter build apk --release --split-per-abi --target-platform $target_platforms --dart-define=BARECHAT_BUILD_ID=$BARECHAT_BUILD_ID"
# The APKs this build produces, by the names flutter gives them. Everything in
# flutter-apk/ that is a release APK is removed first: an APK left by an earlier
# build (typically an ABI this build does not make) is not output of this build,
# and the 16 KB check would otherwise judge it, find it older than pubspec.lock
# (which flutter rewrites at build start) and answer SKIPPED.
produced_apks=()
IFS=, read -r -a platform_list <<< "$target_platforms"
for platform in "${platform_list[@]}"; do
  case "$platform" in
    android-arm) produced_apks+=(build/app/outputs/flutter-apk/app-armeabi-v7a-release.apk) ;;
    android-arm64) produced_apks+=(build/app/outputs/flutter-apk/app-arm64-v8a-release.apk) ;;
    android-x64) produced_apks+=(build/app/outputs/flutter-apk/app-x86_64-release.apk) ;;
    android-x86) produced_apks+=(build/app/outputs/flutter-apk/app-x86-release.apk) ;;
    *) log "unknown target platform in BARECHAT_ANDROID_TARGET_PLATFORMS: $platform"; exit 2 ;;
  esac
done
remove_old_release_apks() {
  local f
  shopt -s nullglob
  for f in build/app/outputs/flutter-apk/*-release.apk; do
    log "removing release APK left by an earlier build: $f"
    rm -f "${f:?}"
  done
  shopt -u nullglob
}
remove_old_release_apks
log "building: $cmd_apk"
stage_run apk_split_per_abi heavy $cmd_apk
prune_duplicate_apks

check_16kb() {
  log "checking 16 KB alignment"
  check_out="$(mktemp)"
  # Judge exactly what this build produced, never whatever else is in build/.
  check_files=("${produced_apks[@]}")
  if [ "$with_aab" = 1 ]; then
    check_files+=(build/app/outputs/bundle/release/app-release.aab)
  fi
  if ! python3 scripts/check_16kb_alignment.py "${check_files[@]}" >"$check_out" 2>&1; then
    cat "$check_out" >&2
    rm -f "${check_out:?}"
    log "16 KB alignment check FAILED"
    return 5
  fi
  cat "$check_out" >&2
  if grep -q 'SKIPPED' "$check_out"; then
    rm -f "${check_out:?}"
    log "16 KB alignment check SKIPPED: nothing was measured, which is not a pass"
    return 5
  fi
  rm -f "${check_out:?}"
}
stage_run check_16kb check_16kb || exit 5

check_apk_core() {
  log "checking that every APK carries libbarechat_core.so and libapp.so"
  if ! python3 scripts/check_apk_core.py "${produced_apks[@]}" >&2; then
    log "APK core check FAILED: an APK above lacks lib/<abi>/libbarechat_core.so or lib/<abi>/libapp.so (the MISSING line names it); the first starts with 'libbarechat_core.so not available', the second dies at start with 'VM snapshot invalid', and neither is ever delivered"
    return 6
  fi
}
stage_run check_apk_core check_apk_core || exit 6

deliver_release() {
  local sha short stage f signing
  sha="$(git rev-parse HEAD)"
  short="$(git rev-parse --short HEAD)"
  if [ -z "${BARECHAT_BUNDLE_STORE:-}" ]; then
    deliver_to_store android-release-latest "android-${BARECHAT_CANDIDATE_SHA:-none}-release" /nonexistent
    return 1
  fi
  if [ -f android/key.properties ]; then
    signing="release key (android/key.properties present)"
  else
    signing="DEBUG key (no android/key.properties) - not publishable"
  fi
  stage="$(mktemp -d)"
  shopt -s nullglob
  for f in build/app/outputs/bundle/release/*.aab build/app/outputs/flutter-apk/*-release.apk; do
    # a bundle left from an earlier --with-aab run is not part of this build
    case "$f" in *.aab) [ "$with_aab" = 1 ] || continue ;; esac
    cp "$f" "$stage/"
  done
  shopt -u nullglob
  {
    printf 'barechat android release bundle\ncommit: %s\nshort: %s\nbuilt: %s\n' \
      "$sha" "$short" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'build: %s\nbuild: %s\ncheck: python3 scripts/check_16kb_alignment.py (rc=0)\n' \
      "$cmd_bundle" "$cmd_apk"
    printf 'signing: %s\nbuild_result: RC=0\n' "$signing"
    for f in "$stage"/*; do
      if [ "$(basename "$f")" = BASE.txt ]; then continue; fi
      printf 'artifact: %s bytes=%s sha256=%s\n' "$(basename "$f")" \
        "$(stat -c%s "$f")" "$(sha256sum "$f" | cut -d' ' -f1)"
    done
  } > "$stage/BASE.txt"
  deliver_to_store android-release-latest "android-${BARECHAT_CANDIDATE_SHA:-none}-release" "$stage"
  rm -rf "${stage:?}"
}
stage_run deliver deliver_release
log "release build done"
