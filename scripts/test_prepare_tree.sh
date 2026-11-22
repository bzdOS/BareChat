#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_TEST_PREPARE_TREE
# purpose: Prove scripts/prepare_tree.sh and scripts/run_tests_at.sh generate
#   lib/l10n before testing, and that a generator failure is not swallowed. A fake
#   flutter in PATH stands in for the real one.
# input: none.
# output: PASS/FAIL lines and `RESULT: FAIL n of N` or `RESULT: PASS N of N`.
# sideEffects: temp directory, removed at exit.
# END_TEST_PREPARE_TREE
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
total=0; failed=0
check() { total=$((total+1)); if [ "$2" -eq 0 ]; then echo "PASS $1"; else echo "FAIL $1"; failed=$((failed+1)); fi; }

fb="$work/fakebin"; mkdir "$fb"
printf '#!/bin/sh\ncase "$1" in\n gen-l10n) [ "${FAKE_FLUTTER_RC:-0}" = 0 ] || exit "$FAKE_FLUTTER_RC"; mkdir -p lib/l10n && echo gen > lib/l10n/l10n.dart ;;\n test) echo "00:01 +1: All tests passed!"; [ -f lib/l10n/l10n.dart ] || exit 9 ;;\n *) exit 3 ;;\nesac\n' > "$fb/flutter"
chmod +x "$fb/flutter"

# prepare_tree.sh on its own
t1="$work/t1"; mkdir "$t1"; : > "$t1/l10n.yaml"
PATH="$fb:$PATH" bash "$here/prepare_tree.sh" "$t1" >/dev/null 2>&1; rc=$?
check "prepare: rc 0" "$rc"
check "prepare: lib/l10n/l10n.dart exists" "$([ -f "$t1/lib/l10n/l10n.dart" ]; echo $?)"
t2="$work/t2"; mkdir "$t2"
PATH="$fb:$PATH" bash "$here/prepare_tree.sh" "$t2" >/dev/null 2>&1; rc=$?
check "prepare: tree without l10n.yaml is left alone" "$([ "$rc" = 0 ] && [ ! -e "$t2/lib" ]; echo $?)"
FAKE_FLUTTER_RC=4 PATH="$fb:$PATH" bash "$here/prepare_tree.sh" "$t1" >/dev/null 2>&1; rc=$?
check "prepare: generator rc is passed on" "$([ "$rc" = 4 ]; echo $?)"

# run_tests_at.sh in a scratch clone: origin, then a ref without lib/l10n
git init -q --bare "$work/origin.git"
git init -q "$work/w"; : > "$work/w/l10n.yaml"; git -C "$work/w" add l10n.yaml
git -C "$work/w" -c user.name=t -c user.email=t@example.invalid commit -q -m init
git -C "$work/w" push -q "$work/origin.git" HEAD:refs/heads/master
git clone -q "$work/origin.git" "$work/c" 2>/dev/null
( cd "$work/c" && PATH="$fb:$PATH" bash "$here/run_tests_at.sh" origin/master some_test.dart > "$work/out" 2>&1 ); rc=$?
check "run_tests_at: tests ran after generation" "$([ "$rc" = 0 ] && grep -q 'All tests passed' "$work/out"; echo $?)"
check "run_tests_at: lib/l10n/l10n.dart exists" "$([ -f "$work/c/lib/l10n/l10n.dart" ]; echo $?)"
rm -rf "$work/c/lib"
( cd "$work/c" && FAKE_FLUTTER_RC=4 PATH="$fb:$PATH" bash "$here/run_tests_at.sh" origin/master some_test.dart > "$work/out" 2>&1 ); rc=$?
check "run_tests_at: generator failure is not swallowed" "$([ "$rc" = 4 ] && ! grep -q 'All tests passed' "$work/out"; echo $?)"

if [ "$failed" -eq 0 ]; then echo "RESULT: PASS $total of $total"; else echo "RESULT: FAIL $failed of $total"; fi
[ "$failed" -eq 0 ]
