#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_WINDOWS_GUEST_TEST
# purpose: Check how push_build.sh treats the guest: where the agent restart helper comes from, a
#   guest that stops answering or is not ready, and no power action on it.
# intent: Covers: the helper resolved from the checkout, not the tree under test; silent skips and
#   failed preparation are yellow and rerun once; the script never reboots the guest.
# context: Usage: tool/push_build/test_push_build_windows_guest.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
#   Shared setup: windows_test_lib.sh.
# END_PUSH_BUILD_WINDOWS_GUEST_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/windows_test_lib.sh"
lanes_setup

newm >/dev/null; bash "$SCRIPT"   # baseline

# the agent restart helper comes from the harness checkout, not from the tree under test
chk "agent restart helper is not looked up in the tree under test" "$(grep -v '^ *#' "$SCRIPT" | grep -c 'python3 tool/push_build/guest_agent_restart.py')" 0
chk "agent restart helper runs from the script's own directory" "$(grep -v '^ *#' "$SCRIPT" | grep -cF 'python3 "${SELF%/*}/guest_agent_restart.py"')" 1
# the dispatcher resolves the seam before copying itself into the state dir: the copy sits
# next to no helper, and the state path is symlinked, so the copy's own SELF%/* misses the file
chk "agent restart seam resolved in the dispatcher before the state-dir copy" "$(grep -v '^ *#' "$SCRIPT" | grep -cF 'export PB_WIN_AGENT_RESTART_CMD="${PB_WIN_AGENT_RESTART_CMD:-timeout 300 python3 ${SELF%/*}/guest_agent_restart.py}"')" 1

# behaviorally: a checkout copy of the script runs its agent-restart default against the
# helper of the checkout it was copied from, although the executed copy (state dir) has none
rreset; rm -f "$T/lbuild_fail"; mkdir -p "$T/harness/tool/push_build"
cp "$SCRIPT" "$T/harness/tool/push_build/push_build.sh"
# a python stub with the committed mode (no exec bit): the default must run it through python3
printf 'open("%s/winlog", "a").write("agent-default ")
print("OK guest_agent_restart: pid 1 -> 2 in 9s")
' "$T" > "$T/harness/tool/push_build/guest_agent_restart.py"
chmod 644 "$T/harness/tool/push_build/guest_agent_restart.py"
MD="$(newm)"
env -u PB_WIN_AGENT_RESTART_CMD PB_WIN_WIPE_CMD="true" bash "$T/harness/tool/push_build/push_build.sh"
chk "copy without a helper next to it still restarts the agent from the checkout" "$(winlog)" "ping agent-default retention build scenario guard "
chk "copy without a helper next to it: line OK" "$(wline)" "WINDOWS OK step=- prune=ok"
chk "copy without a helper next to it: verdict intact" "$(verdict "$MD")" OK
rm -rf "$T/harness"

# the guest stops answering mid-run: neither red nor green, and the same sha runs exactly once more
lastj() { tail -n 1 "$J" | cut -f4; }
reset; echo silent > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "silent skips: not checked although the scenario said OK" "$(wline)" "WINDOWS BUSY step=scenario-skip prune=ok"
chk "silent skips: run status" "$(lastj)" YELLOW
rm -f "$T/winlog"; bash "$SCRIPT"
chk "silent skips: one rerun of the same sha" "$(winlog | grep -c scenario)" 1
rm -f "$T/winlog"; bash "$SCRIPT"
chk "silent skips: no second rerun" "$(winlog)" ""
printf 'echo "EXIT-GUARD FAIL round=1: launch FAIL guest_launch: virsh qemu-agent-command: error: Guest agent is not responding: Guest agent not available for now"\nexit 1\n' > "$T/silentguard.sh"
reset; newm >/dev/null; PB_WIN_EXIT_GUARD_CMD="bash $T/silentguard.sh" bash "$SCRIPT"
chk "silent exit guard: not checked" "$(wline)" "WINDOWS BUSY step=exit-guard prune=ok"

# a preparation step that failed on the guest's own state ("env:") is yellow, any other step stays red
reset; echo prepenv > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "prep env: not checked, not red" "$(wline)" "WINDOWS BUSY step=keep_awake prune=ok"
chk "prep env: the row says why" "$(grep -c 'stand not ready: SCENARIO: FAIL step=keep_awake env: ' "$S/master/windows.line")" 1
chk "prep env: run status" "$(lastj)" YELLOW
rm -f "$T/winlog"; bash "$SCRIPT"
chk "prep env: one rerun of the same sha" "$(winlog | grep -c scenario)" 1
rm -f "$T/winlog"; bash "$SCRIPT"
chk "prep env: no second rerun" "$(winlog)" ""
reset; echo loginenv > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "env on a step that is not preparation stays red" "$(wline)" "WINDOWS FAIL step=chat_open prune=ok"

# the app data goes before the scenario; a folder that stays means no scenario, and not a red build
printf 'echo appreset >> "%s/winlog"\nif [ -f "%s/appreset_fail" ]; then echo "reset_app_data: the app data folder is still there after removal"; exit 1; fi\necho "reset_app_data: OK"\n' "$T" "$T" > "$T/appreset.sh"
export PB_WIN_RESET_CMD="bash $T/appreset.sh"
reset; newm >/dev/null; bash "$SCRIPT"
chk "app data is reset right before the scenario" "$(winlog | grep -c 'build appreset scenario')" 1
chk "app data reset: line OK" "$(wline)" "WINDOWS OK step=- prune=ok"
reset; : > "$T/appreset_fail"; newm >/dev/null; bash "$SCRIPT"
chk "refused reset: not checked, not red" "$(wline)" "WINDOWS BUSY step=reset_app prune=ok"
chk "refused reset: the scenario does not run" "$(winlog | grep -cE 'scenario|guard')" 0
chk "refused reset: the row says why" "$(grep -c 'SCENARIO: FAIL step=reset_app env: reset_app_data: the app data folder is still there' "$S/master/windows.line")" 1
rm -f "$T/appreset_fail"; export PB_WIN_RESET_CMD=true
chk "exactly the company and product folders are removed" "$(grep -cF "Join-Path \$prof[0].LocalPath 'AppData\\Roaming\\Contributors to BareChat\\BareChat'" "$SCRIPT")" 1

# the script never touches the guest's power
chk "no reboot/reset/destroy/shutdown of the guest in code" "$(grep -v '^ *#' "$SCRIPT" | grep -cE 'virsh.*(reset|destroy|shutdown|reboot)|[^t]reboot ')" 0

finish
