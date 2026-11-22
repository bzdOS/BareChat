#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# Run flutter tests for given files at a git ref in the current tree, then go
# back to origin/master. Usage: scripts/run_tests_at.sh <git-ref> <test-file...>
# Wrap in the build slot: scripts/slot_run.sh --as <role> --note <what> -- scripts/run_tests_at.sh <ref> <files...>
set -u
[ $# -ge 2 ] || { echo "usage: run_tests_at.sh <git-ref> <test-file...>" >&2; exit 2; }
REF=$1; shift
PREP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/prepare_tree.sh"
LOG="${TMPDIR:-/tmp}/run_tests_at-$(date +%Y%m%d-%H%M%S)-$$.log"

git fetch origin >/dev/null 2>&1
git checkout --detach "$REF" >/dev/null 2>&1 || { echo "run_tests_at: cannot check out $REF"; exit 2; }
trap 'git checkout --detach origin/master >/dev/null 2>&1' EXIT

bash "$PREP" . || exit $?
flutter test "$@" > "$LOG" 2>&1
RC=$?

tr '\r' '\n' < "$LOG" | grep -E '\+[0-9]+( ~[0-9]+)?( -[0-9]+)?: (All tests passed|Some tests failed)' | tail -n 1
tr '\r' '\n' < "$LOG" | grep -E '\[E\]$' | sed -E 's/^[0-9:]+ [+~-][^:]*: //' | sort -u
echo "log: $LOG"
exit "$RC"
