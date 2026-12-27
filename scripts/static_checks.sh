#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: THE list of static checks: fast, no device, no built artefact, no network. scripts/ci.sh,
#   push_build (schema_checks) and the acceptance gate (through check_generated.sh) all run this one.
# intent: a check listed here and nowhere else still runs before a merge; one that no one calls is
#   red (test_static_checks_called.py). Checks run side by side to stay within a minute.
# input: env FULL=1 adds the slow generator tests; JOBS = how many run at once (default 6).
# output: one line per check (PASS/FAIL) in list order, then the summary with the red names; rc 1 if any.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 2

# Each a script under scripts/, run as `python3 -E -s` (some import a sibling check).
CHECKS=(
  check_store_reads.py
  check_gen.py check_schema_gen.py check_schema_xsd.py
  check_ffi_snapshot.py check_ffi_types.py check_raw_ffi_arity.py check_room_keys.py
  check_arb_integrity.py check_l10n_orphan_keys.py check_l10n_unused_keys.py check_l10n_review_status.py
  check_l10n_term_consistency.py check_l10n_coverage.py test_check_l10n_coverage.py check_l10n_english_echo.py
  check_requirements_index.py check_preview_single_path.py test_check_preview_single_path.py
  test_gen_schema.py test_check_schema_xsd.py test_gen_scenario.py
  check_ffi_handle_guard.py check_no_double_free.py test_check_no_double_free.py check_arb_duplicates.py
  check_screen_session.py test_check_screen_session.py check_session_backend.py
  check_store_open.py test_check_store_open.py
  check_row_keep_alive.py test_check_row_keep_alive.py
  ../tool/check_selectors.py ../tool/test_check_selectors.py ../tool/check_1024_no_alpha.py
  check_prefs_writes.py test_check_prefs_writes.py check_pref_key_literals.py
  check_ui_file_size.py test_check_ui_file_size.py check_ui_logic.py check_media_requests.py test_check_media_requests.py check_external_open.py test_check_external_open.py test_share_intake_kotlin.py
  check_design_literals.py test_check_design_literals.py check_theme_contrast.py
  check_static_ui_lint.py
  test_gen_design_icons.py
  check_route_reachability.py check_backend_reachability.py check_settings_reachability.py
  check_core_bypass.py check_queue_resume_gate.py check_unencrypted_banner_guard.py
  check_vendor_matrix_hs.py check_vendor_hubd_plugin.py
  test_check_spdx_ids.py check_spdx_ids.py
  check_sdk_pinned.py check_version_consistency.py check_test_exception_drains.py
  check_test_icon_finders.py test_check_route_reachability.py
  test_static_checks_called.py
)
# Slow (20-30 s each): FULL=1 only.
SLOW=(test_check_gen.py test_ffi_snapshot.py)
[ "${FULL:-0}" != 1 ] || CHECKS+=("${SLOW[@]}")

OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
run() { # $1 index, $2 script
  local rc t0 t1
  t0=$(date +%s.%N)
  python3 -E -s "scripts/$2" >"$OUT/$1.log" 2>&1; rc=$?
  t1=$(date +%s.%N)
  if [ "$rc" = 0 ]; then
    printf 'PASS       %-34s %5.1fs\n' "$2" "$(echo "$t1 - $t0" | bc)" >"$OUT/$1.line"
  else
    printf 'FAIL       %-34s %5.1fs rc=%s\n' "$2" "$(echo "$t1 - $t0" | bc)" "$rc" >"$OUT/$1.line"
    head -8 "$OUT/$1.log" | sed 's/^/             | /' >>"$OUT/$1.line"
  fi
}
for i in "${!CHECKS[@]}"; do
  while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-6}" ]; do wait -n; done
  run "$i" "${CHECKS[$i]}" &
done
wait
red=""
for i in "${!CHECKS[@]}"; do
  cat "$OUT/$i.line" 2>/dev/null || echo "FAIL       ${CHECKS[$i]} gave no verdict"
  grep -q '^PASS' "$OUT/$i.line" 2>/dev/null || red="$red ${CHECKS[$i]}"
done
echo "static_checks: ${#CHECKS[@]} checks, $(echo $red | wc -w) failing$red"
[ -z "$red" ]
