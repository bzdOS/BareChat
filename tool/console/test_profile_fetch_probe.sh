#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Runs tool/console/profile_fetch_probe.sh against a fake curl (first on PATH,
# logs its argv, returns canned JSON) and a fake accounts command. Asserts:
#   * no argv of any curl call contains the password;
#   * no request goes to /register;
#   * the login body file (copied by the fake at call time) held the password;
#   * the access token is not printed.
# Never touches a real stand. Run from anywhere; it cds to the repo root.
set -u
repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo" || exit 2
probe="${PROBE:-tool/console/profile_fetch_probe.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PW='Zq9-fake-pw-ONLY-for-test"x\y'
TOKEN='syt_faketoken_123'
mkdir -p "$T/bin"

cat > "$T/bin/curl" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_ARGV_LOG"
out=""; data=""; wfmt=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift;;
    -w) wfmt="$2"; shift;;
    --data|--data-binary|--data-raw|-d) data="$2"; shift;;
    http*) url="$1";;
  esac
  shift
done
case "$data" in @*) cat "${data#@}" >> "$FAKE_BODY_LOG" 2>/dev/null; echo >> "$FAKE_BODY_LOG";; esac
case "$url" in
  */login) body='{"user_id":"@bc_lin_fake:hs","access_token":"'"$FAKE_TOKEN"'"}'; code=200;;
  */profile/*) body='{"displayname":"x"}'; code=200;;
  *) body='{"errcode":"M_UNKNOWN"}'; code=404;;
esac
[ -z "$out" ] || printf '%s' "$body" > "$out"
case "$wfmt" in
  *time_total*) printf 'http=%s total=0.010s' "$code";;
  *) printf '%s' "$code";;
esac
FAKE
chmod +x "$T/bin/curl"

cat > "$T/accts" <<'FAKE'
#!/usr/bin/env bash
if [ "${3:-}" = "--password" ]; then printf '%s\n' "$FAKE_PW"; else printf 'bc_lin_%s\n' "$2"; fi
FAKE
chmod +x "$T/accts"

: > "$T/argv.log"; : > "$T/body.log"
out="$(PATH="$T/bin:$PATH" FAKE_ARGV_LOG="$T/argv.log" FAKE_BODY_LOG="$T/body.log" FAKE_TOKEN="$TOKEN" FAKE_PW="$PW" \
  BARECHAT_HS=http://fake.invalid:1 WL_USER_A=fake WL_ACCOUNTS="$T/none" WL_ACCOUNTS_CMD="$T/accts" \
  bash "$probe" 2>&1)"
rc=$?

fail=0
check() { if [ "$2" = 0 ]; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
[ "$rc" = 0 ]; check "probe exits 0 (rc=$rc)" $?
[ -s "$T/argv.log" ]; check "fake curl was called" $?
grep -qF -- "$PW" "$T/argv.log"; [ $? -ne 0 ]; check "no argv contains the password" $?
grep -qiE 'pass(word)?"' "$T/argv.log"; [ $? -ne 0 ]; check "no argv carries a password field" $?
grep -q '/register' "$T/argv.log"; [ $? -ne 0 ]; check "no request goes to /register" $?
grep -q '/_matrix/client/v3/login' "$T/argv.log"; check "a request goes to /login" $?
grep -qF 'Zq9-fake-pw-ONLY-for-test\"x\\y' "$T/body.log"; check "login body file contained the (JSON-escaped) password" $?
grep -q 'm.login.password' "$T/body.log"; check "login body is m.login.password" $?
printf '%s' "$out" | grep -qF -- "$PW"; [ $? -ne 0 ]; check "probe output does not show the password" $?
printf '%s' "$out" | grep -qF -- "$TOKEN"; [ $? -ne 0 ]; check "probe output does not show the token" $?
[ -z "${DEBUG:-}" ] || printf "%s\n" "$out"
printf '%s' "$out" | grep -q 'PASS profile round trip'; check "probe reached the PASS verdict" $?
if [ "$fail" = 0 ]; then echo "test_profile_fetch_probe: PASS"; else echo "test_profile_fetch_probe: FAIL"; fi
exit "$fail"
