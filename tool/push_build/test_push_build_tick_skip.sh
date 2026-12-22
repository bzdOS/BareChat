#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_TEST
# purpose: Check the skip policy of verdict3(): a skipped step (a "SKIP <step> <why>" line in a
#   scenario log) is not a failure. Covered by a shared headless scenario that ran and passed (the
#   real cover list) the run is green; not covered it is YELLOW "<platform>:skip-<step>", neither red
#   nor green; a red next to it stays red. A busy or silent stand is YELLOW too; already_done takes
#   the second YELLOW in a row as final.
# context: Usage: tool/push_build/test_push_build_tick_skip.sh [script] (falsify: pass the trunk script)
# END_PUSH_BUILD_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

say() { :; }
eval "$(sed -n '/^scn_skips()/,/^}/p' "$SCRIPT")"
eval "$(sed -n '/^skip_uncovered()/,/^}/p' "$SCRIPT")"
eval "$(sed -n '/^clean_step() /p' "$SCRIPT")"
eval "$(sed -n '/^required_set() /p' "$SCRIPT")"
eval "$(sed -n '/^verdict3()/,/^}/p' "$SCRIPT")"

D="$T/dir"; mkdir -p "$D/headless"
printf 'SKIP register_accounts existing\n' > "$D/scenario.log"
printf 'LINUX OK step=- rc=0\n' > "$D/linux.line"
printf 'WINDOWS OK step=- rc=0\n' > "$D/windows.line"
printf 'HEADLESS OK step=- rc=0\n' > "$D/headless.line"
PB_SKIP_COVERED="$HERE/skip_covered.tsv"; WT="$T"
run3() { verdict3 1234567890abcdef "$D" tk-0001 OK 0 -; }

# uncovered: the covering scenario did not run
: > "$D/headless/app.log"; run3
chk "uncovered skip: not red, not green" "$RUN_V $RUN_ST" "YELLOW android:skip-register_accounts"
chk "uncovered skip: row 1 names the step and stays ANDROID OK" "$(sed -n 1p "$D/verdict3" | grep -c '^ANDROID OK .*skipped=register_accounts$')" 1
# covered: it ran and passed
printf '00:01 +1: schema scenario register\n' > "$D/headless/app.log"; run3
chk "covered skip: green" "$RUN_V [$RUN_ST]" "OK []"
# a red next to it stays red, covered or not
printf 'LINUX FAIL step=run rc=1\n' > "$D/linux.line"; run3
chk "covered skip, red linux: red" "$RUN_V $RUN_ST" "FAIL linux:run"
: > "$D/headless/app.log"; run3
chk "uncovered skip, red linux: red" "$RUN_V $RUN_ST" "FAIL linux:run"
printf 'LINUX OK step=- rc=0\n' > "$D/linux.line"

# a silent stand is yellow: not red, not green; a second yellow in a row on the sha is final
rm -f "$D/scenario.log"
printf 'WINDOWS BUSY step=exit-guard stand silent: no answer\n' > "$D/windows.line"
export PB_REQUIRED_PLATFORMS=android,windows
verdict3 1234567890abcdef "$D" tk-0001 OK 0 -
chk "silent stand: status" "$RUN_V $RUN_ST" "YELLOW windows:stand silent"
printf 'WINDOWS BUSY step=busy\n' > "$D/windows.line"
verdict3 1234567890abcdef "$D" tk-0001 OK 0 -
chk "busy screen: status unchanged" "$RUN_V $RUN_ST" "YELLOW windows:busy"
printf 'LINUX FAIL step=run rc=1\n' > "$D/linux.line"
verdict3 1234567890abcdef "$D" tk-0001 OK 0 -
chk "yellow: a real failure elsewhere stays red" "$RUN_V $RUN_ST" "FAIL linux:run"
eval "$(sed -n '/^already_done()/,/^}/p' "$SCRIPT")"
enabled_set() { echo android; }
JOURNAL="$T/journal.tsv"
row() { printf 't\tabc\ttrunk\t%s\t1\ttk\trc=0\t-\t-\tplatforms=android\n' "$1" >> "$JOURNAL"; }
row YELLOW; already_done abc trunk; chk "one yellow run: runs again" "$?" 1
row YELLOW; already_done abc trunk; chk "second yellow in a row: final" "$?" 0

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
