#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_CHECK_MODE_TEST
# purpose: Check the autobuild check tick is the fast path and the tag path is the full one.
# intent: (1) --phase-build with a stub build-core.sh and build-android-release.sh: mode check (the
#   default) builds two Android cores (the stand ABI and the phone ABI) and asks for
#   android-x64,android-arm64 with BARECHAT_CORE_PROFILE=check-fast; mode tag builds three Android
#   cores and asks for three ABIs with the release profile. Both APKs land in the run dir with
#   .mode markers. (2) One
#   whole tick with stub Linux and Windows stages that wait for each other (a barrier): they only
#   pass when both run at the same time; a failing Linux stage still leaves the Windows line and
#   the three-row verdict. No cargo, flutter or guest runs.
# context: Usage: tool/push_build/test_push_build_check_mode.sh [script]. One summary line.
# END_PUSH_BUILD_CHECK_MODE_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

# ---- (1) cores and profile per mode ----
WT="$T/tree"; ID="$(printf 'ef%.0s' $(seq 32))"; ST="$T/state"
mkdir -p "$WT/scripts" "$WT/native" "$T/pbdir" "$T/fb"
printf '#!/bin/sh\nexit 0\n' > "$WT/scripts/prepare_tree.sh"
printf '#!/bin/sh\necho "abis=${BARECHAT_ANDROID_TARGET_PLATFORMS-UNSET}" > "%s/abis"\nmkdir -p build/app/outputs/flutter-apk\necho apk > build/app/outputs/flutter-apk/app-x86_64-release.apk\necho apk > build/app/outputs/flutter-apk/app-arm64-v8a-release.apk\n' "$T" > "$WT/scripts/build-android-release.sh"
cat > "$WT/scripts/build-core.sh" <<EOF
#!/bin/sh
echo "\$1 \${BARECHAT_CORE_PROFILE-release}" >> "$T/built"
mkdir -p "\$BARECHAT_CORE_STORE/core/\$1/$ID"; : > "\$BARECHAT_CORE_STORE/core/\$1/$ID/MANIFEST"
EOF
chmod +x "$WT/scripts/"*.sh
printf 'execute_process(COMMAND "${CMAKE_COMMAND}" -E echo "core-source-id %s")\n' "$ID" > "$WT/native/core_source_id.cmake"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
phase() { rm -rf "$ST" "$T/built" "$T/abis"; mkdir -p "$ST"
  env -u PB_MODE -u PB_ANDROID_ABIS -u PB_LINUX -u PB_WINDOWS PB_STATE="$ST" PB_CANON=x PB_DEFAULT_TASK=t PB_HUB_CMD=x PB_PIPELINE_CMD=x PB_BUILD_TREE="$WT" \
  PB_MEMINFO="$T/mem.ok" PB_EXTRA_PATH="$T/fb" ANDROID_HOME=x FLUTTER_ROOT=x PB_SELF_COPY=1 "$@" \
  bash "$SCRIPT" --phase-build deadbeef master "$T/pbdir" 2>&1; }
built() { sort "$T/built" 2>/dev/null | tr '\n' ',' ; }

phase >/dev/null
chk "default mode builds two android cores, fast profile" "$(built)" "aarch64-linux-android check-fast,x86_64-linux-android check-fast,"
chk "default mode asks for the stand and the phone ABI" "$(cat "$T/abis" 2>/dev/null)" "abis=android-x64,android-arm64"
chk "default mode lands both APKs with mode markers" "$(ls "$T/pbdir" | grep -c '^app-\(x86_64\|arm64-v8a\)-release.apk\(\.mode\)\?$')" 4
phase PB_MODE=check >/dev/null
chk "check mode builds two android cores, fast profile" "$(built)" "aarch64-linux-android check-fast,x86_64-linux-android check-fast,"
ln -s "$WT" "$T/neutral"
phase PB_MODE=tag PB_NEUTRAL_TREE="$T/neutral" >/dev/null
chk "tag mode builds three android cores, release" "$(built)" "aarch64-linux-android release,armv7-linux-androideabi release,x86_64-linux-android release,"
chk "tag mode asks for three ABIs" "$(cat "$T/abis" 2>/dev/null)" "abis=android-arm,android-arm64,android-x64"
phase PB_MODE=check PB_LINUX=1 PB_WINDOWS=1 >/dev/null
chk "check mode with desktop lanes: their cores use the fast profile too" "$(built)" "aarch64-linux-android check-fast,x86_64-linux-android check-fast,x86_64-pc-windows-gnu check-fast,x86_64-unknown-linux-gnu check-fast,"
chk "check cores are in their own store, not the release one" "$([ -d "$ST/core-store" ] && echo release-store || echo none)" none

# ---- (2) stages in parallel, a failing one does not hide the others ----
C="$T/canon.git"
git -c init.defaultBranch=master init -q --bare "$C"
tr_="$(git -C "$C" hash-object -t tree -w /dev/null)"
n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$tr_" -m root)"
git -C "$C" update-ref refs/heads/master "$n"
newc() { local p t; p="$(git -C "$C" rev-parse refs/heads/master)"; t="$(git -C "$C" rev-parse "$p^{tree}")"
  git -C "$C" update-ref refs/heads/master "$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "m $RANDOM")"; }
# a barrier: each stub marks its start, then waits (a generous limit: the stubs end as soon as they meet) for the other one's mark
# PB_LINUX_BUNDLE names a side-B bundle up front, so the Windows lane does not wait for the Linux
# build to publish one (that wait would serialise the two stubs and the barrier would time out)
bar() { touch "$T/$1.started"; local i=0; while [ ! -e "$T/$2.started" ] && [ "$i" -lt 1200 ]; do sleep 0.1; i=$((i+1)); done
  [ -e "$T/$2.started" ] && echo "$1 saw $2" >> "$T/barrier" || echo "$1 TIMEOUT" >> "$T/barrier"; }
printf '#!/bin/sh\nexit 0\n' > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
cat > "$T/lbuild.sh" <<EOF
#!/bin/bash
$(declare -f bar); T="$T"; bar l w; [ "\${FAIL_LINUX:-0}" = 0 ]
EOF
cat > "$T/winbuild.sh" <<EOF
#!/bin/bash
$(declare -f bar); T="$T"; bar w l
EOF
printf '#!/bin/sh\nexec "$@"\n' > "$T/guard.sh"
printf '#!/bin/sh\ncase "$1" in run) echo "GATE=1 REPEAT=1 SCENARIO=OK table=/x/scn-1/steps.tsv";; esac\n' > "$T/fed.sh"
printf '#!/bin/sh\nexit 0\n' > "$T/ping.sh"; cp "$T/ping.sh" "$T/ret.sh"
printf '#!/bin/sh\necho "SCENARIO: OK steps=1/1"\n' > "$T/wscn.sh"
printf 'x\n' > "$T/stand.acc"   # stand accounts file stand-in for the Windows step
tick() { env PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$T/state2" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok" \
  PB_LINUX=1 PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" \
  STAND_ACCOUNTS_FILE="$T/stand.acc" PB_LINUX_BUNDLE="$T/bundle" PB_WINDOWS=1 PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_EXIT_GUARD_CMD=true PB_WIN_SCENARIO_CMD="bash $T/wscn.sh" \
  "$@" bash "$SCRIPT" >/dev/null 2>&1; }
tick; newc            # first tick is the baseline
rm -f "$T"/*.started "$T/barrier"
tick
chk "linux and windows stages run at the same time" "$(sort "$T/barrier" 2>/dev/null | tr '\n' ',')" "l saw w,w saw l,"
D="$T/state2/master"
chk "ok run: six rows in the verdict" "$(grep -c . "$D/verdict3" 2>/dev/null)" 6
chk "ok run: linux line OK" "$(cut -d' ' -f1,2 "$D/linux.line" 2>/dev/null)" "LINUX OK"
chk "ok run: windows line OK" "$(cut -d' ' -f1,2 "$D/windows.line" 2>/dev/null)" "WINDOWS OK"
newc; rm -f "$T"/*.started "$T/barrier"
tick FAIL_LINUX=1
chk "failing linux: linux line says FAIL at build" "$(cut -d' ' -f1-3 "$D/linux.line" 2>/dev/null)" "LINUX FAIL step=build"
chk "failing linux: windows still has its own OK line" "$(cut -d' ' -f1,2 "$D/windows.line" 2>/dev/null)" "WINDOWS OK"
chk "failing linux: verdict has the android row too" "$(grep -c '^ANDROID' "$D/verdict3" 2>/dev/null)" 1
chk "failing linux: the tick's status is FAIL naming linux" "$(grep -P '^\S+\t[0-9a-f]{40}\t' "$T/state2/journal.tsv" | tail -1 | grep -c 'FAIL.*linux:build')" 1

# ---- (3) only a tag build is published ----
PUB="$T/pub"; S3="$T/state3"; mkdir -p "$PUB"
printf '#!/bin/sh\necho "apk-of-$1" > "$3/app-x86_64-release.apk"\n[ "${STUB_MARK:-yes}" = no ] || echo "$PB_MODE" > "$3/app-x86_64-release.apk.mode"\n' > "$T/pipe3.sh"
ptick() { env PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S3" PB_BUILD_TREE="$T/wt3" PB_PIPELINE_CMD="bash $T/pipe3.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok" \
  PB_REQUIRED_PLATFORMS=android PB_PUBLISH_ROOT="$PUB" "$@" bash "$SCRIPT" >/dev/null 2>&1; }
pubn() { ls -d "$PUB"/android-* 2>/dev/null | wc -l; }
ptick; newc; ptick PB_MODE=check
chk "publish: check-mode APK is not put out" "$(pubn)" 0
chk "publish: check-mode APK refusal is in tick.log" "$(grep -c 'publish: refused the APK.*build mode is check' "$S3/tick.log")" 1
newc; ptick PB_MODE=tag
chk "publish: tag-mode APK is put out" "$(pubn)" 1
newc; ptick PB_MODE=tag STUB_MARK=no
chk "publish: APK without a marker is not put out" "$(pubn)" 1
chk "publish: missing marker is named in tick.log" "$(grep -c 'publish: refused the APK.*unknown (no marker)' "$S3/tick.log")" 1

# ---- (4) the two flutter builds never overlap in one build tree ----
# The real phase_build (Android build stub) and the real Linux stage of a tick share one state dir;
# both stubs log enter and exit, the log must read android-enter, android-exit, linux-enter, linux-exit.
L4="$T/overlap.log"; ST4="$T/state4"; mkdir -p "$ST4/core-store-check/core/x86_64-linux-android/$ID"; : > "$ST4/core-store-check/core/x86_64-linux-android/$ID/MANIFEST"
cat > "$WT/scripts/build-android-release.sh" <<EOF
#!/bin/bash
echo android-enter >> "$L4"; sleep 4; echo android-exit >> "$L4"
mkdir -p build/app/outputs/flutter-apk; echo apk > build/app/outputs/flutter-apk/app-x86_64-release.apk; echo apk > build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
EOF
printf '#!/bin/bash\necho linux-enter >> "%s"; sleep 1; echo linux-exit >> "%s"\n' "$L4" "$L4" > "$T/lbuild4.sh"
env PB_STATE="$ST4" PB_CANON=x PB_DEFAULT_TASK=t PB_HUB_CMD=x PB_PIPELINE_CMD=x PB_BUILD_TREE="$WT" PB_MEMINFO="$T/mem.ok" PB_EXTRA_PATH="$T/fb" ANDROID_HOME=x FLUTTER_ROOT=x PB_SELF_COPY=1 \
  bash "$SCRIPT" --phase-build deadbeef master "$T/pbdir4" >/dev/null 2>&1 &
APID=$!
i=0; while [ ! -e "$L4" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done   # the Android stub is inside its build
tick4() { env PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$ST4" PB_BUILD_TREE="$T/wt4" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok" \
  PB_LINUX=1 PB_LINUX_BUILD_CMD="bash $T/lbuild4.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" bash "$SCRIPT" >/dev/null 2>&1; }
tick4; newc; tick4    # baseline, then a build whose Linux stage starts while Android's build holds the lock
wait "$APID"
chk "flutter builds: both ran" "$(grep -c enter "$L4")" 2
chk "flutter builds: one strictly after the other" "$(tr '\n' ',' < "$L4")" "android-enter,android-exit,linux-enter,linux-exit,"

if [ "$fail" = 0 ]; then echo "test_push_build_check_mode: $total/$total ok"; else echo "test_push_build_check_mode: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
