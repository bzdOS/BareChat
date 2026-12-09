#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_CHECK_CORE_LINTS
# purpose: Compiler guard of the Rust core: fail when code calls a method that
#   native/barechat_core/clippy.toml disallows (the matrix_sdk send-queue wakers
#   outside e2ee_guard::enable_send_queue).
# input: [--crate <dir>] (default native/barechat_core of this repo); any further
#   arguments go to cargo (build-core.sh passes --target and the profile flag);
#   CARGO_TARGET_DIR is used as given, so callers share the existing build cache.
# output: rc 0 and one `check_core_lints: OK` line, or rc 1 with one
#   `file:line:col: error: ...` line per offending call site. rc 1 also when
#   cargo-clippy is missing: a guard that cannot run is not a pass.
# sideEffects: writes only into the cargo target dir; never cleans it.
# rationale: scoped to -D clippy::disallowed_methods on lib and bins only (plain
#   clippy fails on pre-existing lints; test code calls set_enabled as a fixture).
# END_CHECK_CORE_LINTS
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CRATE="$ROOT/native/barechat_core"
if [ "${1:-}" = "--crate" ]; then CRATE="$2"; shift 2; fi
cargo clippy --version >/dev/null 2>&1 || { echo "check_core_lints: FAIL cargo clippy is not available" >&2; exit 1; }
out="$(cd "$CRATE" && cargo clippy --lib --bins --message-format=short "$@" -- -A clippy::all -D clippy::disallowed_methods 2>&1)"; rc=$?
if [ "$rc" -ne 0 ]; then
  printf '%s\n' "$out" | grep -E '^[^ ]+:[0-9]+:[0-9]+: ' || printf '%s\n' "$out" | tail -20
  echo "check_core_lints: FAIL (clippy rc=$rc; disallowed method used, see clippy.toml)" >&2
  exit 1
fi
echo "check_core_lints: OK"
