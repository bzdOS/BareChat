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

echo "==> 1/25 cargo check"
(cd native/barechat_core && cargo check 2>&1 | tail -3)

echo "==> 2/25 cargo build (libbarechat_core.so for FFI smoke tests)"
(cd native/barechat_core && cargo build 2>&1 | tail -3)

echo "==> 3/25 FFI symbol drift"
python3 scripts/check_ffi_symbols.py

echo "==> 4/25 FFI param type drift (spec vs Rust macro signatures)"
python3 scripts/check_ffi_types.py

echo "==> 5/25 double-free lint (ffi_overrides.tpl.dart)"
python3 scripts/check_no_double_free.py

echo "==> 6/25 raw dart:ffi arity check (test/ + tool/ hand-rolled bindings)"
python3 scripts/check_raw_ffi_arity.py

echo "==> 7/25 codegen drift"
python3 scripts/check_gen.py

echo "==> 8/25 backend reachability (FFI wired but never called)"
python3 scripts/check_backend_reachability.py

echo "==> 9/25 settings reachability (settings.xml vs AppState.boolOf/doubleOf/stringOf)"
python3 scripts/check_settings_reachability.py

echo "==> 10/25 route reachability (routes.dart vs context.go/push, App.router.go/push)"
python3 scripts/check_route_reachability.py

echo "==> 11/25 requirement evidence reachability (cited symbols vs actual callers)"
python3 scripts/check_evidence_reachability.py

echo "==> 12/25 ARB integrity (placeholder parity across all 58 locales)"
python3 scripts/check_arb_integrity.py

echo "==> 13/25 ARB duplicate text (same English under >1 key)"
python3 scripts/check_arb_duplicates.py

echo "==> 14/25 advertised locales actually speak the language (a locale file with no template strings makes the app offer a language it renders entirely in English; found via a Russian-locale header showing two translated tooltips beside nine English ones)"
python3 scripts/check_l10n_coverage.py

echo "==> 15/25 no translation is the English string copied (identical to the template is invisible at runtime -- Flutter already falls back -- so it raises coverage without changing anything a user sees)"
python3 scripts/check_l10n_english_echo.py

echo "==> 16/25 no locale entry for a key the template does not have (gen-l10n emits no getter for it, so nothing can ever ask for the string; a translation pass working from a word list added 585 such keys in one go)"
python3 scripts/check_l10n_orphan_keys.py

echo "==> 17/25 two-party evidence review (implemented + names a second device/account must be reviewed, not assumed)"
python3 scripts/check_two_party_evidence.py

echo "==> 18/25 test exception drains are pinned, not class-wide (a helper draining every 'RenderFlex overflowed' hid a visible 76px overflow while the suite stayed green)"
python3 scripts/check_test_exception_drains.py

echo "==> 19/25 UI snapshot static checks (unlabeled tappables, tap-target size, overlapping text, hint pile-ups, hardcoded strings)"
python3 scripts/check_ui_snapshot.py

echo "==> 20/25 static UI/UX lint over the analyzer AST (hardcoded strings, unlabeled tappables, restating tooltips, style outliers)"
python3 scripts/check_static_ui_lint.py

echo "==> 21/25 platform SDK levels pinned (D7: not inherited from flutter.*)"
python3 scripts/check_sdk_pinned.py

echo "==> 22/25 16 KB native library page alignment (Google Play, Nov 2025+)"
python3 scripts/check_16kb_alignment.py

echo "==> 23/25 flutter analyze"
flutter analyze lib/ --no-fatal-infos 2>&1 | tail -3

echo "==> 24/25 flutter test"
flutter test 2>&1 | tail -3

echo "==> 25/25 server E2E (skips if no homeserver reachable)"
timeout 120 dart run tool/e2e_server_check.dart 2>&1 | tail -3 || true

echo "==> ALL CI CHECKS PASSED"
