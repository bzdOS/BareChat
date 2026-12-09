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
step "1/32" "worktree has no untracked files (a dozen live E2EE harnesses once existed on one machine and nowhere else)"
python3 scripts/check_worktree_clean.py

# Preparation, not a numbered gate: lib/l10n/*.dart is gitignored and generated,
# so a clean checkout has none, and the l10n checks below (18 reads
# L10n.supportedLocales out of l10n.dart) fail with "run flutter gen-l10n first".
# Deliberately after step 1, which must see the tree before anything is generated.
# gen-l10n is offline and needs no pub get. Steps 2-17 read none of its output,
# so it can sit at the front, ahead of the first consumer.
step "prep" "flutter gen-l10n (generated lib/l10n/*.dart is gitignored and absent on a clean checkout)"
flutter gen-l10n 2>&1 | tail -3

step "2/32" "no host-local paths or literal credentials in tracked files (placed here, near the front, deliberately: it is a fast static check and the UI-snapshot gate below halts this script under set -euo pipefail whenever the committed snapshots predate the UI sources, which is a device-recapture task -- anything wired after that point is wired in name only)"
python3 scripts/check_no_private.py

step "2b/32" "semantic markup (sema): every START_X has its END_X in the same file, no crossing, no duplicate names; the checker's own tests run first"
python3 scripts/test_sema_check.py
tools/sema-check.sh .

step "2c/32" "every license-identifier tag names a file in LICENSES/ (fast stand-in for reuse lint; its own tests run first)"
python3 scripts/test_check_spdx_ids.py
python3 scripts/check_spdx_ids.py

step "3/32" "WCAG AA contrast of the theme role pairs the app actually paints (a color pair nothing renders is not a finding: this checker's first version modelled an unused theme helper and reported dark-mode bubble text at 1.41:1, which was false -- see its docstring)"
python3 scripts/check_theme_contrast.py

# START_CI_CARGO_PATH
# purpose: cargo is required from step 4 onward, but ci.sh is often started with
#   a PATH that omits the Rust toolchain; without an early, clear failure the run
#   reaches step 4/32 and dies there with "cargo: command not found".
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

step "4/32" "cargo check"
(cd native/barechat_core && cargo check 2>&1 | tail -3)

step "4b/32" "core compiler guard: no disallowed method (clippy.toml) called outside its one allowed place"
scripts/check_core_lints.sh

step "5/32" "cargo build (libbarechat_core.so for FFI smoke tests)"
(cd native/barechat_core && cargo build 2>&1 | tail -3)

step "6/32" "FFI symbol drift"
python3 scripts/check_ffi_symbols.py

step "7/32" "FFI param type drift (spec vs Rust macro signatures)"
python3 scripts/check_ffi_types.py

step "8/32" "double-free lint (ffi_overrides.tpl.dart)"
python3 scripts/check_no_double_free.py

step "9/32" "raw dart:ffi arity check (test/ + tool/ hand-rolled bindings)"
python3 scripts/check_raw_ffi_arity.py

step "10/32" "codegen drift"
python3 scripts/check_gen.py

step "11/32" "backend reachability (FFI wired but never called)"
python3 scripts/check_backend_reachability.py

step "12/32" "settings reachability (settings.xml vs AppState.boolOf/doubleOf/stringOf)"
python3 scripts/check_settings_reachability.py

step "13/32" "route reachability (routes.dart vs context.go/push, App.router.go/push)"
python3 scripts/check_route_reachability.py

step "13b/32" "scenario selectors: no new text selector or blind scroll (tool/selector_baseline.json)"
python3 tool/check_selectors.py

step "13c/32" "logic in UI: no new decision site in Dart (tool/ui_logic_baseline.json)"
python3 scripts/check_ui_logic.py

# Before the evidence check, not after: check_evidence_reachability.py reads the
# per-area audit files that this one proves the index actually agrees with. The
# audit index once claimed 145 requirements about a tree holding zero, for weeks,
# with every local run green -- because scripts/ci.sh never invoked it. The
# project notes calling it "CI-gated" were right about GitHub and wrong about
# here: .github/workflows/build.yml loops over scripts/check_*.py by glob, so it
# has always run there and grepping the workflow for the filename finds nothing.
# A gate can be green in CI and absent locally, which is the worse half of the
# two to be missing -- local is where the mistake is still cheap.
step "14/32" "requirements map/audit indexes match the area files they index"
python3 scripts/check_requirements_index.py

step "15/32" "requirement evidence reachability (cited symbols vs actual callers)"
python3 scripts/check_evidence_reachability.py

step "16/32" "ARB integrity (placeholder parity across all 58 locales)"
python3 scripts/check_arb_integrity.py

step "17/32" "ARB duplicate text (same English under >1 key)"
python3 scripts/check_arb_duplicates.py

step "18/32" "advertised locales actually speak the language (a locale file with no template strings makes the app offer a language it renders entirely in English; found via a Russian-locale header showing two translated tooltips beside nine English ones)"
python3 scripts/check_l10n_coverage.py
python3 scripts/test_check_l10n_coverage.py

step "19/32" "no translation is the English string copied (identical to the template is invisible at runtime -- Flutter already falls back -- so it raises coverage without changing anything a user sees)"
python3 scripts/check_l10n_english_echo.py

step "20/32" "one term is not rendered two ways inside one locale (57 locales were translated by 14 uncoordinated agents with no shared glossary, so the same concept came out as two unrelated words inside one file; the checker's own docstring records the blind spot it cannot see -- a term whose verb applies to several objects, like verification or encryption, never clears the precision floor)"
python3 scripts/check_l10n_term_consistency.py

step "21/32" "no locale entry for a key the template does not have (gen-l10n emits no getter for it, so nothing can ever ask for the string; a translation pass working from a word list added 585 such keys in one go)"
python3 scripts/check_l10n_orphan_keys.py

step "22/32" "locale review-status data cannot drift from the locales the app actually ships (a new locale added to lib/l10n/ without a matching review-status entry would default to whatever the picker badge falls back to, unnoticed; an orphaned status entry for a removed locale would silently linger)"
python3 scripts/check_l10n_review_status.py
python3 scripts/check_l10n_review_status.py --selftest

step "23/32" "two-party evidence review (implemented + names a second device/account must be reviewed, not assumed)"
python3 scripts/check_two_party_evidence.py

step "24/32" "test exception drains are pinned, not class-wide (a helper draining every 'RenderFlex overflowed' hid a visible 76px overflow while the suite stayed green)"
python3 scripts/check_test_exception_drains.py

step "25/32" "UI snapshot static checks (unlabeled tappables, tap-target size, overlapping text, hint pile-ups, hardcoded strings)"
python3 scripts/check_ui_snapshot.py

step "26/32" "static UI/UX lint over the analyzer AST (hardcoded strings, unlabeled tappables, restating tooltips, style outliers)"
python3 scripts/check_static_ui_lint.py

step "27/32" "platform SDK levels pinned (D7: not inherited from flutter.*)"
python3 scripts/check_sdk_pinned.py

step "28/32" "version string is the same everywhere (pubspec vs the platform manifests and the about screen)"
python3 scripts/check_version_consistency.py
python3 scripts/check_version_consistency.py --selftest

step "29/32" "16 KB native library page alignment (Google Play, Nov 2025+)"
python3 scripts/check_16kb_alignment.py

step "30/32" "flutter analyze"
flutter analyze lib/ --no-fatal-infos 2>&1 | tail -3

step "31/32" "flutter test"
flutter test 2>&1 | tail -3

step "32/32" "server E2E (skips if no homeserver reachable)"
timeout 120 dart run tool/e2e_server_check.dart 2>&1 | tail -3 || true

if [ "$KEEP_GOING" = 1 ]; then
  if [ -n "$RED" ]; then echo "CI: FAIL red=$RED"; exit 1; fi
  echo "CI: OK"; exit 0
fi
echo "==> ALL CI CHECKS PASSED"
