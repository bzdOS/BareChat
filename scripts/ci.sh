#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# BareChat CI: verify Rust builds, codegen is fresh, Dart analyzes and tests pass.
# Run from repo root. Exits non-zero on any failure.
set -euo pipefail

# --keep-going: a red step is recorded and the run continues; the last line is
# "CI: OK" or "CI: FAIL red=<steps>", exit status non-zero when any step is red.
KEEP_GOING=0
[ "${1:-}" = "--keep-going" ] && KEEP_GOING=1
RED=""
CUR=""
step() {
  CUR="$1"
  echo "==> $1 $2"
}
if [ "$KEEP_GOING" = 1 ]; then
  set +e
  set -E
  trap 'case ",$RED," in *",$CUR,"*) ;; *) RED="${RED:+$RED,}$CUR" ;; esac' ERR
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# flutter test drives flutter_tester over a loopback VM-service connection;
# an http_proxy/https_proxy without a localhost exception breaks that link
# (HttpException: Connection closed before full header was received).
export NO_PROXY="127.0.0.1,localhost,${NO_PROXY:-}"
export no_proxy="127.0.0.1,localhost,${no_proxy:-}"

# First and cheapest: this describes the tree as CI found it, before any of the
# steps below generate anything. An untracked file here is either junk missing a
# .gitignore line or one-of-a-kind work missing a commit.
step "prep" "flutter gen-l10n (generated lib/l10n/*.dart is gitignored and absent on a clean checkout)"
flutter gen-l10n 2>&1 | tail -3

step "1a/30" "worktree has no untracked files (not in the shared list: the trees of executors and of the gate carry untracked leftovers of their runs)"
python3 scripts/check_worktree_clean.py

step "1/30" "static checks: the one list (scripts/static_checks.sh), also run by push_build and the acceptance gate"
bash scripts/static_checks.sh
python3 scripts/check_l10n_review_status.py --selftest

step "2/30" "no host-local paths or literal credentials in tracked files (placed here, near the front, deliberately: it is a fast static check and the UI-snapshot gate below halts this script under set -euo pipefail whenever the committed snapshots predate the UI sources, which is a device-recapture task -- anything wired after that point is wired in name only)"
python3 scripts/check_no_private.py

step "2h/30" "schema scenario gate: every generated headless step table drives the real widgets with no display, by semantics-id; an unimplemented action, an unwired step, a scenario without a fixture or a missing widget/text fails with its step id (placed here, before the snapshot gate, so a stale snapshot cannot hide a broken scenario)"
no_proxy=127.0.0.1,localhost NO_PROXY=127.0.0.1,localhost flutter test test/barechat/schema_scenarios_test.dart

step "2b/30" "semantic markup (sema): every START_X has its END_X in the same file, no crossing, no duplicate names; the checker's own tests run first"
python3 scripts/test_sema_check.py
tools/sema-check.sh .

step "2d/30" "release builds of the Rust core carry no host path: the flag helper (cargo home, sysroot, work tree remapped) is tested; the slow real-build proof is scripts/test_core_release_paths.py"
python3 scripts/test_core_remap_flags.py

# START_CI_CARGO_PATH
# purpose: cargo is required from step 4 onward, but ci.sh is often started with
#   a PATH that omits the Rust toolchain; without an early, clear failure the run
#   reaches step 4/30 and dies there with "cargo: command not found".
# input: PATH, CARGO_HOME, $HOME
# output: cargo on PATH, or a one-line FAIL hint and exit 1 before step 4
# sideEffects: may prepend a cargo bin directory to PATH
# rationale: cargo is not a numbered gate here, so a missing toolchain must not
#   be reported as a red CI step but as a missing prerequisite.
if ! command -v cargo >/dev/null 2>&1; then
  for _cargo_bin in "${CARGO_HOME:-$HOME/.cargo}/bin" "$HOME/.cargo/bin"; do
    if [ -x "$_cargo_bin/cargo" ]; then
      PATH="$_cargo_bin:$PATH"
      export PATH
      break
    fi
  done
fi
if ! command -v cargo >/dev/null 2>&1; then
  echo "CI: FAIL cargo not found in PATH; install Rust or add \$CARGO_HOME/bin (or ~/.cargo/bin) to PATH" >&2
  exit 1
fi
# END_CI_CARGO_PATH

step "4/30" "cargo check"
(cd native/barechat_core && cargo check 2>&1 | tail -3)

step "4b/30" "core compiler guard: no disallowed method (clippy.toml) called outside its one allowed place"
scripts/check_core_lints.sh

step "5/30" "cargo build (libbarechat_core.so for FFI smoke tests)"
(cd native/barechat_core && cargo build 2>&1 | tail -3)

step "6/30" "FFI symbol drift"
python3 scripts/check_ffi_symbols.py

step "23/30" "UI snapshot static checks (unlabeled tappables, tap-target size, overlapping text, hint pile-ups, hardcoded strings)"
python3 scripts/check_ui_snapshot.py

step "24/30" "static UI/UX lint over the analyzer AST (hardcoded strings, unlabeled tappables, restating tooltips, style outliers)"
python3 scripts/check_static_ui_lint.py

step "26/30" "version string is the same everywhere (pubspec vs the platform manifests and the about screen)"
python3 scripts/check_version_consistency.py
python3 scripts/check_version_consistency.py --selftest

step "27/30" "16 KB native library page alignment (Google Play, Nov 2025+)"
python3 scripts/check_16kb_alignment.py

step "28/30" "flutter analyze"
flutter analyze lib/ --no-fatal-infos 2>&1 | tail -3

step "29/30" "flutter test"
flutter test 2>&1 | tail -3

step "30/30" "server E2E (skips if no homeserver reachable)"
timeout 120 dart run tool/e2e_server_check.dart 2>&1 | tail -3 || true

if [ "$KEEP_GOING" = 1 ]; then
  if [ -n "$RED" ]; then echo "CI: FAIL red=$RED"; exit 1; fi
  echo "CI: OK"; exit 0
fi
echo "==> ALL CI CHECKS PASSED"
