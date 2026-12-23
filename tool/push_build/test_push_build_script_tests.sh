#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_SCRIPT_TESTS_TEST
# purpose: Check the script-tests stage of push_build.sh (<branch dir>/scripttests.line).
# intent: (a) a tree without the runner is off; (b) a green runner gives SCRIPTTESTS OK as the
#   sixth verdict3 row, with its log in the run directory; (c) a red file fails the run and the
#   row names it; (d) a run over the budget is FAIL, not green; (e) PB_SCRIPT_TESTS=0 leaves the
#   row off and never calls the runner.
# context: Usage: tool/push_build/test_push_build_script_tests.sh [script]   (a falsification
#   passes the unfixed copy). The runner is a stub committed into the fake tree; its behaviour
#   comes from a mode file. One summary line.
# END_PUSH_BUILD_SCRIPT_TESTS_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
TREE="$(git -C "$C" hash-object -t tree -w /dev/null)"
newm() { # commit $TREE on top of master
  local p n
  p="$(git -C "$C" rev-parse -q --verify refs/heads/master)" || p=""
  n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$TREE" ${p:+-p "$p"} -m "m $RANDOM")"
  git -C "$C" update-ref refs/heads/master "$n"
}
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '#!/bin/sh\necho "STAGE stub $1"\nexit 0\n' > "$T/pipe.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
printf 'echo "HEADLESS GATE: OK app=ok core=console:ok"\n' > "$T/hl.sh"
cat > "$T/runner.sh" <<EOF
#!/usr/bin/env bash
echo called >> "$T/called"
case "\$(cat "$T/mode" 2>/dev/null)" in
  red) echo "RED scripts/test_a.py rc=1"; echo "    boom"; echo "RED test/tool/test_b.py rc=2"; echo "script-tests: 3 files, 2 red"; exit 1;;
  slow) sleep 5;;
esac
echo "script-tests: 3 files, 0 red"
EOF
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" \
  PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok" \
  PB_REQUIRED_PLATFORMS=android PB_HEADLESS_CMD="sh $T/hl.sh" PB_HUBFIXTURE=0 PB_CONSOLE_FROM_SHA=0
unset PB_SCRIPT_TESTS PB_SCRIPT_TESTS_TIMEOUT
reset() { rm -f "$T/hub" "$T/called" "$T/mode"; }
line() { cat "$S/master/scripttests.line" 2>/dev/null; }
row6() { sed -n 6p "$S/master/verdict3" 2>/dev/null; }
tickres() { grep -E " (OK|FAIL|YELLOW) master " "$S/tick.log" | tail -1 | cut -d' ' -f2; }
newm; bash "$SCRIPT"   # baseline tick

# (a) no runner in the tree
reset; newm; bash "$SCRIPT"
chk "a: row off" "$(line | cut -d' ' -f1,2)" "SCRIPTTESTS off"
chk "a: run stays green" "$(tickres)" "OK"

blob="$(git -C "$C" hash-object -w "$T/runner.sh")"
sub="$(printf '100755 blob %s\trun_script_tests.sh\n' "$blob" | git -C "$C" mktree)"
TREE="$(printf '040000 tree %s\tscripts\n' "$sub" | git -C "$C" mktree)"

# (b) green runner
reset; newm; bash "$SCRIPT"
chk "b: row OK" "$(line | cut -d' ' -f1,2)" "SCRIPTTESTS OK"
chk "b: summary in row" "$(line | grep -c '3 files, 0 red')" 1
chk "b: runner called once" "$(cat "$T/called" 2>/dev/null | wc -l)" 1
chk "b: log in the run directory" "$(grep -c '^script-tests: ' "$S/master/scripttests/run.log" 2>/dev/null)" 1
chk "b: sixth verdict3 row" "$(row6 | cut -d' ' -f1,2)" "SCRIPTTESTS OK"
chk "b: note carries the row" "$(grep 'push_build verdict' "$T/hub" | grep -c 'SCRIPTTESTS OK')" 1
chk "b: run green" "$(tickres)" "OK"

# (c) red files
reset; echo red > "$T/mode"; newm; bash "$SCRIPT"
chk "c: row FAIL" "$(row6 | cut -d' ' -f1,2)" "SCRIPTTESTS FAIL"
chk "c: row names the files" "$(row6 | grep -c 'red=scripts/test_a.py,test/tool/test_b.py ')" 1
chk "c: run FAIL" "$(tickres)" "FAIL"
chk "c: note names the step" "$(grep 'push_build master .*: FAIL' "$T/hub" | grep -c 'scripttests:fail')" 1

# (d) over the budget
reset; echo slow > "$T/mode"; newm; PB_SCRIPT_TESTS_TIMEOUT=1 bash "$SCRIPT"
chk "d: row FAIL on timeout" "$(line | grep -c '^SCRIPTTESTS FAIL step=- timed out after 1s')" 1
chk "d: run FAIL" "$(tickres)" "FAIL"

# (e) disabled
reset; newm; PB_SCRIPT_TESTS=0 bash "$SCRIPT"
chk "e: row off" "$(line | cut -d' ' -f1,2)" "SCRIPTTESTS off"
chk "e: runner not called" "$(cat "$T/called" 2>/dev/null | wc -l)" 0

if [ "$fail" = 0 ]; then echo "test_push_build_script_tests: $total/$total ok"; else echo "test_push_build_script_tests: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
