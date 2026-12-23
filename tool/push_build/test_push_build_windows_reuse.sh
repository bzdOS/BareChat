#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_WINDOWS_REUSE_TEST
# purpose: Check build reuse of push_build.sh with stubbed builds: a tool-only commit reuses the
#   last real build, and the default guest bundle check and wipe commands.
# intent: Covers: the pub cache seed; which platforms build for which changed paths; a missing,
#   red or wiped previous build is built again; the PowerShell text of the guest commands.
# context: Usage: tool/push_build/test_push_build_windows_reuse.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
#   Shared setup: windows_test_lib.sh.
# END_PUSH_BUILD_WINDOWS_REUSE_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/windows_test_lib.sh"
lanes_setup

newm >/dev/null; bash "$SCRIPT"   # baseline

# pub-cache seed (14.12): with its own seam it runs after the wipe and before the build; with the
# build seam alone (every other check here) it never runs, so no test reaches a real guest
printf 'echo pubseed >> "%s/winlog"\necho "OK guest_pub_seed: seeded 1: rfw-2.0.0"\n' "$T" > "$T/pubseed.sh"
reset; MPS="$(newm)"
PB_WIN_PUBSEED_CMD="bash $T/pubseed.sh" bash "$SCRIPT"
chk "pubseed seam: after the wipe, before the build" "$(winlog)" "ping agent retention wipe pubseed build scenario guard "
chk "pubseed seam: line OK" "$(wline)" "WINDOWS OK step=- prune=ok"
chk "pubseed: helper path resolved in the dispatcher before the state-dir copy" "$(grep -v '^ *#' "$SCRIPT" | grep -cF 'export PB_PUBSEED_HELPER="${PB_PUBSEED_HELPER:-${SELF%/*}/guest_pub_seed.py}"')" 1

# a non-tool change builds all three platforms
rreset; R1="$(newc lib/a.dart)"; bash "$SCRIPT"
chk "reuse: non-tool change: android build called" "$(nb "$T/alog" abuild)" 1
chk "reuse: non-tool change: linux build called" "$(nb "$T/llog" lbuild)" 1
chk "reuse: non-tool change: windows build called" "$(nb "$T/winlog" build)" 1
chk "reuse: non-tool change: no reuse marker in the verdict" "$(v3 | grep -c 'build=reused')" 0
chk "reuse: android scenario ran" "$(nb "$T/alog" ascn)" 1

# tool-only: no build calls, scenarios still run, the reused sha is named on every row
rreset; newc tool/x.sh >/dev/null; bash "$SCRIPT"
chk "reuse: tool only: no android build" "$(nb "$T/alog" abuild)" 0
chk "reuse: tool only: android scenario still ran" "$(nb "$T/alog" ascn)" 1
chk "reuse: tool only: no linux build, run still done" "$(nb "$T/llog" lbuild):$(nb "$T/llog" run)" 0:1
chk "reuse: tool only: no windows build, scenario still ran" "$(nb "$T/winlog" build):$(nb "$T/winlog" scenario)" 0:1
chk "reuse: tool only: all three rows name the reused sha" "$(v3 | grep -c "build=reused:${R1:0:12}")" 3
chk "reuse: tool only: guest retention still runs on the reused build" "$(nb "$T/winlog" retention)" 1
chk "reuse: tool only: windows.line says prune=ok, not SKIPPED" "$(grep -c "prune=ok" "$S/master/windows.line"):$(grep -c "prune=SKIPPED" "$S/master/windows.line")" 1:0
chk "reuse: tool only: verdict OK" "$(verdict)" OK
chk "reuse: tool only: the reused guest build is not wiped" "$(nb "$T/winlog" wipe)" 0

# a second tool-only change still reports the sha of the last REAL build
rreset; newc tool/y.sh >/dev/null; bash "$SCRIPT"
chk "reuse: chained tool only: still the last built sha" "$(v3 | grep -c "build=reused:${R1:0:12}")" 3

# a mixed range (tool + non-tool) builds
rreset; newc tool/z.sh >/dev/null; newc lib/b.dart >/dev/null; bash "$SCRIPT"
chk "reuse: mixed range: all builds called" "$(nb "$T/alog" abuild):$(nb "$T/llog" lbuild):$(nb "$T/winlog" build)" 1:1:1

# no previous artefacts: a missing Android marker builds Android only
rreset; rm -f "$S/built.android"; newc tool/w.sh >/dev/null; bash "$SCRIPT"
chk "reuse: no previous android artefact: android builds, others reuse" "$(nb "$T/alog" abuild):$(nb "$T/llog" lbuild):$(nb "$T/winlog" build)" 1:0:0
rreset; rm -f "$S"/built.*; newc tool/v.sh >/dev/null; bash "$SCRIPT"
chk "reuse: no previous builds at all: everything builds" "$(nb "$T/alog" abuild):$(nb "$T/llog" lbuild):$(nb "$T/winlog" build)" 1:1:1

# a red Windows build leaves no reusable build in the guest: the next tool-only commit builds again
# (the red build is forced past reuse, as a build of another line on the same guest is)
rreset; : > "$T/build_fail"; newc tool/wf1.sh >/dev/null; PB_REUSE_BUILD=0 bash "$SCRIPT"
rreset; newc tool/wf2.sh >/dev/null; bash "$SCRIPT"
chk "reuse: after a red windows build a tool-only commit builds windows again" "$(nb "$T/winlog" wipe):$(nb "$T/winlog" build):$(v3 | sed -n 3p | grep -c 'build=reused')" 1:1:0

# the marker names a build the guest no longer holds (14.12: wiped by an older harness): a
# tool-only commit builds again instead of failing login on a missing exe
rreset; newc lib/bg0.dart >/dev/null; bash "$SCRIPT"
rreset; : > "$T/bundle_gone"; newc tool/bg1.sh >/dev/null; bash "$SCRIPT"; rm -f "$T/bundle_gone"
chk "reuse: bundle gone from the guest: checked, wiped, built, not reused" "$(nb "$T/winlog" bundle):$(nb "$T/winlog" wipe):$(nb "$T/winlog" build):$(v3 | sed -n 3p | grep -c 'build=reused')" 1:1:1:0
rreset; newc tool/bg2.sh >/dev/null; bash "$SCRIPT"
chk "reuse: bundle present: checked and reused, no wipe, no build" "$(nb "$T/winlog" bundle):$(nb "$T/winlog" wipe):$(nb "$T/winlog" build):$(v3 | sed -n 3p | grep -c 'build=reused')" 1:0:0:1

# the package travels with the reuse. z <sha>: the release zip in that sha's run directory
z() { [ -f "$S/run-${1:0:12}/windows/release/barechat.zip" ] && echo y || echo n; }
apks() { ls "$S/run-${1:0:12}"/app-*-release.apk 2>/dev/null | wc -l; }
# two reuses in a row, the source's run directory gone (retention): the package and the source stay
rreset; R2="$(newc lib/pk.dart)"; bash "$SCRIPT"
rm -rf "$S/run-${R2:0:12}"
rreset; C1="$(newc tool/pk1.sh)"; bash "$SCRIPT"
rreset; C2="$(newc tool/pk2.sh)"; bash "$SCRIPT"
chk "package: chain of two reuses carries the zip and the APKs" "$(z "$C1")$(z "$C2"):$(apks "$C2")" yy:2
chk "package: chain names the really built sha" "$(v3 | grep -c "build=reused:${R2:0:12}")" 3
chk "package: chain builds nothing" "$(nb "$T/alog" abuild):$(nb "$T/llog" lbuild):$(nb "$T/winlog" build)" 0:0:0
# the same sha again (its run directory is removed at the start): the packages are still there
rreset; R3="$(newc lib/pk3.dart)"; bash "$SCRIPT"
rreset; awk -F'\t' -v s="$R3" '$2!=s' "$S/journal.tsv" > "$T/j" && cp "$T/j" "$S/journal.tsv"; bash "$SCRIPT"
chk "package: re-run of the same sha reuses its own build and keeps the packages" \
  "$(nb "$T/winlog" build):$(z "$R3"):$(apks "$R3"):$(v3 | grep -c "build=reused:${R3:0:12}")" 0:y:2:3
# a source without its package is not reused
rreset; rm -rf "$S/built-pkg/windows"; newc tool/pk4.sh >/dev/null; bash "$SCRIPT"
chk "package: windows source without a package: windows builds, others reuse" \
  "$(nb "$T/alog" abuild):$(nb "$T/llog" lbuild):$(nb "$T/winlog" build):$(v3 | sed -n 3p | grep -c 'build=reused')" 0:0:1:0
rreset; : > "$T/no_zip"; newc lib/pk5.dart >/dev/null; bash "$SCRIPT"; rm -f "$T/no_zip"
chk "package: a build that left no zip is not recorded" "$([ -f "$S/built.windows" ] && echo y || echo n)" n
rreset; rm -rf "$S/built-pkg/android" "$S/built-pkg/linux"; newc tool/pk6.sh >/dev/null; bash "$SCRIPT"
chk "package: android and linux sources without a package build" "$(nb "$T/alog" abuild):$(nb "$T/llog" lbuild)" 1:1

# the default bundle check reaches the guest with the PowerShell text intact and passes its exit code
BG="$T/bundleguest"; mkdir -p "$BG/tool/windows"
printf 'import os\ndef guest_ps(script, timeout=1800):\n    open(\047%s\047, "w").write(script)\n    return int(os.environ.get("BG_RC", "0")), "x"\n' "$BG/ps.txt" > "$BG/tool/windows/guest_agent.py"
( set -u; eval "$(sed -n '/^win_bundle_present() {$/,/^}$/p' "$SCRIPT")"; cd "$BG" && win_bundle_present ) > "$BG/out" 2>&1; brc=$?
( set -u; eval "$(sed -n '/^win_bundle_present() {$/,/^}$/p' "$SCRIPT")"; cd "$BG" && BG_RC=3 win_bundle_present ) > "$BG/out2" 2>&1; brc2=$?
chk "bundle default: present -> 0, missing -> non-zero" "$brc:$([ "$brc2" -ne 0 ] && echo nz || echo 0)" 0:nz
chk "bundle default: guest script names the Release dir and both files" "$(grep -c "^\$r='E:\\\\bc-gb\\\\build\\\\windows\\\\x64\\\\runner\\\\Release'\$" "$BG/ps.txt" 2>/dev/null):$(grep -c "'barechat.exe','data\\\\app.so'" "$BG/ps.txt" 2>/dev/null)" 1:1

# the default wipe command reaches the guest with the PowerShell text intact (no shell expansion)
WG="$T/wipeguest"; mkdir -p "$WG/tool/windows"
printf 'def guest_ps(script, timeout=1800):\n    open(\047%s\047, "w").write(script)\n    return 0, "ok"\n' "$WG/ps.txt" > "$WG/tool/windows/guest_agent.py"
( set -u; eval "$(sed -n '/^win_wipe_guest() {$/,/^}$/p' "$SCRIPT")"; cd "$WG" && win_wipe_guest ) > "$WG/out" 2>&1; wrc=$?
chk "wipe default: runs under set -u and exits 0" "$wrc" 0
chk "wipe default: guest script names the tree and both dirs" "$(grep -c "^\$root='E:\\\\bc-gb'\$" "$WG/ps.txt" 2>/dev/null):$(grep -c "'build\\\\windows','.dart_tool\\\\flutter_build'" "$WG/ps.txt" 2>/dev/null)" 1:1

finish
