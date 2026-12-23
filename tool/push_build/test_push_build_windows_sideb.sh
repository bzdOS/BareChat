#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_WINDOWS_SIDEB_TEST
# purpose: Check the Linux and Windows lanes of push_build.sh side by side and the Linux bundle
#   the Windows scenario uses as side B.
# intent: Covers: the lanes overlap and both report; side B runs this run's own bundle copy, the
#   slot-tree path when none can be made; the Windows build does not wait for the Linux bundle.
# context: Usage: tool/push_build/test_push_build_windows_sideb.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
#   Shared setup: windows_test_lib.sh.
# END_PUSH_BUILD_WINDOWS_SIDEB_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/windows_test_lib.sh"
lanes_setup

newm >/dev/null; bash "$SCRIPT"   # baseline

# Linux and Windows run side by side
rreset; : > "$T/par_on"; newc lib/c.dart >/dev/null
bash "$SCRIPT"
chk "parallel: both ran" "$(nb "$T/llog" run):$(nb "$T/winlog" scenario)" 1:1
chk "parallel: the two lanes overlap" "$(overlap)" yes
chk "parallel: combined verdict has its rows in the usual order (script tests last)" "$(v3 | cut -d' ' -f1 | tr '\n' ' ')" "ANDROID LINUX WINDOWS HEADLESS HUBFIXTURE SCRIPTTESTS "
# one fails: the other still reports and the combined line carries both
rreset; echo 1 > "$T/lrc"; newc lib/d.dart >/dev/null; bash "$SCRIPT"
chk "parallel: linux red, windows green: rows" "$(v3 | sed -n 2p | cut -d' ' -f1,2):$(v3 | sed -n 3p | cut -d' ' -f1,2)" "LINUX FAIL:WINDOWS OK"
chk "parallel: hub verdict note has both" "$(grep 'push_build verdict' "$T/hub" | grep -c 'LINUX FAIL.*WINDOWS OK')" 1
rreset; echo fail > "$T/scn_mode"; newc lib/e.dart >/dev/null; bash "$SCRIPT"
chk "parallel: windows red, linux green: rows" "$(v3 | sed -n 2p | cut -d' ' -f1,2):$(v3 | sed -n 3p | cut -d' ' -f1,2)" "LINUX OK:WINDOWS FAIL"
rm -f "$T/scn_mode"

# ---- side B runs this run's own Linux bundle copy, not a slot-tree path ----
# PB_LINUX_BUNDLE unset: the Linux lane publishes run-<sha>/linux-bundle and the
# Windows stage waits (bounded) for it, then runs side B from that copy.
rreset; export PB_WIN_BUNDLE_POLL=1 PB_WIN_BUNDLE_WAIT=30
unset PB_LINUX_BUNDLE
printf 'echo lbuild >> "%s/llog"\nsleep 2\nmkdir -p "%s/wt/build/linux/x64/release/bundle"\n' "$T" "$T" > "$T/lbuild2.sh"
SB="$(newc lib/sideb.dart)"; bash "$SCRIPT"
chk "side-B: lane published the run's own copy" "$([ -d "$S/run-${SB:0:12}/linux-bundle" ] && echo yes || echo no)" yes
chk "side-B: scenario ran side B from that copy" "$(cat "$T/scn_bundle")" "$S/run-${SB:0:12}/linux-bundle"
chk "side-B: both desktop rows OK" "$(v3 | sed -n 2p | cut -d' ' -f1,2):$(v3 | sed -n 3p | cut -d' ' -f1,2)" "LINUX OK:WINDOWS OK"

# Linux build red: its line ends the wait at once, no copy is published, the
# scenario keeps the slot-tree path and still runs (b_join names what it finds).
rreset; : > "$T/lbuild_fail"
printf 'echo lbuild >> "%s/llog"\n[ -f "%s/lbuild_fail" ] && exit 3\nmkdir -p "%s/wt/build/linux/x64/release/bundle"\n' "$T" "$T" "$T" > "$T/lbuild2.sh"
SB2="$(newc lib/sideb2.dart)"; bash "$SCRIPT"
chk "side-B red linux: no copy published" "$([ -d "$S/run-${SB2:0:12}/linux-bundle" ] && echo yes || echo no)" no
chk "side-B red linux: scenario keeps the slot-tree path" "$(cat "$T/scn_bundle")" "$T/wt/build/linux/x64/release/bundle"
chk "side-B red linux: windows scenario still ran" "$(nb "$T/winlog" scenario)" 1

# Hardlink copy fails partway (fs.protected_hardlinks, files of another user): cp -al
# leaves linux-bundle with an empty lib/ and exits 1. The fallback must still give
# linux-bundle/barechat, never linux-bundle/bundle/barechat. A cp stub first in PATH
# simulates it; CPMODE=partial fails only -al, CPMODE=all fails every copy of the bundle.
mkdir -p "$T/stubbin"; REALCP="$(command -v cp)"
printf '#!/bin/sh\ncase "$1" in\n  -al) d=""; for a; do d="$a"; done; mkdir -p "$d/lib"; exit 1;;\nesac\nif [ "${CPMODE:-}" = all ]; then for a; do case "$a" in */release/bundle*) exit 1;; esac; done; fi\nexec "%s" "$@"\n' "$REALCP" > "$T/stubbin/cp"
chmod +x "$T/stubbin/cp"
printf 'echo lbuild >> "%s/llog"\nB="%s/wt/build/linux/x64/release/bundle"\nmkdir -p "$B/lib" "$B/data"\nprintf "#!/bin/sh\\n" > "$B/barechat"; chmod +x "$B/barechat"\necho x > "$B/lib/libx.so"; echo y > "$B/data/d.bin"\n' "$T" "$T" > "$T/lbuild2.sh"
rreset; export PB_WIN_BUNDLE_POLL=1 PB_WIN_BUNDLE_WAIT=30
SB3="$(newc lib/sideb3.dart)"; CPMODE=partial PATH="$T/stubbin:$PATH" bash "$SCRIPT"
LB3="$S/run-${SB3:0:12}/linux-bundle"
chk "side-B partial hardlink copy: barechat is directly in linux-bundle and executable" "$([ -x "$LB3/barechat" ] && echo yes || echo no)" yes
chk "side-B partial hardlink copy: no nested bundle/ directory" "$([ -e "$LB3/bundle" ] && echo yes || echo no)" no
chk "side-B partial hardlink copy: lib contents were copied" "$(cat "$LB3/lib/libx.so" 2>/dev/null)" x
chk "side-B partial hardlink copy: scenario got that copy" "$(cat "$T/scn_bundle")" "$LB3"
rreset
SB4="$(newc lib/sideb4.dart)"; CPMODE=all PATH="$T/stubbin:$PATH" bash "$SCRIPT"
chk "side-B both copies fail: no half-made linux-bundle is left" "$([ -e "$S/run-${SB4:0:12}/linux-bundle" ] && echo yes || echo no)" no
chk "side-B both copies fail: scenario falls back to the slot-tree path" "$(cat "$T/scn_bundle")" "$T/wt/build/linux/x64/release/bundle"
chk "side-B both copies fail: windows scenario still ran" "$(nb "$T/winlog" scenario)" 1

# The Windows guest build does not wait for the Linux bundle: the bundle is only the
# scenario's side B. The Linux stub ends only after the Windows build has run, so a
# wait placed before the build would stall it until the cap and lose the copy.
printf 'echo lbuild >> "%s/llog"\nfor i in $(seq 1 600); do [ -f "%s/win_built" ] && break; sleep 0.1; done\nmkdir -p "%s/wt/build/linux/x64/release/bundle"\n' "$T" "$T" "$T" > "$T/lbuild2.sh"
printf 'echo build >> "%s/winlog"\ntouch "%s/win_built"\n' "$T" "$T" > "$T/winbuild2.sh"
rreset; export PB_WIN_BUNDLE_POLL=1 PB_WIN_BUNDLE_WAIT=30
SB5="$(newc lib/sideb5.dart)"; PB_WIN_BUILD_CMD="bash $T/winbuild2.sh" bash "$SCRIPT"
chk "side-B: the windows build runs while linux is still building" "$(nb "$T/winlog" build):$(cat "$T/scn_bundle")" "1:$S/run-${SB5:0:12}/linux-bundle"
rm -f "$T/win_built"
unset PB_WIN_BUNDLE_POLL PB_WIN_BUNDLE_WAIT

finish
