#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_HS_START
# purpose: hs_start of wl_scenario.sh with stub sudo and start.sh on PATH.
# intent: Run as the server's user, hs_start must not call sudo (that user is not in sudoers)
#   and start.sh must see MATRIX_HS_TOKEN_SECRET; for another user sudo is called.
#   Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# END_TEST_HS_START
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
mkdir -p "$T/bin" "$T/hs"
cat >"$T/bin/sudo" <<'S'
#!/usr/bin/env bash
echo "sudo $*" >>"$SUDO_LOG"
shift 3   # -u user -H
exec "$@"
S
cat >"$T/hs/start.sh" <<'S'
#!/usr/bin/env bash
[ -n "${MATRIX_HS_TOKEN_SECRET:-}" ] && echo "secret-seen" >"$HS_START_LOG"
S
chmod +x "$T/bin/sudo" "$T/hs/start.sh"
printf 'SecretXyz' >"$T/tok"
eval "$(sed -n '/^hs_start() {/,/^}/p' "$here/wl_scenario.sh")"
export SUDO_LOG="$T/sudo.log" HS_START_LOG="$T/start.log" PATH="$T/bin:$PATH"
WL_HS_DIR="$T/hs"; WL_HS_TOKEN_SECRET_FILE="$T/tok"

: >"$SUDO_LOG"; rm -f "$HS_START_LOG"
WL_HS_USER="$(id -un)" hs_start; rc=$?
chk "same user rc" "$rc" 0
chk "same user: sudo not called" "$(wc -l <"$SUDO_LOG")" 0
chk "same user: start.sh sees secret" "$(cat "$HS_START_LOG" 2>/dev/null)" secret-seen

: >"$SUDO_LOG"; rm -f "$HS_START_LOG"
WL_HS_USER=someoneelse hs_start; rc=$?
chk "other user rc" "$rc" 0
chk "other user: sudo called" "$(grep -c '^sudo -u someoneelse' "$SUDO_LOG")" 1
chk "other user: start.sh sees secret" "$(cat "$HS_START_LOG" 2>/dev/null)" secret-seen

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1; fi
