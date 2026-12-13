#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_LINE_LABEL_TEST
# purpose: Check that a run is labelled with the line it watches (PB_WATCH_REF), not with "master".
# intent: The journal row, the hub run note and already_done read the run's branch label. With a
#   fixed "master" a run of integration/trunk became a master row: the master line counted a trunk
#   commit as its own verdict, and the trunk line never found its row and built the same tip again
#   on every tick. A trunk tip gives one "trunk" row and one run; a second tick builds nothing; a
#   master tip still gives a "master" row.
# context: Usage: tool/push_build/test_push_build_line_label.sh [script]. The pipeline is a stub
#   (PB_PIPELINE_CMD); no flutter, no device, no node is touched.
# END_PUSH_BUILD_LINE_LABEL_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
newc() { # ref: a new commit on ref (created from master when missing); prints its sha
  local p t n
  p="$(git -C "$C" rev-parse -q --verify "$1" || git -C "$C" rev-parse -q --verify refs/heads/master)"
  if [ -n "$p" ]; then
    t="$(git -C "$C" rev-parse "$p^{tree}")"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "c $RANDOM")"
  else
    t="$(git -C "$C" hash-object -t tree -w /dev/null)"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -m root)"
  fi
  git -C "$C" update-ref "$1" "$n"; printf '%s' "$n"
}
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '#!/bin/sh\necho run >> "%s/pipe_calls"\necho "STAGE stub $1"\nexit 0\n' "$T" > "$T/pipe.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
printf 'x\n' > "$T/stand.acc"; export STAND_ACCOUNTS_FILE="$T/stand.acc"
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_LINUX=0 PB_WINDOWS=0 PB_HEADLESS=0 PB_REQUIRED_PLATFORMS=android
J="$S/journal.tsv"
# a tick that never ends (it builds the same tip again and again) is cut and the checks below fail
tick() { PB_WATCH_REF="$1" timeout "${PB_TEST_TICK_SEC:-120}" bash "$SCRIPT"; }
calls() { wc -l < "$T/pipe_calls" 2>/dev/null | tr -d ' ' || echo 0; }

newc refs/heads/master >/dev/null
tick refs/heads/master   # baseline tick: records the master tip, builds nothing

# (a) a trunk tip: one run, its row and its hub note say trunk, no master row for it
tt="$(newc refs/heads/integration/trunk)"
tick refs/heads/integration/trunk
chk "a: the trunk tip ran once" "$(calls)" 1
chk "a: its journal row is a trunk row" "$(awk -F'\t' -v s="$tt" '$2==s && $4=="OK" {print $3}' "$J")" "trunk"
chk "a: no master row for the trunk commit" "$(awk -F'\t' -v s="$tt" '$2==s && $3=="master"' "$J" | wc -l | tr -d ' ')" 0
chk "a: the hub note names the trunk line" "$(grep -c "push_build trunk ${tt:0:12}: OK" "$T/hub")" 1

# (b) the next trunk tick finds that row: the same tip is not built again
tick refs/heads/integration/trunk
chk "b: the trunk tip is not built again" "$(calls)" 1

# (c) a master tip still gives a master row
mt="$(newc refs/heads/master)"
tick refs/heads/master
chk "c: the master tip ran" "$(calls)" 2
chk "c: its journal row is a master row" "$(awk -F'\t' -v s="$mt" '$2==s && $4=="OK" {print $3}' "$J")" "master"

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
