#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_HEADLESS_BUDGET_TEST
# purpose: Guard the headless harness budget in push_build.sh: one default (PB_HEADLESS_TIMEOUT),
#   the timeout call and the FAIL note both take it from the one local, and it stays above the
#   core-tests limit HG_CORE_TESTS_TIMEOUT that headless_gate.sh applies inside it.
# intent: The full headless pass measured ~4180 s against a 3900 s budget: a green run was killed
#   and reported as a timeout, and the inner core-tests limit (4200 s) could never fire first to
#   name the part that hung. This test reads the script text, so a budget that silently drops back
#   or a second default fails here instead of in a night run.
# context: Reads only, runs nothing. Usage: test_push_build_headless_budget.sh [script]
#   (defaults to the push_build.sh next to this file; the gate is ../../scripts/headless_gate.sh).
# END_PUSH_BUILD_HEADLESS_BUDGET_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
GATE="$HERE/../../scripts/headless_gate.sh"
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
outer="$(sed -nE 's/.*PB_HEADLESS_TIMEOUT:-([0-9]+).*/\1/p' "$SCRIPT" | sort -u)"
inner="$(sed -nE 's/^[[:space:]]*HG_CORE_TESTS_TIMEOUT="\$\{HG_CORE_TESTS_TIMEOUT:-([0-9]+)\}".*/\1/p' "$GATE")"
chk "one default for the budget" "$(grep -c 'PB_HEADLESS_TIMEOUT:-' "$SCRIPT")" 1
chk "the timeout call uses it" "$(grep -cE 'timeout "\$budget" \$gate' "$SCRIPT")" 1
chk "the FAIL note uses it" "$(grep -cE 'timeout after \$\{budget\}s' "$SCRIPT")" 1
chk "the default is one number" "$(printf '%s' "$outer" | grep -c '^[0-9]\+$')" 1
chk "the default is above the core-tests limit" "$([ -n "$outer" ] && [ -n "$inner" ] && [ "$outer" -gt "$inner" ] && echo yes)" yes
if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
