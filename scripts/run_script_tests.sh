#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Run every script and tool test of the tree and print only the red ones.
# input: none; SCRIPT_TEST_TIMEOUT (seconds per file, default 900).
# output: one "RED <file> rc=<n>" line per failing file, followed by the tail of
#   its output; a last line "script-tests: <n> files, <m> red"; exit 1 if any red.
# context: files run one by one. A file with test functions and no `__main__`
#   guard or bare `main()` is a pytest module (python3 on it runs nothing and
#   passes); everything else is a program and runs under python3.
# END_AI_HEADER
set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
export PYTHONDONTWRITEBYTECODE=1
limit="${SCRIPT_TEST_TIMEOUT:-900}"
log="$(mktemp)"
trap 'rm -f "$log"' EXIT

shopt -s nullglob
total=0 red=0
for f in scripts/test_*.py scripts/test_*.sh tool/scenario/test_*.py \
         tool/scenario/test_*.sh test/tool/test_*.py; do
  total=$((total + 1))
  if [[ $f == *.sh ]]; then
    cmd=(bash "$f")
  elif ! grep -qE '__main__|^main\(\)' "$f" && grep -qE '^[[:space:]]*def test_' "$f"; then
    cmd=(python3 -m pytest -p no:cacheprovider -q "$f")
  else
    cmd=(python3 "$f")
  fi
  timeout "$limit" "${cmd[@]}" >"$log" 2>&1 </dev/null
  rc=$?
  if [ "$rc" -ne 0 ]; then
    red=$((red + 1))
    echo "RED $f rc=$rc"
    tail -n 15 "$log" | sed 's/^/    /'
  fi
done
echo "script-tests: $total files, $red red"
[ "$red" -eq 0 ]
