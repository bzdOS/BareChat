#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Runs scripts/ci.sh against stubbed tools (python3 fails on one chosen check):
# with --keep-going later steps must run and the last line names the red step;
# without the flag the run must stop at the red step. One line of result.
set -u
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
R="$T/repo"
mkdir -p "$R/native/barechat_core" "$R/scripts" "$R/tools" "$T/bin"
cp "$SRC/scripts/ci.sh" "$R/scripts/ci.sh"
printf '#!/bin/sh\nexit 0\n' > "$R/scripts/check_core_lints.sh"; chmod +x "$R/scripts/check_core_lints.sh"
printf '#!/bin/sh\nexit 0\n' > "$R/tools/sema-check.sh"
printf '#!/bin/sh\nexit 0\n' > "$R/scripts/static_checks.sh"
cat > "$T/bin/python3" <<'S'
#!/bin/sh
echo "$1" >> "$CALLS"
[ "$1" = "scripts/check_no_private.py" ] && exit 1
exit 0
S
for x in flutter cargo dart; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$x"; done
chmod +x "$T/bin/"* "$R/tools/sema-check.sh"
run() { CALLS="$T/calls.$1"; : > "$CALLS"; export CALLS
  (cd "$R" && PATH="$T/bin:$PATH" bash scripts/ci.sh ${2:-} > "$T/out.$1" 2>&1); echo $? > "$T/rc.$1"; }
run kg --keep-going; run plain ""
fail=""
grep -q check_ffi_symbols "$T/calls.kg" || fail="$fail kg-did-not-continue"
[ "$(tail -n1 "$T/out.kg")" = "CI: FAIL red=2/30" ] || fail="$fail kg-summary($(tail -n1 "$T/out.kg"))"
[ "$(cat "$T/rc.kg")" != 0 ] || fail="$fail kg-rc0"
grep -q check_ffi_symbols "$T/calls.plain" && fail="$fail plain-continued"
[ "$(cat "$T/rc.plain")" != 0 ] || fail="$fail plain-rc0"
if [ -z "$fail" ]; then echo "test_ci_keep_going: OK"; else echo "test_ci_keep_going: FAIL$fail"; exit 1; fi
