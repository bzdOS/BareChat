#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Builds the Android release artefacts: an app bundle and per-ABI split APKs,
# checks them against Google Play's 16 KB page-size rule, and delivers them to
# the artifact store as android-release-latest (plus the explicitly named
# candidate android-<sha>-release).
#
# Steps, in order:
#   guard -> flutter build appbundle --release -> guard ->
#   flutter build apk --release --split-per-abi -> check_16kb_alignment.py ->
#   delivery with BASE.txt
#
# The guard is the webcrypto hook-cache repair described in
# build-android-capture-apk.sh; it runs again between the two builds because
# the first build can leave staging in the state it repairs.
#
# check_16kb_alignment.py exits 0 both for "all aligned" and for "SKIPPED,
# nothing measured". Only the first is a pass, so a SKIPPED verdict stops this
# recipe too.
#
# Signing: with android/key.properties present the build is signed with the
# release key, without it the build falls back to the DEBUG key. BASE.txt says
# which. The key material itself is never read or printed here.
#
# Usage:
#   scripts/build-android-release.sh
#
# Environment: as build-android-capture-apk.sh (FLUTTER_ROOT, ANDROID_HOME,
# BARECHAT_BUNDLE_STORE, BARECHAT_CANDIDATE_SHA, BARECHAT_BUNDLE_REMOTE,
# BARECHAT_MIN_FREE_GB, BARECHAT_ALLOW_WORKTREE_BUILD, BARECHAT_BUILD_ID).

set -euo pipefail

LOG_TAG=release
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
# shellcheck source=lib/android_build_common.sh
. "$repo_root/scripts/lib/android_build_common.sh"

refuse_task_worktree
check_free_space

: "${FLUTTER_ROOT:?FLUTTER_ROOT is not set — point it at the Flutter SDK bin directory}"
export PATH="$FLUTTER_ROOT:$PATH"
: "${ANDROID_HOME:?ANDROID_HOME is not set — point it at an SDK with an ndk/ directory}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PUB_CACHE="${PUB_CACHE:-${HOME}/.pub-cache}"
: "${BARECHAT_BUILD_ID:=$(git rev-parse --short HEAD)}"
export BARECHAT_BUILD_ID

flutter pub get >/dev/null
prune_build_targets

repaired="$(guard_hook_install_dirs)"
log "guard: ${repaired:-0} stale target(s) invalidated before the bundle"
cmd_bundle="flutter build appbundle --release --dart-define=BARECHAT_BUILD_ID=$BARECHAT_BUILD_ID"
log "building: $cmd_bundle"
heavy $cmd_bundle

repaired="$(guard_hook_install_dirs)"
log "guard: ${repaired:-0} stale target(s) invalidated before the split APKs"
cmd_apk="flutter build apk --release --split-per-abi --dart-define=BARECHAT_BUILD_ID=$BARECHAT_BUILD_ID"
log "building: $cmd_apk"
heavy $cmd_apk
prune_duplicate_apks

log "checking 16 KB alignment"
check_out="$(mktemp)"
if ! python3 scripts/check_16kb_alignment.py >"$check_out" 2>&1; then
  cat "$check_out" >&2
  rm -f "${check_out:?}"
  log "16 KB alignment check FAILED"
  exit 5
fi
cat "$check_out" >&2
if grep -q 'SKIPPED' "$check_out"; then
  rm -f "${check_out:?}"
  log "16 KB alignment check SKIPPED: nothing was measured, which is not a pass"
  exit 5
fi
rm -f "${check_out:?}"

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
deliver_release
log "release build done"
