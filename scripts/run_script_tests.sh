#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_AI_HEADER
# purpose: Run every script and tool test of the tree and print only the red ones.
# input: none; SCRIPT_TEST_JOBS (files at a time, default the core count),
#   SCRIPT_TEST_TIMEOUT (seconds per file, default 900).
# output: one "RED <file> rc=<n>" line per failing file, in the order of the file
#   list, followed by the tail of its output; a last line
#   "script-tests: <n> files, <m> red"; exit 1 if any red.
# context: files run side by side, each with a TMPDIR of its own that is removed
#   afterwards, so a test must keep what it writes under TMPDIR and take free
#   ports. A file with test functions and no `__main__` guard or bare `main()` is
#   a pytest module (python3 on it runs nothing and passes); everything else is a
#   program and runs under python3. Started with sh it re-runs itself in bash.
# END_AI_HEADER
if [ -z "${BASH_VERSION:-}" ] || shopt -oq posix; then exec bash "$0" "$@"; fi
set -u
export PYTHONDONTWRITEBYTECODE=1
limit="${SCRIPT_TEST_TIMEOUT:-900}"

# purpose: Run one test file; its output and exit code go to <work>/<n>.log, .rc.
# START_RUN_ONE
if [ "${1:-}" = --one ]; then
  work=$2 n=$3 f=$4
  if [[ $f == *.sh ]]; then
    cmd=(bash "$f")
  elif ! grep -qE '__main__|^main\(\)' "$f" && grep -qE '^[[:space:]]*def test_' "$f"; then
    cmd=(python3 -m pytest -p no:cacheprovider -q "$f")
  else
    cmd=(python3 "$f")
  fi
  mkdir "$work/$n"
  TMPDIR="$work/$n" timeout "$limit" "${cmd[@]}" >"$work/$n.log" 2>&1 </dev/null
  echo $? >"$work/$n.rc"
  chmod -R u+rwX "$work/$n" 2>/dev/null
  rm -rf "${work:?}/$n"
  exit 0
fi
# END_RUN_ONE

self="scripts/$(basename "${BASH_SOURCE[0]}")"
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 2
jobs="${SCRIPT_TEST_JOBS:-$(nproc 2>/dev/null || sysctl -n hw.ncpu)}"
work="$(mktemp -d "${TMPDIR:-/tmp}/st.XXXXXX")" || exit 2
trap 'rm -rf "$work"' EXIT

shopt -s nullglob
files=(scripts/test_*.py scripts/test_*.sh tool/scenario/test_*.py
       tool/scenario/test_*.sh test/tool/test_*.py)

for n in "${!files[@]}"; do printf '%s\0%s\0' "$n" "${files[n]}"; done |
  xargs -0 -n 2 -P "$jobs" bash "$self" --one "$work"

red=0
for n in "${!files[@]}"; do
  rc="$(cat "$work/$n.rc" 2>/dev/null || echo not-run)"
  if [ "$rc" != 0 ]; then
    red=$((red + 1))
    echo "RED ${files[n]} rc=$rc"
    tail -n 15 "$work/$n.log" 2>/dev/null | sed 's/^/    /'
  fi
done
echo "script-tests: ${#files[@]} files, $red red"
[ "$red" -eq 0 ]
