#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_RUN_TOOL_TESTS
# Run the python tests of the tools under pytest, leaving no caches behind.
#
#   scripts/run_tool_tests.sh [pytest arguments and test paths...]
#
# With no arguments it runs tool/windows. Everything given is passed to pytest
# as is (test paths, -k, -x, ...). Runs pytest with PYTHONDONTWRITEBYTECODE=1
# and -p no:cacheprovider, so no __pycache__ or .pytest_cache appears in the
# tree. Prints the last line of the pytest summary and exits with pytest's own
# status. RUN_TOOL_TESTS_LOG (optional): file that receives the full output.
#
# Root: root-owned caches and files in a shared tree are the very thing this
# script is here to prevent, so when started as root it re-runs itself as the
# unprivileged user "agent" through sudo (keeping the environment, so variables
# set for the tests still reach them). If sudo is missing it refuses instead of
# running the tests as root.
set -euo pipefail

die() { printf '%s\n' "$*" >&2; exit 2; }

here="$(cd "$(dirname "$0")" && pwd -P)"
root="$(dirname "$here")"

# START_DROP_ROOT
if [ "$(id -u)" = 0 ] && [ -z "${RUN_TOOL_TESTS_DROPPED:-}" ]; then
  command -v sudo >/dev/null 2>&1 || die "run_tool_tests: started as root and sudo is not available; refusing to run tests as root"
  keep=()
  while IFS= read -r name; do
    case "$name" in
      HOME|USER|LOGNAME|SHELL|MAIL|PWD|OLDPWD|_|SUDO_*) ;;
      *) keep+=("$name=${!name}") ;;
    esac
  done < <(compgen -e)
  exec sudo -u agent -H env "${keep[@]}" RUN_TOOL_TESTS_DROPPED=1 "$0" "$@"
fi
# END_DROP_ROOT

# START_RUN_PYTEST
if [ "$#" -eq 0 ]; then
  set -- "$root/tool/windows"
fi
export PYTHONDONTWRITEBYTECODE=1

out="$(mktemp)"
trap 'rm -f "$out"' EXIT
rc=0
python3 -m pytest -p no:cacheprovider -q "$@" >"$out" 2>&1 || rc=$?
if [ -n "${RUN_TOOL_TESTS_LOG:-}" ]; then
  cp "$out" "$RUN_TOOL_TESTS_LOG"
fi
summary="$(grep -v '^[[:space:]]*$' "$out" | tail -n 1 || true)"
printf '%s\n' "${summary:-run_tool_tests: pytest printed nothing (exit $rc)}"
exit "$rc"
# END_RUN_PYTEST
# END_RUN_TOOL_TESTS
