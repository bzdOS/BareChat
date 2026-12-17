#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_SCHEMA_SCENARIOS_TEST
# purpose: Check the schema scenarios gate of push_build.sh.
# intent: Runs --phase-build in a fake tree with a stub build-core.sh and a stub flutter that
#   records every call. (a) the gate runs after the cores stage and before the Android build;
#   (b) both flutter commands clear the six proxy variables (upper and lower case), pub runs
#   get --offline and comes before the test of test/barechat/schema_scenarios_test.dart;
#   (c) a tree with the host core in the store links it through prepare_core_lib.sh, one
#   without it keeps the tree's core; (d) a red flutter test fails the build with
#   STAGE schema-scenarios FAIL and the Android build never runs; (e) a tree without the
#   test file is skipped, not failed. No real build runs.
# context: Usage: tool/push_build/test_push_build_schema_scenarios.sh [script]   (a falsification
#   passes the unfixed copy). One summary line.
# END_PUSH_BUILD_SCHEMA_SCENARIOS_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

WT="$T/tree"; ID="$(printf 'cd%.0s' $(seq 32))"; ST="$T/state"; FB="$T/fb"
mkdir -p "$WT/scripts" "$WT/native" "$WT/test/barechat" "$WT/tool/ci" "$FB" "$T/pbdir"
printf '#!/bin/sh\nexit 0\n' > "$WT/scripts/prepare_tree.sh"
printf '#!/bin/sh\nmkdir -p build/app/outputs/flutter-apk\necho apk > build/app/outputs/flutter-apk/app-x86_64-release.apk\necho apk > build/app/outputs/flutter-apk/app-arm64-v8a-release.apk\necho android >> "%s/calls"\n' "$T" > "$WT/scripts/build-android-release.sh"
cat > "$WT/scripts/build-core.sh" <<EOF
#!/bin/sh
echo "core:\$1" >> "$T/calls"
[ -f .barechat-build-tree ] || echo "\$1" >> "$T/nomarker"
mkdir -p "\$BARECHAT_CORE_STORE/core/\$1/$ID"; : > "\$BARECHAT_CORE_STORE/core/\$1/$ID/MANIFEST"
: > "\$BARECHAT_CORE_STORE/core/\$1/$ID/libbarechat_core.so"
EOF
cat > "$WT/tool/ci/prepare_core_lib.sh" <<EOF
#!/bin/sh
echo "prepare_core_lib store=\${BARECHAT_CORE_STORE-UNSET}" >> "$T/calls"
mkdir -p native/barechat_core/target/debug
: > native/barechat_core/target/debug/libbarechat_core.so
EOF
cat > "$FB/flutter" <<EOF
#!/bin/sh
printf 'flutter %s HTTP_PROXY=%s HTTPS_PROXY=%s ALL_PROXY=%s http_proxy=%s https_proxy=%s all_proxy=%s\n' "\$*" \
  "\${HTTP_PROXY-UNSET}" "\${HTTPS_PROXY-UNSET}" "\${ALL_PROXY-UNSET}" "\${http_proxy-UNSET}" "\${https_proxy-UNSET}" "\${all_proxy-UNSET}" >> "$T/calls"
[ -f "$T/fail_test" ] && [ "\$1" = test ] && exit 1
exit 0
EOF
chmod +x "$WT/scripts/"*.sh "$WT/tool/ci/"*.sh "$FB/flutter"
printf 'execute_process(COMMAND "${CMAKE_COMMAND}" -E echo "core-source-id %s")\n' "$ID" > "$WT/native/core_source_id.cmake"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
: > "$WT/test/barechat/schema_scenarios_test.dart"

phase() { rm -rf "$ST" "$T/calls" "$T/nomarker" "$WT/.barechat-build-tree" "$WT/native/barechat_core"; mkdir -p "$ST/core-store"
  env -u PB_LINUX -u PB_WINDOWS HTTP_PROXY=http://p:1 HTTPS_PROXY=http://p:1 ALL_PROXY=http://p:1 \
    http_proxy=http://p:1 https_proxy=http://p:1 all_proxy=http://p:1 \
    PB_MODE=check PB_STATE="$ST" PB_CANON=x PB_DEFAULT_TASK=t PB_HUB_CMD=x PB_PIPELINE_CMD=x PB_BUILD_TREE="$WT" \
    PB_MEMINFO="$T/mem.ok" PB_DF_OVERRIDE_KB=999999999999 PB_EXTRA_PATH="$FB" ANDROID_HOME=x FLUTTER_ROOT=x PB_SELF_COPY=1 "$@" \
    bash "$SCRIPT" --phase-build deadbeef master "$T/pbdir" 2>&1; }
line_no() { grep -n -m1 -- "$1" "$T/calls" 2>/dev/null | cut -d: -f1; }

# (a)+(b)+(c, with the host core): PB_LINUX=1 builds x86_64-unknown-linux-gnu into the store
out="$(phase PB_LINUX=1)"
chk "green: stage line" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-scenarios OK$')" 1
chk "green: prepare_core_lib linked the store core" "$(grep -c "^prepare_core_lib store=$ST/core-store-check$" "$T/calls")" 1
chk "green: pub get --offline" "$(grep -c '^flutter pub get --offline ' "$T/calls")" 1
chk "green: the schema test" "$(grep -c '^flutter test test/barechat/schema_scenarios_test.dart ' "$T/calls")" 1
chk "green: core before the first flutter call" "$([ -n "$(line_no '^core:')" ] && [ "$(line_no '^core:')" -lt "$(line_no '^flutter ')" ] && echo y)" y
chk "green: pub get before the test" "$([ "$(line_no '^flutter pub get')" -lt "$(line_no '^flutter test')" ] && echo y)" y
chk "green: gate before the android build" "$([ "$(line_no '^flutter test')" -lt "$(line_no '^android$')" ] && echo y)" y
chk "green: proxies cleared on both calls" "$(grep '^flutter ' "$T/calls" | grep -c 'HTTP_PROXY=UNSET HTTPS_PROXY=UNSET ALL_PROXY=UNSET http_proxy=UNSET https_proxy=UNSET all_proxy=UNSET')" 2

# (c, without the host core): no PB_LINUX, so the store has no linux core and the tree keeps its own
out="$(phase)"
chk "no host core: still green" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-scenarios OK$')" 1
chk "no host core: prepare_core_lib not run" "$(grep -c '^prepare_core_lib' "$T/calls")" 0

# (d) red test: the build fails at the gate and never reaches Android
: > "$T/fail_test"
out="$(phase PB_LINUX=1)"; rc=$?
chk "red: stage line" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-scenarios FAIL')" 1
chk "red: phase-build rc" "$([ "$rc" != 0 ] && echo red || echo green)" red
chk "red: android never built" "$(grep -c '^android$' "$T/calls")" 0
rm -f "$T/fail_test"

# (e) a tree without the test file: skipped, not failed
rm -f "$WT/test/barechat/schema_scenarios_test.dart"
out="$(phase PB_LINUX=1)"
chk "missing test: skip line" "$(printf '%s\n' "$out" | grep -c '^STAGE schema-scenarios SKIP: ')" 1
chk "missing test: no flutter call" "$(grep -c '^flutter ' "$T/calls")" 0
: > "$WT/test/barechat/schema_scenarios_test.dart"

if [ "$fail" = 0 ]; then echo "test_push_build_schema_scenarios: $total/$total ok"; else echo "test_push_build_schema_scenarios: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
