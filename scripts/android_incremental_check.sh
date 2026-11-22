#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Proves the Android release build is incremental. Three release builds in a row:
#   1. as the tree stands,
#   2. again with unchanged inputs,
#   3. after a temporary edit of one dart file (reverted in every outcome; the
#      edit is never committed).
# Prints the stage durations of the three builds from the build journal as a
# table, then judges the APKs themselves: the commit's build id is inside
# libapp.so of every build, libapp.so of build 2 is byte-identical to build 1,
# and build 3 differs and carries the edit's marker (builds 1 and 2 do not).
# The last line is VERDICT: PASS or VERDICT: FAIL - <reasons>; the exit code
# follows it.
#
# Usage: scripts/android_incremental_check.sh
# Environment: as build-android-release.sh. BARECHAT_BUNDLE_STORE is optional
# here: unset, delivery goes to a throw-away directory that is removed at the
# end. BARECHAT_CHECK_TREE names the tree to measure (default: this one).
# The tree's lib/main.dart must have no uncommitted change.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tree="${BARECHAT_CHECK_TREE:-$(cd "$here/.." && pwd)}"
cd "$tree"
probe_file=lib/main.dart
marker="barechat-incremental-probe-$(date +%s)"

if ! git diff --quiet HEAD -- "$probe_file"; then
  echo "REFUSING: $probe_file has uncommitted changes; the check reverts it" >&2
  exit 2
fi

store="${BARECHAT_BUNDLE_STORE:-}"
own_store=""
if [ -z "$store" ]; then
  own_store="$(mktemp -d)"
  store="$own_store"
fi
export BARECHAT_BUNDLE_STORE="$store"
unset BARECHAT_CANDIDATE_SHA || true

short="$(git rev-parse --short HEAD)"
export BARECHAT_BUILD_ID="$short"
journals=() walls=() shas=() idok=() probes=()
apk=build/app/outputs/flutter-apk/app-arm64-v8a-release.apk

finish() {
  git checkout -q -- "$probe_file" || true
  if [ -n "$own_store" ]; then rm -rf "${own_store:?}"; fi
}
trap finish EXIT

one_build() {
  local n="$1" t0 so
  journals+=(".buildlogs/android-incremental-$n.log")
  rm -f "${journals[$((n-1))]}"
  t0="$(date +%s)"
  BARECHAT_STAGE_LOG="${journals[$((n-1))]}" bash "$tree/scripts/build-android-release.sh" >&2
  walls+=("$(( $(date +%s) - t0 ))")
  so="$(mktemp)"
  unzip -p "$apk" lib/arm64-v8a/libapp.so > "$so"
  shas+=("$(sha256sum "$so" | cut -d' ' -f1)")
  if grep -aqF -- "$short" "$so"; then idok+=(1); else idok+=(0); fi
  if grep -aqF -- "$marker" "$so"; then probes+=(1); else probes+=(0); fi
  rm -f "${so:?}"
  echo "build $n: libapp.so sha256=${shas[$((n-1))]} build_id_found=${idok[$((n-1))]} wall_s=${walls[$((n-1))]}" >&2
}

one_build 1
one_build 2
# A retained entry point keeps the constant in the AOT snapshot, so the edit
# changes the compiled program, not just a comment.
printf "\n@pragma('vm:entry-point')\nString barechatIncrementalProbe() => '%s';\n" "$marker" >> "$probe_file"
one_build 3
git checkout -q -- "$probe_file"

join_by() { local IFS=,; echo "$*"; }
python3 "$here/android_stage_table.py" "${journals[@]}" --wall "$(join_by "${walls[@]}")" || true
python3 "$here/android_stage_table.py" --judge "$(join_by "${shas[@]}")" \
  "$(join_by "${idok[@]}")" "$(join_by "${probes[@]}")"
