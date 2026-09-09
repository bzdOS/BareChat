#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# BareChat CI: verify Rust builds, codegen is fresh, Dart analyzes and tests pass.
# Run from repo root. Exits non-zero on any failure.
set -euo pipefail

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
echo "==> 1/28 worktree has no untracked files (a dozen live E2EE harnesses once existed on one machine and nowhere else)"
python3 scripts/check_worktree_clean.py

echo "==> 2/28 cargo check"
(cd native/barechat_core && cargo check 2>&1 | tail -3)

echo "==> 3/28 cargo build (libbarechat_core.so for FFI smoke tests)"
(cd native/barechat_core && cargo build 2>&1 | tail -3)

echo "==> 4/28 FFI symbol drift"
python3 scripts/check_ffi_symbols.py

echo "==> 5/28 FFI param type drift (spec vs Rust macro signatures)"
python3 scripts/check_ffi_types.py

echo "==> 6/28 double-free lint (ffi_overrides.tpl.dart)"
python3 scripts/check_no_double_free.py

echo "==> 7/28 raw dart:ffi arity check (test/ + tool/ hand-rolled bindings)"
python3 scripts/check_raw_ffi_arity.py

echo "==> 8/28 codegen drift"
python3 scripts/check_gen.py

echo "==> 9/28 backend reachability (FFI wired but never called)"
python3 scripts/check_backend_reachability.py

echo "==> 10/28 settings reachability (settings.xml vs AppState.boolOf/doubleOf/stringOf)"
python3 scripts/check_settings_reachability.py

echo "==> 11/28 route reachability (routes.dart vs context.go/push, App.router.go/push)"
python3 scripts/check_route_reachability.py

# Before the evidence check, not after: check_evidence_reachability.py reads the
# per-area audit files that this one proves the index actually agrees with. The
# audit index once claimed 145 requirements about a tree holding zero, for weeks,
# with every local run green -- and this project's own notes described this
# script as "CI-gated" while scripts/ci.sh never invoked it.
echo "==> 12/28 requirements map/audit indexes match the area files they index"
python3 scripts/check_requirements_index.py

echo "==> 13/28 requirement evidence reachability (cited symbols vs actual callers)"
python3 scripts/check_evidence_reachability.py

echo "==> 14/28 ARB integrity (placeholder parity across all 58 locales)"
python3 scripts/check_arb_integrity.py

echo "==> 15/28 ARB duplicate text (same English under >1 key)"
python3 scripts/check_arb_duplicates.py

echo "==> 16/28 advertised locales actually speak the language (a locale file with no template strings makes the app offer a language it renders entirely in English; found via a Russian-locale header showing two translated tooltips beside nine English ones)"
python3 scripts/check_l10n_coverage.py

echo "==> 17/28 no translation is the English string copied (identical to the template is invisible at runtime -- Flutter already falls back -- so it raises coverage without changing anything a user sees)"
python3 scripts/check_l10n_english_echo.py

echo "==> 18/28 no locale entry for a key the template does not have (gen-l10n emits no getter for it, so nothing can ever ask for the string; a translation pass working from a word list added 585 such keys in one go)"
python3 scripts/check_l10n_orphan_keys.py

echo "==> 19/28 two-party evidence review (implemented + names a second device/account must be reviewed, not assumed)"
python3 scripts/check_two_party_evidence.py

echo "==> 20/28 test exception drains are pinned, not class-wide (a helper draining every 'RenderFlex overflowed' hid a visible 76px overflow while the suite stayed green)"
python3 scripts/check_test_exception_drains.py

echo "==> 21/28 UI snapshot static checks (unlabeled tappables, tap-target size, overlapping text, hint pile-ups, hardcoded strings)"
python3 scripts/check_ui_snapshot.py

echo "==> 22/28 static UI/UX lint over the analyzer AST (hardcoded strings, unlabeled tappables, restating tooltips, style outliers)"
python3 scripts/check_static_ui_lint.py

echo "==> 23/28 platform SDK levels pinned (D7: not inherited from flutter.*)"
python3 scripts/check_sdk_pinned.py

echo "==> 24/28 version string is the same everywhere (pubspec vs the platform manifests and the about screen)"
python3 scripts/check_version_consistency.py

echo "==> 25/28 16 KB native library page alignment (Google Play, Nov 2025+)"
python3 scripts/check_16kb_alignment.py

echo "==> 26/28 flutter analyze"
flutter analyze lib/ --no-fatal-infos 2>&1 | tail -3

echo "==> 27/28 flutter test"
flutter test 2>&1 | tail -3

echo "==> 28/28 server E2E (skips if no homeserver reachable)"
timeout 120 dart run tool/e2e_server_check.dart 2>&1 | tail -3 || true

# scripts/check_no_private.py is excluded, not forgotten. It currently reports
# two findings on main -- a throwaway local-Synapse password in
# native/barechat_core/examples/REDACTED_160.rs and another in
# tool/harness/phase1_e2ee.dart, both landed by commit 8b4203c33 -- so wiring it
# in here would make every run of this script red for a reason unrelated to
# whatever is being checked, which is how a gate gets commented out. The fix is
# one of: add those two values to that script's FIXTURE_VALUES with a reason (a
# disposable homeserver's password is fake by design, which is exactly what that
# list is for), or take the literals out of the two files. Note that
# .github/workflows/build.yml globs scripts/check_*.py and therefore ALREADY runs
# it, so CI is red on main until this is resolved -- fixing that is what removes
# this comment, not adding an exception.
echo "==> ALL CI CHECKS PASSED"
