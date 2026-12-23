#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_WINDOWS_TEST
# purpose: Check the Windows step of push_build.sh with stubs for the guest ping, the guest
#   retention and the guest build. No guest is touched.
# intent: Covers: off by default; one master sha gives the Android verdict and a Windows line; the
#   guest agent restart runs after the ping, the prune after it and before the build; the stand
#   accounts file and homeserver; a silent guest gives a BUSY line step=guest and nothing else
#   touched; a failed agent restart, build, scenario, exit guard or prune is a FAIL line with its
#   step; a red Android pipeline does not stop the Windows line; a guest screen that is not the
#   expected one is a FAIL step=screen line and the scenario is not run (the step with a stub, the
#   screen function itself with a stand-in for guest_input).
# context: Usage: tool/push_build/test_push_build_windows.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
#   Shared setup: windows_test_lib.sh.
# END_PUSH_BUILD_WINDOWS_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/windows_test_lib.sh"

newm >/dev/null; bash "$SCRIPT"   # baseline

reset; M1="$(newm)"; unset PB_WINDOWS
bash "$SCRIPT"
chk "off: Android verdict" "$(verdict "$M1")" OK
chk "off: guest stubs not called" "$(winlog)" ""
chk "off: no windows line" "$(ls "$S"/master/windows.line 2>/dev/null | wc -l)" 0

export PB_WINDOWS=1
reset; M2="$(newm)"
bash "$SCRIPT"
chk "on: Android verdict" "$(verdict "$M2")" OK
chk "on: ping, agent restart, prune, wipe, build, then scenario" "$(winlog)" "ping agent retention wipe build scenario guard "
chk "on: windows line" "$(wline)" "WINDOWS OK step=- prune=ok"
chk "on: line carries the scenario result" "$(grep -c 'scenario=OK steps=7/7' "$S/master/windows.line")" 1
chk "on: scenario log carries the step budget" "$(grep -cE '^scenario [0-9]+s of 3600s budget$' "$S/master/windows/scenario.log")" 1
chk "on: verdict3 row carries it" "$(sed -n 3p "$S/master/verdict3" | grep -c 'scenario=OK steps=7/7')" 1
chk "on: android row unchanged" "$(sed -n 1p "$S/master/verdict3" | cut -d' ' -f1,2)" "ANDROID OK"
chk "on: no linux line" "$(ls "$S"/master/linux.line 2>/dev/null | wc -l)" 0
chk "on: hub note" "$(grep -c 'push_build windows .*: OK' "$T/hub")" 1
chk "on: scenario got the configured stand accounts file, not a per-build one" "$(cat "$T/scn_acc")" "$T/stand.acc"
chk "on: scenario runs the app from the E: build dir by default" "$(cat "$T/scn_exe")" 'E:\bc-gb\build\windows\x64\runner\Release'
chk "on: linux off: scenario reads the slot-tree bundle path" "$(cat "$T/scn_bundle")" "$T/wt/build/linux/x64/release/bundle"
chk "on: exit guard got the E: exe, the timeout and the rounds" "$(tr '\n' ' ' < "$T/guard_args")" '--exe E:\bc-gb\build\windows\x64\runner\Release\barechat.exe --exit-timeout 30 --rounds 2 '

# no stand accounts file: early red line with the reason, the scenario is never run
reset; rm -f "$T/scn_acc"; newm >/dev/null; STAND_ACCOUNTS_FILE= bash "$SCRIPT"
chk "unset accounts: step=accounts" "$(cut -d' ' -f2,3 "$S/master/windows.line")" "FAIL step=accounts"
chk "unset accounts: reason" "$(grep -c 'stand accounts file not configured' "$S/master/windows.line")" 1
chk "unset accounts: scenario not run" "$(winlog)" ""
chk "unset accounts: scenario stub never saw a file" "$(ls "$T/scn_acc" 2>/dev/null | wc -l)" 0
reset; newm >/dev/null; STAND_ACCOUNTS_FILE="$T/nonexistent.acc" bash "$SCRIPT"
chk "unreadable accounts: step=accounts" "$(cut -d' ' -f2,3 "$S/master/windows.line")" "FAIL step=accounts"
chk "unreadable accounts: reason" "$(grep -c 'stand accounts file not readable' "$S/master/windows.line")" 1
chk "unreadable accounts: scenario not run" "$(winlog)" ""

# homeserver the scenario types into the guest app: PB_WIN_HOMESERVER wins, loopback is refused early
reset; rm -f "$T/scn_hs"; newm >/dev/null
PB_HOMESERVER=http://127.0.0.1:18449 PB_WIN_HOMESERVER=http://hs.example:8008 bash "$SCRIPT"
chk "win homeserver: PB_WIN_HOMESERVER wins" "$(cat "$T/scn_hs" 2>/dev/null)" "http://hs.example:8008"
chk "win homeserver: line OK" "$(wline)" "WINDOWS OK step=- prune=ok"
reset; rm -f "$T/scn_hs"; newm >/dev/null
PB_HOMESERVER=http://hs.example:8449 bash "$SCRIPT"
chk "win homeserver: falls back to PB_HOMESERVER" "$(cat "$T/scn_hs" 2>/dev/null)" "http://hs.example:8449"
for lb in http://127.0.0.1:18449 http://localhost:8008 http://[::1]:8008 http://127.1.2.3/; do
  reset; rm -f "$T/scn_hs"; newm >/dev/null
  PB_HOMESERVER="$lb" bash "$SCRIPT"
  chk "loopback $lb: step=homeserver" "$(cut -d' ' -f2,3 "$S/master/windows.line")" "FAIL step=homeserver"
  chk "loopback $lb: reason" "$(grep -c 'host-loopback address, unreachable from the guest; set PB_WIN_HOMESERVER' "$S/master/windows.line")" 1
  chk "loopback $lb: no guest stub called" "$(winlog)" ""
done
reset; newm >/dev/null
PB_HOMESERVER=http://hs.example:8449 PB_WIN_HOMESERVER=http://localhost:1 bash "$SCRIPT"
chk "loopback PB_WIN_HOMESERVER refused even with good PB_HOMESERVER" "$(cut -d' ' -f2,3 "$S/master/windows.line")" "FAIL step=homeserver"
reset; newm >/dev/null
PB_HOMESERVER=http://127.0.0.1:18449 PB_WIN_HOMESERVER=http://hs.example:8008 bash "$SCRIPT"
chk "loopback PB_HOMESERVER ok when PB_WIN_HOMESERVER is set" "$(winlog)" "ping agent retention wipe build scenario guard "

# a silent guest: red line with the reason, nothing else touched
reset; : > "$T/ping_fail"; M3="$(newm)"
bash "$SCRIPT"
chk "silent guest: Android verdict intact" "$(verdict "$M3")" OK
chk "silent guest: not checked, step=guest" "$(wline)" "WINDOWS BUSY step=guest prune=ok"
chk "silent guest: reason says not rebooted" "$(grep -c 'not rebooted' "$S/master/windows.line")" 1
chk "silent guest: no restart, no prune, no build" "$(winlog)" "ping "

# the agent restart failed: the line names it with the restart's own reason, nothing else touches the guest
reset; : > "$T/agent_fail"; MA="$(newm)"
bash "$SCRIPT"
chk "agent restart fail: Android verdict intact" "$(verdict "$MA")" OK
chk "agent restart fail: FAIL step=agent-restart" "$(wline)" "WINDOWS FAIL step=agent-restart prune=ok"
chk "agent restart fail: reason from the restart line" "$(grep -c 'QEMU-GA pid 4588 unchanged' "$S/master/windows.line")" 1
chk "agent restart fail: no prune, no build, no scenario" "$(winlog)" "ping agent "
chk "agent restart log kept" "$(grep -c '^FAIL guest_agent_restart' "$S/master/windows/agent-restart.log")" 1

# a failed build
reset; : > "$T/build_fail"; M4="$(newm)"
bash "$SCRIPT"
chk "build fail: Android verdict intact" "$(verdict "$M4")" OK
chk "build fail: FAIL step=build" "$(wline)" "WINDOWS FAIL step=build prune=ok"
chk "build fail: reason from the build's last line" "$(grep -c 'build.ps1 exited 1' "$S/master/windows.line")" 1

# scenario failures
reset; echo fail > "$T/scn_mode"; M7="$(newm)"
bash "$SCRIPT"
chk "scenario fail: Android verdict intact" "$(verdict "$M7")" OK
chk "scenario fail: WINDOWS FAIL with its step" "$(wline)" "WINDOWS FAIL step=restart prune=ok"
chk "scenario fail: verdict3 row says step" "$(sed -n 3p "$S/master/verdict3" | grep -c 'FAIL step=restart')" 1
chk "scenario fail: tick still ran, no other line" "$(ls "$S"/master/linux.line 2>/dev/null | wc -l)" 0
reset; echo none > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "no SCENARIO line: FAIL step=scenario-noline" "$(wline)" "WINDOWS FAIL step=scenario-noline prune=ok"
reset; echo rcfail > "$T/scn_mode"; newm >/dev/null; bash "$SCRIPT"
chk "OK line but nonzero rc: FAIL" "$(wline)" "WINDOWS FAIL step=scenario-rc prune=ok"
reset; : > "$T/build_fail"; newm >/dev/null; bash "$SCRIPT"
chk "build fail: scenario not run" "$(winlog)" "ping agent retention wipe build "

# the desktop exit guard: a red guard is a named step with its own verdict line
reset; : > "$T/guard_fail"; MEG="$(newm)"
bash "$SCRIPT"
chk "exit guard fail: Android verdict intact" "$(verdict "$MEG")" OK
chk "exit guard fail: FAIL step=exit-guard" "$(wline)" "WINDOWS FAIL step=exit-guard prune=ok"
chk "exit guard fail: reason from the guard line" "$(grep -c 'EXIT-GUARD FAIL round=1' "$S/master/windows.line")" 1
chk "exit guard fail: log kept" "$(grep -c 'EXIT-GUARD FAIL' "$S/master/windows/exit-guard.log")" 1

# a failed prune does not stop the build and is named
reset; : > "$T/prune_fail"; M5="$(newm)"
bash "$SCRIPT"
chk "prune fail: build still ran" "$(winlog)" "ping agent retention wipe build scenario guard "
chk "prune fail: the line is FAIL step=prune" "$(wline)" "WINDOWS FAIL step=prune prune=FAIL"

# Android red does not stop Windows
reset; echo 1 > "$T/android_rc"; M6="$(newm)"
bash "$SCRIPT"
chk "android red: verdict FAIL" "$(verdict "$M6")" FAIL
chk "android red: Windows ran" "$(winlog)" "ping agent retention wipe build scenario guard "

# the guest screen before the scenario (PB_WIN_SCREEN_CMD): a screen that cannot be brought to the
# expected one is a named red step, not a scenario run on it
printf 'echo screen >> "%s/winlog"\nif [ -f "%s/screen_bad" ]; then echo "стенд: экран не тот: 1024x768 dpi 96 (нужно 1280x720 dpi 96), set=-2"; exit 1; fi\necho "screen before=1280x720 set=no now=1280x720 dpi=96"\n' "$T" "$T" > "$T/screen.sh"
export PB_WIN_SCREEN_CMD="bash $T/screen.sh"
reset; rm -f "$T/screen_bad"; newm >/dev/null; bash "$SCRIPT"
chk "screen ok: after the build, before the scenario" "$(winlog)" "ping agent retention wipe build screen scenario guard "
chk "screen ok: line OK" "$(wline)" "WINDOWS OK step=- prune=ok"
reset; : > "$T/screen_bad"; newm >/dev/null; bash "$SCRIPT"
chk "wrong screen: scenario and guard not run" "$(winlog)" "ping agent retention wipe build screen "
chk "wrong screen: FAIL step=screen" "$(wline)" "WINDOWS FAIL step=screen prune=ok"
chk "wrong screen: reason" "$(grep -c 'стенд: экран не тот: 1024x768' "$S/master/windows.line")" 1
unset PB_WIN_SCREEN_CMD

# the screen function itself, with a stand-in guest_input that records the script and answers $T/scr_report
W="$T/fnwt"; mkdir -p "$W/tool/windows"
cat > "$W/tool/windows/guest_input.py" <<PYEOF
def run_session1_text(script):
    open('$T/scr_ps', 'w').write(script)
    answer = open('$T/scr_report', encoding='utf-8').read()
    if answer.startswith('raise '):
        raise RuntimeError(answer[6:])
    return 0, answer
PYEOF
screen_fn() { # report -> "<rc> <last line>"
  local out rc
  printf '%s\n' "$1" > "$T/scr_report"; rm -f "$T/scr_ps"
  out="$(cd "$W" && WIN_SCREEN_SIZE=1280x720 WIN_SCREEN_DPI=96 bash -c "$(sed -n '/^win_screen_ensure() {/,/^PY$/p' "$SCRIPT")
}; win_screen_ensure")"; rc=$?
  printf '%s %s' "$rc" "$(printf '%s\n' "$out" | tail -1)"
}
chk "screen fn: already right" "$(screen_fn 'screen before=1280x720 set=no now=1280x720 dpi=96')" "0 screen before=1280x720 set=no now=1280x720 dpi=96"
chk "screen fn: the guest script asks for the expected size" "$(grep -c '\[Scr\]::Set(1280, 720)' "$T/scr_ps")" 1
chk "screen fn: another size set back" "$(screen_fn 'screen before=1024x768 set=0 now=1280x720 dpi=96')" "0 screen before=1024x768 set=0 now=1280x720 dpi=96"
chk "screen fn: the set did not take" "$(screen_fn 'screen before=1024x768 set=-2 now=1024x768 dpi=96')" "1 стенд: экран не тот: 1024x768 dpi 96 (нужно 1280x720 dpi 96), set=-2"
chk "screen fn: another scale" "$(screen_fn 'screen before=1280x720 set=no now=1280x720 dpi=144')" "1 стенд: экран не тот: 1280x720 dpi 144 (нужно 1280x720 dpi 96), set=no"
chk "screen fn: no screen line" "$(screen_fn 'Add-Type : error')" "1 стенд: экран не тот: ? dpi ? (нужно 1280x720 dpi 96), set=?"
chk "screen fn: the guest call failed, its words kept for win_silent" "$(screen_fn 'raise qemu-agent-command: Guest agent is not responding')" "1 стенд: экран не тот: не прочитан: qemu-agent-command: Guest agent is not responding"

finish
