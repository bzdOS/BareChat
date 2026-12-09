#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# check_core_lints.sh on a scratch crate whose clippy.toml disallows
# std::env::set_var: one call must fail with file:line, no call must pass.
set -u
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
C="$T/crate"; mkdir -p "$C/src"
cat > "$C/Cargo.toml" <<'T2'
[package]
name = "scratch"
version = "0.0.0"
edition = "2021"
T2
printf 'disallowed-methods = [{ path = "std::env::set_var", reason = "test" }]\n' > "$C/clippy.toml"
export CARGO_TARGET_DIR="$T/target"
fail=""
printf 'pub fn f() {\n    unsafe { std::env::set_var("A", "b"); }\n}\n' > "$C/src/lib.rs"
bash "$SRC/scripts/check_core_lints.sh" --crate "$C" > "$T/bad" 2>&1; rc=$?
[ "$rc" -ne 0 ] || fail="$fail bad-rc0"
grep -q 'src/lib.rs:2:' "$T/bad" || fail="$fail bad-no-file-line"
printf 'pub fn f() {}\n' > "$C/src/lib.rs"
bash "$SRC/scripts/check_core_lints.sh" --crate "$C" > "$T/good" 2>&1; rc=$?
[ "$rc" -eq 0 ] || fail="$fail good-rc=$rc"
grep -q 'check_core_lints: OK' "$T/good" || fail="$fail good-no-ok"
if [ -z "$fail" ]; then echo "test_check_core_lints: OK"; else echo "test_check_core_lints: FAIL$fail"; echo "--bad--"; cat "$T/bad"; echo "--good--"; cat "$T/good"; exit 1; fi
