#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# One-command trunk/tag gate: the headless schema run (no display, no OCR).
# Usage: scripts/headless_gate.sh [--core model|console|skip] [--app run|skip]
# Last stdout line is the single verdict: "HEADLESS GATE: OK ..." or "... FAIL ...".
# Exit: 0 OK, 1 FAIL, 2 usage error or missing console env.
# Env: HG_FLUTTER (flutter), HG_PYTHON (python3), HG_OUT (log dir),
#      BC_CONSOLE_BIN, BARECHAT_HS, WL_USER_A, WL_USER_B (console core only).
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HG_FLUTTER="${HG_FLUTTER:-flutter}"
HG_PYTHON="${HG_PYTHON:-python3}"

# purpose: print a usage error to stderr and exit 2.
# intent: bad arguments or env must never look like a gate verdict.
usage_error() {
  echo "headless_gate: $1" >&2
  echo "usage: scripts/headless_gate.sh [--core model|console|skip] [--app run|skip]" >&2
  exit 2
}

# purpose: build the optional low-priority command prefix.
# intent: heavy runs must not starve the shared host.
set_prefix() {
  PREFIX=()
  command -v nice >/dev/null 2>&1 && PREFIX+=(nice -n 19)
  command -v ionice >/dev/null 2>&1 && PREFIX+=(ionice -c3)
}

# purpose: list the console env variables once.
# intent: the strict check and the silent probe must see the same set.
CONSOLE_ENV_VARS="BARECHAT_HS WL_USER_A WL_USER_B BC_CONSOLE_BIN"

# purpose: parse arguments and pick the core driver default.
# intent: console only when the full console env is present, else skip the core part:
# the offline model driver does not know the backend steps of the newer scenarios,
# and the app part already runs every scenario offline. model stays opt-in.
parse_args() {
  CORE=""
  APP=run
  while [ $# -gt 0 ]; do
    case "$1" in
      --core) [ $# -ge 2 ] || usage_error "--core needs a value"; CORE="$2"; shift 2 ;;
      --app) [ $# -ge 2 ] || usage_error "--app needs a value"; APP="$2"; shift 2 ;;
      *) usage_error "unknown argument: $1" ;;
    esac
  done
  if [ -z "$CORE" ]; then
    # intent: push_build always exports BC_CONSOLE_BIN (the shipped console), so the
    # executable alone must not pull console in: without the HS and accounts the
    # auto-picked core degrades to skip, not to a usage error.
    if [ -x "${BC_CONSOLE_BIN:-}" ] && console_env_ok; then CORE=console; else CORE=skip; fi
  fi
  case "$CORE" in model | console | skip) ;; *) usage_error "bad --core value" ;; esac
  case "$APP" in run | skip) ;; *) usage_error "bad --app value" ;; esac
}

# purpose: require the console env variables by name.
# intent: report only the NAME of a missing variable, never any value.
check_console_env() {
  local v
  for v in $CONSOLE_ENV_VARS; do
    [ -n "${!v:-}" ] || usage_error "--core console needs env $v (missing)"
  done
}

# purpose: tell whether the full console env is present, without failing.
# intent: the auto-picked core degrades to skip; only an explicit --core console errors.
console_env_ok() {
  local v
  for v in $CONSOLE_ENV_VARS; do
    [ -n "${!v:-}" ] || return 1
  done
}

# purpose: run the app part (flutter schema widget test) and log it.
# intent: sets APP_STATUS (ok|fail|skip) and APP_REASON.
run_app() {
  APP_STATUS=skip
  APP_REASON=""
  [ "$APP" = run ] || return 0
  (cd "$ROOT" && "${PREFIX[@]}" "$HG_FLUTTER" test test/barechat/schema_scenarios_test.dart) \
    >"$OUT/app.log" 2>&1
  local rc=$?
  if [ $rc -eq 0 ]; then
    APP_STATUS=ok
  else
    APP_STATUS=fail
    APP_REASON="$(grep 'Some tests failed' "$OUT/app.log" | tail -n 1)"
    [ -n "$APP_REASON" ] || APP_REASON="flutter exit code $rc"
  fi
}

# purpose: run the core part (headless_runner over every generated tsv) and log it.
# intent: sets CORE_STATUS (ok|fail|skip) and CORE_REASON (the runner's summary line).
run_core() {
  CORE_STATUS=skip
  CORE_REASON=""
  [ "$CORE" != skip ] || return 0
  (cd "$ROOT" && "${PREFIX[@]}" "$HG_PYTHON" tool/scenario/headless_runner.py \
    --driver "$CORE" tool/scenario/generated/*.headless.g.tsv) >"$OUT/core.log" 2>&1
  local rc=$?
  if [ $rc -eq 0 ]; then
    CORE_STATUS=ok
  else
    CORE_STATUS=fail
    CORE_REASON="$(grep '^summary:' "$OUT/core.log" | tail -n 1)"
    [ -n "$CORE_REASON" ] || CORE_REASON="runner exit code $rc"
  fi
}

# purpose: print the single verdict line and exit with its code.
# intent: one parseable line for the autobuild.
verdict() {
  local n core_tag
  n="$(find "$ROOT/tool/scenario/generated" -maxdepth 1 -name '*.headless.g.tsv' | wc -l)"
  core_tag="$CORE:$CORE_STATUS"
  if [ "$APP_STATUS" != fail ] && [ "$CORE_STATUS" != fail ]; then
    echo "HEADLESS GATE: OK app=$APP_STATUS core=$core_tag scenarios=$n log=$OUT"
    exit 0
  fi
  local part reason
  if [ "$APP_STATUS" = fail ]; then part=app; reason="$APP_REASON"; else part=core; reason="$CORE_REASON"; fi
  echo "HEADLESS GATE: FAIL part=$part app=$APP_STATUS core=$core_tag reason=$reason log=$OUT"
  exit 1
}

# purpose: entry point.
# intent: parse, prepare log dir, run both parts regardless of the first result, print verdict.
main() {
  parse_args "$@"
  [ "$CORE" != console ] || check_console_env
  OUT="${HG_OUT:-${TMPDIR:-/var/tmp}/headless-gate-$(date -u +%Y%m%dT%H%M%SZ)-$$}"
  mkdir -p "$OUT" || usage_error "cannot create log dir"
  set_prefix
  run_app
  run_core
  verdict
}

main "$@"
