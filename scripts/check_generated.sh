#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: one fast gate over every pure-Python generation and guard check (no flutter, no cargo, no gradle).
# input: env FULL=1 adds the slow generator tests (~1 min); STRICT=1 makes the known-red checks gating.
# output: one line per check (PASS/FAIL/KNOWN-RED), a summary line; rc 1 if any gating check failed.
# Not wired into Gradle or autobuild. Add checks that land later to CHECKS below (see fb2-timings.md).
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2

# Gating checks, each a script under scripts/ run as `python3 -I scripts/<name>`.
CHECKS=(
  check_gen.py check_schema_gen.py check_schema_xsd.py
  check_ffi_snapshot.py check_ffi_types.py check_raw_ffi_arity.py
  check_arb_integrity.py check_l10n_orphan_keys.py check_l10n_review_status.py
  check_l10n_term_consistency.py check_l10n_coverage.py check_l10n_english_echo.py
  check_requirements_index.py check_preview_single_path.py
  test_check_preview_single_path.py
  test_gen_schema.py test_check_schema_xsd.py test_gen_scenario.py
  check_ffi_handle_guard.py check_no_double_free.py test_check_no_double_free.py check_arb_duplicates.py
  check_screen_session.py test_check_screen_session.py check_session_backend.py
  check_store_open.py test_check_store_open.py
  ../tool/check_selectors.py ../tool/test_check_selectors.py
  check_prefs_writes.py test_check_prefs_writes.py
  check_ui_file_size.py test_check_ui_file_size.py
  check_design_literals.py test_check_design_literals.py
  test_gen_design_icons.py
)
# Red on base but not yet fixed go here (informational unless STRICT=1). Empty since fb3.
KNOWN_RED=()
# Slow (20-30 s each): FULL=1 only.
SLOW=(test_check_gen.py test_ffi_snapshot.py)

fail=0; n=0
run() { # $1 script, $2 gating(1/0)
  local s=$1 g=$2 out rc t0 t1
  n=$((n + 1)); t0=$(date +%s.%N)
  out="$(python3 -I "scripts/$s" 2>&1)"; rc=$?
  t1=$(date +%s.%N)
  if [ "$rc" = 0 ]; then
    printf 'PASS       %-34s %5.1fs\n' "$s" "$(echo "$t1 - $t0" | bc)"
  elif [ "$g" = 1 ]; then
    printf 'FAIL       %-34s %5.1fs rc=%s\n' "$s" "$(echo "$t1 - $t0" | bc)" "$rc"
    printf '%s\n' "$out" | head -8 | sed 's/^/             | /'
    fail=$((fail + 1))
  else
    printf 'KNOWN-RED  %-34s %5.1fs rc=%s (not gating)\n' "$s" "$(echo "$t1 - $t0" | bc)" "$rc"
  fi
}
for s in "${CHECKS[@]}"; do run "$s" 1; done
for s in ${KNOWN_RED[@]+"${KNOWN_RED[@]}"}; do run "$s" "${STRICT:-0}"; done
if [ "${FULL:-0}" = 1 ]; then for s in "${SLOW[@]}"; do run "$s" 1; done; fi
echo "check_generated: $n checks, $fail failing"
[ "$fail" = 0 ]
