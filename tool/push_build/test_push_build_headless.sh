#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_HEADLESS_TEST
# purpose: Check the fourth, informational HEADLESS row of the push_build verdict (<branch dir>/verdict3).
# intent: gate exit 0 gives HEADLESS OK as row 4; exit 1 gives HEADLESS FAIL while the run verdict and
#   the run FAIL (headless is a required part by default); a gate OK with a part that did not run
#   (core=skip) fails the run; PB_HEADLESS=0 gives HEADLESS off and the gate is never called, and off
#   fails the run too; a missing headless.line gives HEADLESS off; a timeout is FAIL. Only with headless
#   left out of PB_REQUIRED_PLATFORMS does the row stay informational. A SKIP step in the Android
#   scenario log names the step in the row; covered by a passing headless scenario the run is green, else
#   YELLOW (not checked), never FAIL.
# context: Usage: tool/push_build/test_push_build_headless.sh [script]. The gate is a stub
#   (PB_HEADLESS_CMD); no flutter, no device, no node is touched.
# END_PUSH_BUILD_HEADLESS_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
trap 'cp -r "$T/state" /var/tmp/barechat-test/hs_state 2>/dev/null; cp "$T/hub" /var/tmp/barechat-test/hs_hub 2>/dev/null; rm -rf "$T"' EXIT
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
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '#!/bin/sh\necho "STAGE stub $1"\nexit "$(cat "%s/android_rc" 2>/dev/null || echo 0)"\n' "$T" > "$T/pipe.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
printf 'exit 0\n' > "$T/lbuild.sh"; printf 'exec "$@"\n' > "$T/guard.sh"
printf 'case "$1" in run) echo "GATE=1 REPEAT=1 SCENARIO=OK steps=9 table=/x/scn-20260101-101010/steps.tsv";; esac\nexit 0\n' > "$T/fed.sh"
printf 'exit 0\n' > "$T/ping.sh"; printf 'exit 0\n' > "$T/ret.sh"
printf 'echo "OK guest_release: sha=abc"\n' > "$T/winbuild.sh"
printf 'echo "SCENARIO: OK steps=7/7"\n' > "$T/winscn.sh"
export PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX=1 PB_WINDOWS=1
printf 'x\n' > "$T/stand.acc"; export STAND_ACCOUNTS_FILE="$T/stand.acc"
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_EXIT_GUARD_CMD=true PB_WIN_SCENARIO_CMD="bash $T/winscn.sh"
# stub gate: marks the call, prints a verdict line, exits with the chosen code
cat > "$T/gate.sh" <<EOG
#!/bin/sh
echo called >> "$T/gate_called"
echo "HG_OUT=\$HG_OUT" > "$T/gate_env"
echo "args=\$*" > "$T/gate_args"
echo "some progress"
case "\$(cat "$T/gate_mode" 2>/dev/null || echo ok)" in
  ok) printf '00:01 +1: schema scenario register\n00:02 +2: schema scenario send-video-note\n' > "\$HG_OUT/app.log"
      echo "HEADLESS GATE: OK app=ok core=console:ok"; exit 0;;
  nonote) printf '00:01 +1: schema scenario register\n' > "\$HG_OUT/app.log"
      echo "HEADLESS GATE: OK app=ok core=console:ok"; exit 0;;
  partial) echo "HEADLESS GATE: OK app=ok core=skip:skip"; exit 0;;
  fail) echo "HEADLESS GATE: app FAIL Some tests failed"; exit 1;;
  failcov) printf '00:01 +1: schema scenario register\n00:02 +2: schema scenario send-video-note\n' > "\$HG_OUT/app.log"
      echo "HEADLESS GATE: app FAIL Some tests failed"; exit 1;;
  usage) echo "headless_gate: bad usage" >&2; exit 2;;
  slow) sleep 5; exit 0;;
esac
EOG
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_HEADLESS_CMD="sh $T/gate.sh"
unset PB_HEADLESS PB_HEADLESS_TIMEOUT BC_CONSOLE_BIN
reset() { rm -f "$T/hub" "$T/android_rc" "$T/gate_called" "$T/gate_env" "$T/gate_mode"; }
V="$S/master/verdict3"
row() { sed -n "$1p" "$V" | cut -d" " -f1,2; }
row4() { sed -n 4p "$V" | cut -d' ' -f1,2; }
tickres() { grep -E " (OK|FAIL|YELLOW) master " "$S/tick.log" | tail -1 | cut -d" " -f2; }
newm >/dev/null; bash "$SCRIPT"   # baseline tick

# (a) gate exit 0: five rows, the fourth is HEADLESS OK with the gate's last line
reset; newm >/dev/null; bash "$SCRIPT"
chk "a: five rows" "$(wc -l < "$V")" 5
chk "a: fourth row" "$(row4)" "HEADLESS OK"
chk "a: last gate line in the row" "$(sed -n 4p "$V" | grep -c 'HEADLESS GATE: OK app=ok')" 1
chk "a: gate ran once" "$(wc -l < "$T/gate_called")" 1
chk "a: HG_OUT is the branch dir headless" "$(cat "$T/gate_env")" "HG_OUT=$S/run-$(cut -c1-12 "$S/master/SHA")/headless"   # per-run directory since the parallel dispatcher
chk "a: hub note has the row" "$(grep 'push_build verdict' "$T/hub" | grep -c ' | HEADLESS OK')" 1
chk "a: first rows unchanged" "$(row 1)|$(row 2)|$(row 3)" "ANDROID OK|LINUX OK|WINDOWS OK"

# (b) gate exit 1: HEADLESS FAIL fails the run
reset; echo fail > "$T/gate_mode"; newm >/dev/null; bash "$SCRIPT"
chk "b: fourth row" "$(row4)" "HEADLESS FAIL"
chk "b: reason" "$(sed -n 4p "$V" | grep -c 'Some tests failed')" 1
chk "b: tick result FAIL" "$(tickres)" "FAIL"
chk "b: the hub run note names headless" "$(grep 'push_build master .*: FAIL' "$T/hub" | grep -c 'headless:fail')" 1
# the platform rows still decide: android red with headless OK stays FAIL
reset; echo 7 > "$T/android_rc"; newm >/dev/null; bash "$SCRIPT"
chk "b2: android red is FAIL with headless ok" "$(sed -n 1p "$V" | cut -d' ' -f1,2)|$(row4)" "ANDROID FAIL|HEADLESS OK"
chk "b2: tick says FAIL" "$(tickres)" "FAIL"

# gate exit 2: off, not FAIL
reset; echo usage > "$T/gate_mode"; newm >/dev/null; bash "$SCRIPT"
chk "exit2: off" "$(row4)" "HEADLESS off"
chk "exit2: off fails the run" "$(tickres)" "FAIL"

# timeout: FAIL with the word timeout
reset; echo slow > "$T/gate_mode"; export PB_HEADLESS_TIMEOUT=1; newm >/dev/null; bash "$SCRIPT"
chk "timeout: FAIL" "$(row4)" "HEADLESS FAIL"
chk "timeout: reason says timeout" "$(sed -n 4p "$V" | grep -c timeout)" 1
unset PB_HEADLESS_TIMEOUT

# (c) PB_HEADLESS=0: off, the gate is never called
reset; export PB_HEADLESS=0; newm >/dev/null; bash "$SCRIPT"
chk "c: row off" "$(row4)" "HEADLESS off"
chk "c: gate never called" "$(ls "$T/gate_called" 2>/dev/null | wc -l)" 0
chk "c: five rows" "$(wc -l < "$V")" 5
chk "c: off fails the run" "$(tickres)" "FAIL"
unset PB_HEADLESS

# (d) no headless.line (no stub, the build tree has no gate script): HEADLESS off
reset; unset PB_HEADLESS_CMD; newm >/dev/null; bash "$SCRIPT"
chk "d: row off" "$(row4)" "HEADLESS off"
chk "d: five rows" "$(wc -l < "$V")" 5
chk "d: gate never called" "$(ls "$T/gate_called" 2>/dev/null | wc -l)" 0
rm -f "$S/master/headless.line"; chk "d: line removed" "$(ls "$S/master/headless.line" 2>/dev/null | wc -l)" 0

# (e) an executable console without the stand env: the self-contained console part runs (--core console), with the app part
printf '#!/bin/sh\nexit 0\n' > "$T/con"; chmod +x "$T/con"
reset; rm -f "$T/gate_args"; newm >/dev/null
( export PB_HEADLESS_CMD="sh $T/gate.sh" BC_CONSOLE_BIN="$T/con" PB_CONSOLE_FROM_SHA=0; unset BARECHAT_HS WL_USER_A WL_USER_B; bash "$SCRIPT" )
chk "e: gate args without stand env" "$(cat "$T/gate_args")" "args=--core console --app run"
chk "e: fourth row" "$(row4)" "HEADLESS OK"
# (f) console plus the stand env: the same, the env changes nothing
reset; rm -f "$T/gate_args"; newm >/dev/null
( export PB_HEADLESS_CMD="sh $T/gate.sh" BC_CONSOLE_BIN="$T/con" PB_CONSOLE_FROM_SHA=0 BARECHAT_HS=http://hs.example WL_USER_A=a WL_USER_B=b; bash "$SCRIPT" )
chk "f: gate args with stand env" "$(cat "$T/gate_args")" "args=--core console --app run"

# (g) gate OK but its console part skipped (core=skip:skip): the run is not green
export PB_HEADLESS_CMD="sh $T/gate.sh"   # (d) unset it
reset; echo partial > "$T/gate_mode"; newm >/dev/null; bash "$SCRIPT"
chk "g: row OK as the gate says" "$(row4)" "HEADLESS OK"
chk "g: partial gate fails the run" "$(tickres)" "FAIL"
chk "g: the hub run note names it" "$(grep 'push_build master .*: FAIL' "$T/hub" | grep -c 'headless:part-skipped')" 1

# (h) headless left out of the required set: the row is informational again
reset; echo fail > "$T/gate_mode"; newm >/dev/null; ( export PB_REQUIRED_PLATFORMS=android,linux,windows; bash "$SCRIPT" )
chk "h: row FAIL" "$(row4)" "HEADLESS FAIL"
chk "h: not required, the run stays OK" "$(tickres)" "OK"

# (i) a SKIP step in the Android scenario log, no cover list: the row names it, the run is not checked
reset; newm >/dev/null
printf '#!/bin/sh\necho "STAGE stub $1"\nprintf "SKIP media_send_video_note camera unusable\\nSKIP register_accounts existing\\nSCENARIO: OK steps=9/9 skipped=2\\n" > "$3/scenario.log"\nexit 0\n' > "$T/pipe.sh"
bash "$SCRIPT"
chk "i: android row names the skipped steps" "$(sed -n 1p "$V" | grep -o 'skipped=[^ ]*')" "skipped=media_send_video_note+register_accounts"
chk "i: an uncovered skip is not green and not red" "$(tickres)" "YELLOW"
chk "i: the hub run note names them" "$(grep 'push_build master .*: YELLOW' "$T/hub" | grep -c 'Not checked: android:skip-media_send_video_note+register_accounts')" 1

# (j) the same skipped steps, each covered by a shared headless scenario that ran and passed in this
# run (cover list: platform, step, schema scenario): the row still names them, the run is green
printf 'android\tregister_accounts\tregister\nandroid\tmedia_send_video_note\tsend-video-note\n' > "$T/cover.tsv"
export PB_SKIP_COVERED="$T/cover.tsv"
reset; newm >/dev/null; bash "$SCRIPT"
chk "j: android row still names the skipped steps" "$(sed -n 1p "$V" | grep -o 'skipped=[^ ]*')" "skipped=media_send_video_note+register_accounts"
chk "j: steps covered by passing headless scenarios keep the run green" "$(tickres)" "OK"

# (k) the cover scenario of one step did not run (absent from the app log): that step fails the run
reset; newm >/dev/null; echo nonote > "$T/gate_mode"; bash "$SCRIPT"
chk "k: an uncovered step keeps the run from green, not red" "$(tickres)" "YELLOW"
chk "k: the note names only the uncovered step" "$(grep 'push_build master .*: YELLOW' "$T/hub" | grep -o 'android:skip-[^ ,.]*' | tail -1)" "android:skip-media_send_video_note"

# (m) the app part failed, but the covering scenarios ran and passed in its log: the android row
# keeps the note of the skipped steps and the run fails through the HEADLESS row, not android:skip-*
reset; newm >/dev/null; echo failcov > "$T/gate_mode"; bash "$SCRIPT"
chk "m: android row still names the skipped steps" "$(sed -n 1p "$V" | grep -o 'skipped=[^ ]*')" "skipped=media_send_video_note+register_accounts"
chk "m: a covered skip is not a run failure of its own" "$(grep 'push_build master .*: FAIL' "$T/hub" | grep -c 'android:skip-')" 0
chk "m: the run still fails through headless" "$(tickres)" "FAIL"

# (n) an uncovered skip next to a red headless run: red stays red
reset; newm >/dev/null; echo fail > "$T/gate_mode"; : > "$T/cover.tsv"; bash "$SCRIPT"
chk "n: a red next to an uncovered skip stays red" "$(tickres)" "FAIL"

# (l) a covered step with no step in the cover list for it (empty list): as in (i)
: > "$T/cover.tsv"; reset; newm >/dev/null; bash "$SCRIPT"
chk "l: empty cover list, not checked" "$(tickres)" "YELLOW"
unset PB_SKIP_COVERED

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
