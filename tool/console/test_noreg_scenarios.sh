#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Runs tool/console/run_scenarios.sh, tool/scenarios/outbox_crash_once.sh and
# tool/repro-reg-sync-stall.sh against a fake bc_console (BC_CONSOLE_BIN, logs
# its argv) and a fake accounts command (WL_ACCOUNTS_CMD, logs its argv).
# Asserts, for each script that runs:
#   * no console call is `register`;
#   * the password appears in no argv (console or accounts);
#   * both accounts of the fixed pair are fetched with `get` (user and --password);
#   * the password is not printed on stdout/stderr.
# repro-reg-sync-stall needs a brand-new account: it must SKIP (exit 77) with no
# console call at all. Never touches a real stand. SCRIPTS_DIR overrides the
# tool dir (used for falsification).
set -u
repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo" || exit 2
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PW='Zq9-fake-pw-ONLY-for-test'
fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }
mkdir -p "$T/bin"

cat > "$T/bin/bc_console" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_CONSOLE_LOG"
case "$1" in
  login) echo '{"ok":true,"session":{"user_id":"@fake:hs"}}';;
  create-room) echo '{"ok":true,"room_id":"!r:hs"}';;
  *) echo '{"ok":true}';;
esac
FAKE
chmod +x "$T/bin/bc_console"
cat > "$T/accts" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_ACCTS_LOG"
if [ "${3:-}" = "--password" ]; then printf '%s\n' "$FAKE_PW"; else printf 'bc_lin_%s\n' "$2"; fi
FAKE
chmod +x "$T/accts"

run_one() { # name script expect_rc
  local name="$1" script="$2" want="$3" rc
  export FAKE_CONSOLE_LOG="$T/$name.console" FAKE_ACCTS_LOG="$T/$name.accts" FAKE_PW="$PW"
  : > "$FAKE_CONSOLE_LOG"; : > "$FAKE_ACCTS_LOG"
  env BARECHAT_HS=http://127.0.0.1:1 BC_CONSOLE_BIN="$T/bin/bc_console" WL_ACCOUNTS_CMD="$T/accts" \
      WL_USER_A=aa WL_USER_B=bb TMPDIR="$T" BARECHAT_BASE_DB_DIR="$T/db-$name" \
      timeout 120 bash "${SCRIPTS_DIR:-.}/$script" > "$T/$name.out" 2>&1
  rc=$?
  [ "$want" = any ] || [ "$rc" = "$want" ] || echo "note: $name exit $rc (wanted $want)"
  echo "$rc" > "$T/$name.rc"
}
check_common() { # name
  local n="$1"
  grep -qE '^register( |$)' "$T/$n.console" && fail "$n: console register call"
  grep -q "$PW" "$T/$n.console" "$T/$n.accts" && fail "$n: password on argv"
  grep -q "$PW" "$T/$n.out" && fail "$n: password printed"
  [ -s "$T/$n.console" ] || fail "$n: no console call at all (script did not run)"
  grep -qx 'get aa' "$T/$n.accts" || fail "$n: no 'get aa'"
  grep -qx 'get bb' "$T/$n.accts" || fail "$n: no 'get bb'"
  grep -qx 'get aa --password' "$T/$n.accts" || fail "$n: no 'get aa --password'"
  grep -qx 'get bb --password' "$T/$n.accts" || fail "$n: no 'get bb --password'"
  grep -qE '^(login|create-room) ' "$T/$n.console" || fail "$n: never signed in"
  grep -q ' @/' "$T/$n.console" || fail "$n: password not passed as @FILE"
}

run_one runsc tool/console/run_scenarios.sh 0
check_common runsc
# exit status not asserted: the fake console cannot simulate the outbox sqlite row the scenario waits for
run_one outbox tool/scenarios/outbox_crash_once.sh any
check_common outbox

# repro-reg-sync-stall: must SKIP
run_one repro tool/repro-reg-sync-stall.sh 77
[ "$(cat "$T/repro.rc")" = 77 ] || fail "repro: did not exit 77"
grep -q '^SKIP:' "$T/repro.out" || fail "repro: no SKIP message"
grep -q 'throwaway homeserver' "$T/repro.out" || fail "repro: SKIP does not name throwaway homeserver"
[ ! -s "$T/repro.console" ] || fail "repro: console called although it must skip"

if [ "$fails" = 0 ]; then echo "PASS: test_noreg_scenarios"; else echo "FAILED: $fails"; exit 1; fi
