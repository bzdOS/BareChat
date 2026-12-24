#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_CORES_TEST
# purpose: Check the cores stage and the desktop lanes of push_build.sh share one core store.
# intent: Runs --phase-build in a fake tree with a stub build-core.sh recording its targets. The
#   Linux target is built only with PB_LINUX=1, the Windows target only with PB_WINDOWS=1, and a
#   target present in the shared store is taken from it, not built. Then one master sha is run
#   with stub Linux and Windows build commands that record BARECHAT_CORE_STORE; both must see the
#   private core store the cores stage fills. No real build runs.
# context: Usage: tool/push_build/test_push_build_cores.sh [script]   (a falsification passes the
#   unfixed copy). One summary line.
# END_PUSH_BUILD_CORES_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

WT="$T/tree"; ID="$(printf 'cd%.0s' $(seq 32))"; ST="$T/state"; SH="$T/shared"
mkdir -p "$WT/scripts" "$WT/native" "$T/pbdir" "$T/fb"
printf '#!/bin/sh\nexit 0\n' > "$WT/scripts/prepare_tree.sh"
printf '#!/bin/sh\npwd > "%s/bwd"\nmkdir -p build/app/outputs/flutter-apk\necho apk > build/app/outputs/flutter-apk/app-x86_64-release.apk\n' "$T" > "$WT/scripts/build-android-release.sh"
cat > "$WT/scripts/build-core.sh" <<EOF
#!/bin/sh
echo "\$1" >> "$T/built"
[ -f .barechat-build-tree ] || echo "\$1" >> "$T/nomarker"
mkdir -p "\$BARECHAT_CORE_STORE/core/\$1/$ID"; : > "\$BARECHAT_CORE_STORE/core/\$1/$ID/MANIFEST"
EOF
chmod +x "$WT/scripts/"*.sh
printf 'execute_process(COMMAND "${CMAKE_COMMAND}" -E echo "core-source-id %s")\n' "$ID" > "$WT/native/core_source_id.cmake"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
mkcore() { mkdir -p "$1/core/$2/$ID"; : > "$1/core/$2/$ID/MANIFEST"; }
ANDROID="aarch64-linux-android armv7-linux-androideabi x86_64-linux-android"

phase() { rm -rf "$ST" "$T/built" "$T/nomarker" "$WT/.barechat-build-tree"; mkdir -p "$ST/core-store"
  for t in $ANDROID; do mkcore "$ST/core-store" "$t"; done
  env -u PB_LINUX -u PB_WINDOWS PB_MODE=tag PB_NEUTRAL_TREE="$T/neutral" PB_STATE="$ST" PB_CANON=x PB_DEFAULT_TASK=t PB_HUB_CMD=x PB_PIPELINE_CMD=x PB_BUILD_TREE="$WT" \
  PB_MEMINFO="$T/mem.ok" PB_EXTRA_PATH="$T/fb" ANDROID_HOME=x FLUTTER_ROOT=x PB_SELF_COPY=1 "$@" \
  bash "$SCRIPT" --phase-build deadbeef master "$T/pbdir" 2>&1; }
built() { sort "$T/built" 2>/dev/null | tr '\n' ' '; }
ln -s "$WT" "$T/neutral"; mkdir -p "$T/other"

phase >/dev/null
chk "pins: phase_build leaves a pin per target" "$(cat "$ST"/core-store/core/*/pins/run-deadbeef 2>/dev/null | sort -u)" "$ID"
chk "pins: one pin per android target" "$(ls "$ST"/core-store/core/*/pins/run-deadbeef 2>/dev/null | wc -l)" 3
chk "lanes off: nothing built" "$(built)" ""
phase PB_LINUX=1 >/dev/null
chk "linux on: linux core built" "$(built)" "x86_64-unknown-linux-gnu "
phase PB_WINDOWS=1 >/dev/null
chk "windows on: windows core built" "$(built)" "x86_64-pc-windows-gnu "
phase PB_LINUX=1 PB_WINDOWS=1 >/dev/null
chk "pins: desktop targets pinned too" "$(cat "$ST"/core-store/core/x86_64-pc-windows-gnu/pins/run-deadbeef "$ST"/core-store/core/x86_64-unknown-linux-gnu/pins/run-deadbeef 2>/dev/null | sort -u)" "$ID"
chk "both on: both built" "$(built)" "x86_64-pc-windows-gnu x86_64-unknown-linux-gnu "
chk "marker: a fresh tree is marked before its cores build" "$(cat "$T/nomarker" 2>/dev/null)" ""
rm -rf "$SH"; mkcore "$SH" x86_64-unknown-linux-gnu; mkcore "$SH" x86_64-pc-windows-gnu
out="$(phase PB_LINUX=1 PB_WINDOWS=1 PB_SHARED_STORE="$SH")"
chk "shared store: nothing built" "$(built)" ""
chk "shared store: linux core taken" "$(printf '%s\n' "$out" | grep -c 'core x86_64-unknown-linux-gnu: taken from the shared store')" 1
chk "shared store: windows core taken" "$(printf '%s\n' "$out" | grep -c 'core x86_64-pc-windows-gnu: taken from the shared store')" 1
chk "shared store: copied into private store" "$([ -f "$ST/core-store/core/x86_64-pc-windows-gnu/$ID/MANIFEST" ] && echo y)" y

# ---- tag build from a neutral path (release APK carries no build-machine path) ----
rm -f "$T/bwd"; out="$(phase PB_ANDROID_ABIS=android-x64 PB_NEUTRAL_TREE="$T/other")"
chk "neutral tree that is not the tree: stage fails naming the bind mount" "$(printf '%s\n' "$out" | grep -c 'STAGE android FAIL: tag build needs .*bind mount')" 1
chk "neutral tree that is not the tree: no build ran" "$([ -e "$T/bwd" ] && echo ran || echo none)" none
rm -f "$T/bwd"; out="$(phase PB_ANDROID_ABIS=android-x64 PB_NEUTRAL_TREE="$T/neutral")"
chk "neutral tree that is the tree: build runs from it" "$(cat "$T/bwd" 2>/dev/null)" "$T/neutral"
chk "neutral tree that is the tree: stage OK" "$(printf '%s\n' "$out" | grep -c 'STAGE android OK')" 1
rm -f "$T/bwd"; out="$(phase PB_ANDROID_ABIS=android-x64 PB_NEUTRAL_TREE=)"
chk "tag without PB_NEUTRAL_TREE: the stage fails naming it" "$(printf '%s\n' "$out" | grep -c '^STAGE android FAIL: tag build needs PB_NEUTRAL_TREE')" 1
chk "tag without PB_NEUTRAL_TREE: nothing is built, not even the cores" "$([ -e "$T/bwd" ] && echo ran || echo none):$(built)$([ -e "$WT/.barechat-build-tree" ] && echo marked)" none:
rm -f "$T/bwd"; out="$(phase PB_ANDROID_ABIS=android-x64 PB_NEUTRAL_TREE= PB_MODE=check PB_SHARED_STORE="$SH")"
chk "check build without PB_NEUTRAL_TREE: runs from the tree itself" "$(cat "$T/bwd" 2>/dev/null)" "$WT"
# the neutral path names the tree, yet the APK still carries the real path: the check of libapp.so catches it
cp "$WT/scripts/build-android-release.sh" "$T/build.keep"
cat >> "$WT/scripts/build-android-release.sh" <<EOF
python3 -c 'import sys, zipfile; zipfile.ZipFile("build/app/outputs/flutter-apk/app-x86_64-release.apk", "w").writestr("lib/x86_64/libapp.so", "file://" + sys.argv[1] + "/.dart_tool")' "$(cd "$WT" && pwd -P)"
EOF
out="$(phase PB_ANDROID_ABIS=android-x64 PB_NEUTRAL_TREE="$WT")"
chk "tag APK carrying the tree path: the stage fails" "$(printf '%s\n' "$out" | grep -c '^STAGE android FAIL: app-x86_64-release.apk carries the build tree path')" 1
cp "$T/build.keep" "$WT/scripts/build-android-release.sh"

# ---- lane commands see the private store ----
C="$T/canon.git"; S2="$T/state2"
git -c init.defaultBranch=master init -q --bare "$C"
tr_="$(git -C "$C" hash-object -t tree -w /dev/null)"
n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$tr_" -m root)"
git -C "$C" update-ref refs/heads/master "$n"
newc() { local p t; p="$(git -C "$C" rev-parse refs/heads/master)"; t="$(git -C "$C" rev-parse "$p^{tree}")"
  git -C "$C" update-ref refs/heads/master "$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "m $RANDOM")"; }
# the stub pipeline plays phase_build: it pins its sha's core in the private store
printf '#!/bin/sh\nmkdir -p "%s/core/x/pins"; printf "%%s\\n" "%s" > "%s/core/x/pins/run-$(printf %%s "$1" | cut -c1-12)"\n' "$S2/core-store" "$ID" "$S2/core-store" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '#!/bin/sh\necho "store=${BARECHAT_CORE_STORE-UNSET}" > "%s/lseen"\nls "${BARECHAT_CORE_STORE}"/core/*/pins/ >> "%s/lseen" 2>&1\n' "$T" "$T" > "$T/lbuild.sh"
printf '#!/bin/sh\nexec "$@"\n' > "$T/guard.sh"
printf '#!/bin/sh\ncase "$1" in run) echo "GATE=1 table=/x/scn-1/steps.tsv";; esac\n' > "$T/fed.sh"
printf '#!/bin/sh\nexit 0\n' > "$T/ping.sh"; cp "$T/ping.sh" "$T/ret.sh"
printf '#!/bin/sh\necho "store=${BARECHAT_CORE_STORE-UNSET}" > "%s/wseen"\necho "args=$*" >> "%s/wseen"\n' "$T" "$T" > "$T/winbuild.sh"
printf "x\n" > "$T/stand.acc"
# The Windows step refuses a host-loopback homeserver (the guest cannot reach it), and the caller's
# environment may carry one (PB_HOMESERVER of the autobuild): name the guest-reachable address here
# so the lane does not depend on what the caller exported.
# Disk and state-size guards are measured on the real host unless pinned: a caller with a small free
# disk or a PB_CEILING_KB would defer the build, and no lane command would run at all.
lane() { env -u PB_HOMESERVER -u PB_CEILING_KB -u PB_MIN_DISK_KB PB_DF_OVERRIDE_KB=999999999999 PB_WIN_HOMESERVER=http://guest.example:8008 STAND_ACCOUNTS_FILE="$T/stand.acc" PB_MODE=tag PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S2" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok" \
  PB_LINUX=1 PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" \
  PB_WINDOWS=1 PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" \
  bash "$SCRIPT" >/dev/null 2>&1; }
lane; newc; lane
chk "linux build sees the private store" "$(head -1 "$T/lseen" 2>/dev/null)" "store=$S2/core-store"
chk "pins: pin file exists while the linux stage runs" "$(sed -n 2p "$T/lseen" | cut -c1-4)" "run-"
chk "pins: pin file is gone after process() returned" "$(ls "$S2"/core-store/core/x/pins/ 2>/dev/null | wc -l)" 0
chk "windows build sees the private store" "$(head -1 "$T/wseen" 2>/dev/null)" "store=$S2/core-store"

if [ "$fail" = 0 ]; then echo "test_push_build_cores: $total/$total ok"; else echo "test_push_build_cores: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
