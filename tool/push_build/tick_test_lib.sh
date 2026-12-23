#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TICK_TEST_LIB
# purpose: Common setup of test_push_build.sh and test_push_build_phase.sh: the temporary
#   directory, the check counter, the hub and memory stubs and the dispatcher's environment.
# intent: One place for the setup, so the files that run side by side cannot drift apart.
# context: Sourced, not run. The caller sets HERE to its own directory first; $1, when given, is the
#   push_build.sh under test. finish <label> prints the one summary line and sets the exit status.
# END_TICK_TEST_LIB
set -u
SCRIPT="${1:-$HERE/push_build.sh}"
T="${PB_KEEP:-$(mktemp -d)}"; mkdir -p "$T"; [ -n "${PB_KEEP:-}" ] || trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" = "$3" ]; then :; else fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
chmod +x "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_REQUIRED_PLATFORMS=android   # this suite is about the Android pipeline; platform gating is in test_push_build_gate3.sh
export PB_DEFAULT_TASK=tk-0001 PB_TASK_REGEX='tk-[0-9]{3,5}' PB_CANON="$T/canon.git" PB_STATE="$T/state" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="$T/pipe.sh" PB_HUB_CMD="$T/hubcap.sh" PB_MEMINFO="$T/mem.ok"

finish() {
  if [ "$fail" = 0 ]; then echo "$1: $total/$total ok"; else echo "$1: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
}
