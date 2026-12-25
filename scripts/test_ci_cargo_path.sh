#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# ci.sh must find cargo in CARGO_HOME/bin or ~/.cargo/bin, or fail early with
# one clear line before step 4 when cargo is unavailable.
set -u
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
R="$T/repo"
mkdir -p "$R/native/barechat_core" "$R/scripts" "$R/tools" "$T/bin" "$T/home-empty"
cp "$SRC/scripts/ci.sh" "$R/scripts/ci.sh"
printf '#!/bin/sh\nexit 0\n' > "$R/scripts/check_core_lints.sh"; chmod +x "$R/scripts/check_core_lints.sh"
printf '#!/bin/sh\nexit 0\n' > "$R/tools/sema-check.sh"
printf '#!/bin/sh\nexit 0\n' > "$R/scripts/static_checks.sh"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/python3"
for x in flutter dart; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$x"; done
chmod +x "$T/bin/"* "$R/tools/sema-check.sh"

fail=""
(cd "$R" && HOME="$T/home-empty" CARGO_HOME="$T/home-empty/cargo" PATH="$T/bin:/usr/bin:/bin" \
  bash scripts/ci.sh > "$T/out" 2>&1); rc=$?
[ "$rc" -ne 0 ] || fail="$fail rc0"
last="$(tail -n1 "$T/out")"
case "$last" in
  "CI: FAIL cargo not found in PATH; install Rust or add \$CARGO_HOME/bin (or ~/.cargo/bin) to PATH") ;;
  *) fail="$fail last=[$last]" ;;
esac
# must stop before step 4 (no cargo commands ran)
if grep -q '^==> 4/30' "$T/out"; then fail="$fail reached-step4"; fi

# The other branch: cargo is absent from PATH but lives in $HOME/.cargo/bin, so
# ci.sh must prepend that directory and hand step 4 a working cargo instead of
# dying there with "cargo: command not found". The stub records every call, so
# a run that merely prints step 4 without invoking this cargo does not pass.
mkdir -p "$T/home-cargo/.cargo/bin"
printf '#!/bin/sh\necho "$0" >> "%s"\nexit 0\n' "$T/cargo-calls" > "$T/home-cargo/.cargo/bin/cargo"
chmod +x "$T/home-cargo/.cargo/bin/cargo"
(cd "$R" && env -u CARGO_HOME HOME="$T/home-cargo" PATH="$T/bin:/usr/bin:/bin" \
  bash scripts/ci.sh > "$T/out-pos" 2>&1); rc=$?
[ "$rc" -eq 0 ] || fail="$fail pos-rc=$rc"
grep -q '^==> 4/30' "$T/out-pos" || fail="$fail pos-no-step4"
grep -q '^==> 5/30' "$T/out-pos" || fail="$fail pos-no-step5"
if grep -q 'cargo: command not found' "$T/out-pos"; then fail="$fail pos-cargo-not-on-path"; fi
first_call="$(head -n1 "$T/cargo-calls" 2>/dev/null)"
[ "$first_call" = "$T/home-cargo/.cargo/bin/cargo" ] || fail="$fail pos-cargo-not-invoked=[$first_call]"

if [ -z "$fail" ]; then echo "test_ci_cargo_path: OK"; else echo "test_ci_cargo_path: FAIL$fail"; echo "---out---"; cat "$T/out"; echo "---out-pos---"; cat "$T/out-pos"; exit 1; fi
