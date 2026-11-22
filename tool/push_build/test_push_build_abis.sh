#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_ABIS_TEST
# purpose: Check which Android ABIs the autobuild asks the release build script for.
# intent: Runs push_build.sh --phase-build in a fake tree whose scripts/build-android-release.sh
#   is a stub recording BARECHAT_ANDROID_TARGET_PLATFORMS. The autobuild passes the single stand
#   ABI android-x64 by default, PB_ANDROID_ABIS widens it, the APK name and the apk_sha256 line
#   stay as before. The real release script (no variable set: all three ABIs) is covered by
#   scripts/test_build_android_release.py. No flutter or gradle runs.
# context: Usage: tool/push_build/test_push_build_abis.sh [script]   (a falsification passes a
#   mutated copy). One summary line.
# END_PUSH_BUILD_ABIS_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

WT="$T/tree"; ID="$(printf 'ab%.0s' $(seq 32))"
mkdir -p "$WT/scripts" "$WT/native" "$T/state/core-store" "$T/pbdir" "$T/fb"
printf '#!/bin/sh\nexit 0\n' > "$WT/scripts/prepare_tree.sh"
printf '#!/bin/sh\necho "abis=${BARECHAT_ANDROID_TARGET_PLATFORMS-UNSET}" > "%s/seen"\nmkdir -p build/app/outputs/flutter-apk\necho apk > build/app/outputs/flutter-apk/app-x86_64-release.apk\n' "$T" > "$WT/scripts/build-android-release.sh"
chmod +x "$WT/scripts/prepare_tree.sh" "$WT/scripts/build-android-release.sh"
printf 'execute_process(COMMAND "${CMAKE_COMMAND}" -E echo "core-source-id %s")\n' "$ID" > "$WT/native/core_source_id.cmake"
# the check mode (default) reads its own core store and needs only the x86_64 core
for t in x86_64-linux-android; do
  mkdir -p "$T/state/core-store-check/core/$t/$ID"; : > "$T/state/core-store-check/core/$t/$ID/MANIFEST"
done
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"

phase() { env -u PB_ANDROID_ABIS PB_STATE="$T/state" PB_CANON=x PB_DEFAULT_TASK=t PB_HUB_CMD=x PB_PIPELINE_CMD=x PB_BUILD_TREE="$WT" \
  PB_MEMINFO="$T/mem.ok" PB_EXTRA_PATH="$T/fb" ANDROID_HOME=x FLUTTER_ROOT=x PB_SELF_COPY=1 "$@" \
  bash "$SCRIPT" --phase-build deadbeef master "$T/pbdir" 2>&1; }

out="$(phase)"
chk "autobuild default is the stand ABI only" "$(cat "$T/seen" 2>/dev/null)" "abis=android-x64"
chk "apk_sha256 line is reported" "$(printf '%s\n' "$out" | grep -c '^STAGE android OK apk_sha256=[0-9a-f]\{64\}$')" 1
chk "apk keeps its name" "$(ls "$T/pbdir" | grep -c '^app-x86_64-release.apk$')" 1
rm -f "$T/seen"
phase PB_ANDROID_ABIS=android-arm,android-arm64,android-x64 >/dev/null
chk "PB_ANDROID_ABIS widens to all three" "$(cat "$T/seen" 2>/dev/null)" "abis=android-arm,android-arm64,android-x64"

if [ "$fail" = 0 ]; then echo "test_push_build_abis: $total/$total ok"; else echo "test_push_build_abis: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
