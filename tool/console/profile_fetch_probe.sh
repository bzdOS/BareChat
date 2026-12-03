#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# How long does a PROFILE request take against the live stand?
#
# Why this exists. `barechat_get_own_display_name` and
# `barechat_get_own_avatar_url` block on the request with no bound of their
# own, and they are called on the Flutter UI thread, so a homeserver that
# accepts the connection and then goes quiet froze the whole Settings screen.
# Those calls are now wrapped in `tokio::time::timeout(PROFILE_FETCH_TIMEOUT)`
# in native/barechat_core/src/lib.rs. A number nobody has measured is a guess
# with a comment on it, so this measures it: one login as an existing account, one authenticated
# GET of the profile endpoint, timed.
#
# What it asserts, and what it does NOT:
#
#   * that a profile round trip on the stand finishes inside the bound the
#     binary enforces — a bound the app cannot honour if the network it
#     actually sees is slower than the bound;
#   * nothing about the stall itself. Reproducing "server accepts and goes
#     quiet" needs a server that misbehaves on purpose, and this stand is not
#     that server. What the stall does to the screen is covered by
#     test/barechat/user_settings_profile_timeout_test.dart, which needs no
#     network at all.
#
# The measurement is curl, not the console binary, on purpose: the token the
# profile endpoint needs is not something `bc_console` prints (its `login`
# output carries the user id and device id only), so using it would mean a
# `cargo build` in front of every run to obtain nothing usable. What is timed
# here is the network and the server — the part the bound has to cover. The
# client's own cost on top of that is FFI plus a tokio timer.
#
# Repeatable; signs in as an existing account, registers nothing (the owner
# rule: no new accounts on the stand). Same account lookup as wl_scenario.sh:
#   export BARECHAT_HS=http://<stand-host>:<port>
#   export WL_USER_A=<suffix> WL_ACCOUNTS=<credentials file>   # WL_ACCOUNTS_CMD overrides the lookup script
#   bash tool/console/profile_fetch_probe.sh
#
# The script talks to the stand with `--noproxy '*'` on every request and
# clears the proxy variables itself — the `unset` after this header, before
# the first request: a proxy in the caller's environment must never see the
# stand's address.
#
# The stand's address comes from the environment only — it is not in the repo.
set -u
set -o pipefail
: "${BARECHAT_HS:?set BARECHAT_HS, e.g. export BARECHAT_HS=http://host:PORT}"

# The stand is on the LAN and the environment here carries a proxy that does
# not route to it (REQ-MISC-011 in native/barechat_core/src/lib.rs is the same
# failure, seen from the core): talk to it directly.
unset ALL_PROXY all_proxy HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy

if ! command -v curl >/dev/null; then
  echo "curl is required: the probe logs in and reads the profile over HTTP" >&2
  exit 2
fi
if ! command -v python3 >/dev/null; then
  echo "python3 is required: it parses the login reply" >&2
  exit 2
fi

# The number under test, read out of the source rather than repeated here.
# A probe that asserts against its own copy of the constant proves nothing the
# day somebody edits one of the two.
BOUND_SECS="$(sed -n 's/^\(pub(crate) \)\{0,1\}const PROFILE_FETCH_TIMEOUT: Duration = Duration::from_secs(\([0-9]*\)).*/\2/p' \
  native/barechat_core/src/account.rs | head -1)"
if [[ -z "$BOUND_SECS" ]]; then
  echo "could not read PROFILE_FETCH_TIMEOUT from native/barechat_core/src/account.rs" >&2
  exit 3
fi

say() { printf '\n=== %s\n' "$*"; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# An EXISTING account, the same way tool/linux/wl_scenario.sh finds one:
# WL_USER_A is the suffix, WL_ACCOUNTS the credentials file, and
# scripts/stand_accounts.sh (or WL_ACCOUNTS_CMD) hands back name and password.
# This probe never registers an account on the stand.
: "${WL_USER_A:?set WL_USER_A: the suffix of an EXISTING account (user bc_lin_<suffix> in the accounts file); this probe never registers accounts}"
: "${WL_ACCOUNTS:?set WL_ACCOUNTS: the credentials file}"
export STAND_ACCOUNTS_FILE="$WL_ACCOUNTS" STAND_HOMESERVER="$BARECHAT_HS"
accounts() { "${WL_ACCOUNTS_CMD:-scripts/stand_accounts.sh}" "$@"; }
USER="$(accounts get "$WL_USER_A")" || { echo "account $WL_USER_A not found" >&2; exit 6; }
PASS="$(accounts get "$WL_USER_A" --password)" || { echo "no password for $WL_USER_A" >&2; exit 6; }
[[ -n "$USER" && -n "$PASS" ]] || { echo "empty account or password for $WL_USER_A" >&2; exit 6; }

say "P0 login: $BARECHAT_HS (existing account $USER)"
# The body goes into a 600 file inside $WORK (removed by the trap) and curl
# reads it with --data @file: the password is never on argv. printf is a
# shell builtin, so the password does not reach a process list here either.
json_esc() { local v="${1//\\/\\\\}"; v="${v//\"/\\\"}"; printf '%s' "$v"; }
BODY="$(mktemp "$WORK/login-body.XXXXXX")"
chmod 600 "$BODY"
printf '{"type":"m.login.password","identifier":{"type":"m.id.user","user":"%s"},"password":"%s","initial_device_display_name":"profile-probe"}' \
  "$(json_esc "$USER")" "$(json_esc "$PASS")" > "$BODY"
unset PASS
HTTP_CODE="$(curl -sS --noproxy '*' -o "$WORK/login.json" -w '%{http_code}' \
  -X POST -H 'Content-Type: application/json' \
  --data @"$BODY" \
  "${BARECHAT_HS}/_matrix/client/v3/login")" || {
  echo "curl failed against $BARECHAT_HS" >&2
  exit 5
}
if [[ "$HTTP_CODE" != "200" ]]; then
  # The body of a failed login carries errcode/error, never the password.
  echo "login returned $HTTP_CODE; this probe cannot continue:" >&2
  cat "$WORK/login.json" >&2
  exit 4
fi

read -r USER_ID ACCESS_TOKEN < <(python3 - "$WORK/login.json" <<'PY'
import json, sys
with open(sys.argv[1]) as fh:
    doc = json.load(fh)
print(doc.get('user_id', ''), doc.get('access_token', ''))
PY
)
if [[ -z "$USER_ID" || -z "$ACCESS_TOKEN" ]]; then
  echo "login did not yield a user/token (reply not shown: it may hold a token) — the probe cannot continue" >&2
  exit 4
fi
printf 'signed in as %s (token masked)\n' "$USER_ID"

# The endpoint the app's own display-name getter resolves to. GET, not PUT:
# this measures the read the Settings screen performs on open.
URL="${BARECHAT_HS}/_matrix/client/v3/profile/${USER_ID}"
say "P1 profile GET (display name + avatar in one request)"
# --write-out gives the timing on stdout; the body goes to a file so a large
# profile does not scroll the measurement away.
META="$(curl -sS --noproxy '*' -o "$WORK/profile.json" \
  -w 'http=%{http_code} total=%{time_total}s' \
  -H "Authorization: Bearer ${ACCESS_TOKEN}" \
  "$URL")" || { echo "curl failed against $BARECHAT_HS" >&2; exit 5; }
printf '%s\n' "$META"

TOTAL="$(sed -n 's/.*total=\([0-9.]*\)s.*/\1/p' <<<"$META")"
CODE="$(sed -n 's/.*http=\([0-9]*\).*/\1/p' <<<"$META")"

say "P2 verdict"
printf 'bound (PROFILE_FETCH_TIMEOUT) = %ss, measured = %ss, http = %s\n' \
  "$BOUND_SECS" "$TOTAL" "$CODE"

python3 - "$TOTAL" "$BOUND_SECS" "$CODE" <<'PY'
import sys
total, bound, code = float(sys.argv[1]), float(sys.argv[2]), int(sys.argv[3])
if code != 200:
    print('FAIL http %d — the endpoint under test did not answer 200' % code)
    raise SystemExit(1)
if total >= bound:
    print('FAIL profile round trip %.3fs is NOT inside the %.0fs the binary enforces;'
          ' the bound is tighter than the network in front of it' % (total, bound))
    raise SystemExit(1)
headroom = bound - total
print('PASS profile round trip %.3fs inside the %.0fs bound (%.0f%% headroom)'
      % (total, bound, 100.0 * headroom / bound))
PY

say "repeat"
echo "re-run this script; it signs in as the existing account $USER and creates nothing."