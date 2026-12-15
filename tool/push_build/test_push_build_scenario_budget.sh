#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_SCENARIO_BUDGET_TEST
# purpose: Guard the scenario step budget in push_build.sh: the timeout on the Android scenario
#   line and on the Windows scenario line must both be 3600 s, and both finished scenarios must
#   write their budget note.
# intent: A full green Windows scenario measured 2218 s in the morning and over 2400 s in the
#   evening; with a 2400 s timeout the run was killed mid-step (signal 15, step=timeout) while
#   the scenario itself was green. This test reads the script text, so a budget that silently
#   drops back fails here instead of in a night run.
# context: Reads only, runs no scenario. Usage: test_push_build_scenario_budget.sh [script]
#   (defaults to the push_build.sh next to this file; a falsification passes a mutated copy).
# END_PUSH_BUILD_SCENARIO_BUDGET_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
budget() { # regex of the guarded line
  grep -E "$1" "$SCRIPT" | sed -nE 's/.*timeout ([0-9]+) .*/\1/p'
}
chk "android scenario timeout" "$(budget 'timeout [0-9]+ python3 tool/android_scenario/scenario\.py')" 3600
chk "windows scenario timeout" "$(budget 'timeout [0-9]+ \$\{PB_WIN_SCENARIO_CMD')" 3600
chk "android budget note" "$(grep -c 'scenario_budget_note "\$dir/scenario\.log"' "$SCRIPT")" 1
chk "windows budget note" "$(grep -c 'scenario_budget_note "\$wd/scenario\.log"' "$SCRIPT")" 1
if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
