#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_WINDOWS_TEST
# purpose: Check the Windows step of push_build.sh with stubs for the guest ping, the guest
#   retention and the guest build. No guest is touched.
# intent: Covers: off by default; one master sha gives the Android verdict and a Windows line; the
#   guest agent restart runs after the ping, the prune after it and before the build; a silent guest
#   gives a FAIL line step=guest with a reason and no restart, no prune, no build, no reboot; a failed
#   agent restart gives FAIL step=agent-restart with its reason and no prune, no build, no scenario; a failed build names its step and reason; a failed
#   prune is named (prune=FAIL), the build still runs and the line is FAIL step=prune; the Android verdict stays OK in every
#   case; a red Android pipeline does not stop the Windows line; the script text has no reboot,
#   reset, destroy or shutdown of the guest.
# context: Usage: tool/push_build/test_push_build_windows.sh [script]   (defaults to the
#   push_build.sh next to this file; a falsification passes a mutated copy). One summary line.
# END_PUSH_BUILD_WINDOWS_TEST
set -u
# the test starts a newer tip while an older run waits for a lane; supersede is covered by test_push_build_supersede.sh
export PB_SUPERSEDE=0
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
newm() {
  local p t n
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then
    t="$(git -C "$C" rev-parse "$p^{tree}")"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "m $RANDOM")"
  else
    t="$(git -C "$C" hash-object -t tree -w /dev/null)"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -m root)"
  fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
printf '#!/bin/sh\n: > "$3/cores.done"\necho "STAGE stub $1"\nexit "$(cat "%s/android_rc" 2>/dev/null || echo 0)"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
# guest stubs: each logs its name to $T/winlog
printf 'echo ping >> "%s/winlog"\nif [ -f "%s/ping_fail" ]; then echo "virsh: timed out"; exit 1; fi\n' "$T" "$T" > "$T/ping.sh"
printf 'echo agent >> "%s/winlog"\nif [ -f "%s/agent_fail" ]; then echo "FAIL guest_agent_restart: QEMU-GA pid 4588 unchanged after 120s"; exit 1; fi\necho "OK guest_agent_restart: pid 1 -> 2 in 9s"\n' "$T" "$T" > "$T/agent.sh"
printf 'echo retention >> "%s/winlog"\n[ ! -f "%s/prune_fail" ]\n' "$T" "$T" > "$T/ret.sh"
printf 'echo wipe >> "%s/winlog"\n[ ! -f "%s/wipe_fail" ]\n' "$T" "$T" > "$T/wipe.sh"
printf 'echo bundle >> "%s/winlog"\nif [ -f "%s/bundle_gone" ]; then echo "missing: barechat.exe"; exit 1; fi\necho present\n' "$T" "$T" > "$T/bundle.sh"
printf 'echo build >> "%s/winlog"\nif [ -f "%s/build_fail" ]; then echo "FAIL guest_release: build.ps1 exited 1"; exit 1; fi\necho "OK guest_release: sha=abc zip=z sha256=00"\n' "$T" "$T" > "$T/winbuild.sh"
printf 'x\n' > "$T/stand.acc"   # stand accounts file stand-in; content is never read by the stubs
export STAND_ACCOUNTS_FILE="$T/stand.acc"
printf 'echo scenario >> "%s/winlog"\nprintf "%%s" "$STAND_HOMESERVER" > "%s/scn_hs"\nprintf "%%s" "$STAND_ACCOUNTS_FILE" > "%s/scn_acc"\nprintf "%%s" "$STAND_WIN_EXE_DIR" > "%s/scn_exe"\nprintf "%%s" "$STAND_LINUX_BUNDLE" > "%s/scn_bundle"\nm="$(cat "%s/scn_mode" 2>/dev/null || echo ok)"\ncase "$m" in ok) echo "OK sign-in"; echo "SCENARIO: OK steps=7/7"; exit 0;; silent) echo "SKIP media_send_voice reset failed after media_send_archive: guest_launch: virsh qemu-agent-command: error: Guest agent is not responding: Guest agent not available for now"; echo "SCENARIO: OK steps=5/7 skipped=1"; exit 0;; prepenv|loginenv) s=keep_awake; [ "$m" = prepenv ] || s=chat_open; echo "SCENARIO: FAIL step=$s env: Windows Settings window (SystemSettings) covers the guest session and could not be closed skipped=58 table=/x/scn/20261222T210121Z-3850535/steps.tsv"; exit 1;; fail) echo "SCENARIO: FAIL step=restart app did not return"; exit 1;; rcfail) echo "SCENARIO: OK steps=7/7"; exit 3;; none) echo "crashed"; exit 1;; esac\n' "$T" "$T" "$T" "$T" "$T" "$T" "$T" > "$T/winscn.sh"
printf 'echo guard >> "%s/winlog"\nprintf "%%s\\n" "$@" > "%s/guard_args"\nif [ -f "%s/guard_fail" ]; then echo "EXIT-GUARD FAIL round=1: barechat still running after 30s"; exit 1; fi\necho "EXIT-GUARD round=1 exit_s=1.0"\necho "EXIT-GUARD OK relaunch_rounds=2 max_exit_s=1.0"\n' "$T" "$T" "$T" > "$T/winguard.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_REQUIRED_PLATFORMS=android   # these checks look at the Windows step alone; the run status is in test_push_build_gate3.sh
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD="bash $T/agent.sh" PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD="bash $T/wipe.sh" PB_WIN_BUNDLE_CHECK_CMD="bash $T/bundle.sh" PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_SCENARIO_CMD="bash $T/winscn.sh" PB_WIN_EXIT_GUARD_CMD="bash $T/winguard.sh"
J="$S/journal.tsv"
# the Android row of the run's verdict3 (the journal status now covers all platforms)
verdict() { sed -n 1p "$S/master/verdict3" | cut -d' ' -f2; }
winlog() { [ -f "$T/winlog" ] && tr '\n' ' ' < "$T/winlog"; }
wline() { cut -d' ' -f1,2,3,4 "$S/master/windows.line"; }
reset() { rm -f "$T/winlog" "$T/hub" "$T/ping_fail" "$T/agent_fail" "$T/prune_fail" "$T/build_fail" "$T/android_rc" "$T/scn_mode" "$T/scn_bundle" "$T/guard_fail" "$T/guard_args"; }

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

# ---- build reuse (tool/ only) and Linux + Windows side by side --------------------------------
# a commit that adds one file at the given path on top of master's tree
newc() {
  local p t n b ix="$T/ix"
  p="$(git -C "$C" rev-parse refs/heads/master)"; b="$(printf '%s' "$RANDOM" | git -C "$C" hash-object -w --stdin)"
  rm -f "$ix"; GIT_INDEX_FILE="$ix" git -C "$C" read-tree "$p"
  GIT_INDEX_FILE="$ix" git -C "$C" update-index --add --cacheinfo "100644,$b,$1"
  t="$(GIT_INDEX_FILE="$ix" git -C "$C" write-tree)"
  n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "c $1")"
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
unset PB_PIPELINE_CMD; export PB_LINUX=1 PB_WINDOWS=1
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x PB_WIN_HOMESERVER=http://hs.example
mkdir -p "$T/bundle"; export PB_LINUX_BUNDLE="$T/bundle"
printf 'echo abuild >> "%s/alog"\necho apk > "$3/app-x86_64-release.apk"\necho apk > "$3/app-arm64-v8a-release.apk"\n' "$T" > "$T/abuild.sh"
printf 'echo ascn >> "%s/alog"\n' "$T" > "$T/ascn.sh"
printf 'echo lbuild >> "%s/llog"\n' "$T" > "$T/lbuild2.sh"
printf 'exec "$@"\n' > "$T/guard2.sh"
cat > "$T/fed2.sh" <<FEDEOF
echo "\$1" >> "$T/llog"
case "\$1" in
  run) sh "$T/par.sh" l w; echo "GATE=1 REPEAT=3 SCENARIO=OK steps=9 table=/x/scn-1/steps.tsv"; exit "\$(cat "$T/lrc" 2>/dev/null || echo 0)" ;;
esac
FEDEOF
printf 'sh "%s/par.sh" w l\nexec bash "%s/winscn.sh"\n' "$T" "$T" > "$T/winscn2.sh"
# the two lane stubs mark their own start and end in $T/par; each ends only after it saw the other
# one start (or gave up), so overlap of the two intervals is what shows they ran side by side
cat > "$T/par.sh" <<EOP
[ -f "$T/par_on" ] || exit 0
echo "\$1 start" >> "$T/par"; i=0
while ! grep -qx "\$2 start" "$T/par" && [ "\$i" -lt 1200 ]; do sleep 0.1; i=\$((i+1)); done
echo "\$1 end" >> "$T/par"
EOP
overlap() { awk '$2=="end" {e=1} $2=="start" {n++; if (e) late=1} END {print (n==2 && !late) ? "yes" : "no"}' "$T/par" 2>/dev/null; }
export PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/ascn.sh" PB_LINUX_BUILD_CMD="bash $T/lbuild2.sh" PB_LINUX_GUARD_CMD="bash $T/guard2.sh" PB_SPARE_CMD="bash $T/fed2.sh" PB_WIN_SCENARIO_CMD="bash $T/winscn2.sh"
rreset() { reset; rm -f "$T/alog" "$T/llog" "$T/par_on" "$T/par" "$T/lrc"; }
nb() { grep -c "^$2\$" "$1" 2>/dev/null || true; }
v3() { cat "$S/master/verdict3"; }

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

# the script never touches the guest's power
chk "no reboot/reset/destroy/shutdown of the guest in code" "$(grep -v '^ *#' "$SCRIPT" | grep -cE 'virsh.*(reset|destroy|shutdown|reboot)|[^t]reboot ')" 0

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
