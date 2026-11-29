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
# with a comment on it, so this measures it: one register, one authenticated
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
# profile endpoint needs is not something `bc_console` prints (its `register`
# output carries the user id and device id only), so using it would mean a
# `cargo build` in front of every run to obtain nothing usable. What is timed
# here is the network and the server — the part the bound has to cover. The
# client's own cost on top of that is FFI plus a tokio timer.
#
# Repeatable; a fresh user per run:
#   export BARECHAT_HS=http://<stand-host>:<port>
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
  echo "curl is required: the probe registers and reads the profile over HTTP" >&2
  exit 2
fi
if ! command -v python3 >/dev/null; then
  echo "python3 is required: it parses the registration reply" >&2
  exit 2
fi

# The number under test, read out of the source rather than repeated here.
# A probe that asserts against its own copy of the constant proves nothing the
# day somebody edits one of the two.
BOUND_SECS="$(sed -n 's/^const PROFILE_FETCH_TIMEOUT: Duration = Duration::from_secs(\([0-9]*\)).*/\1/p' \
  native/barechat_core/src/lib.rs | head -1)"
if [[ -z "$BOUND_SECS" ]]; then
  echo "could not read PROFILE_FETCH_TIMEOUT from native/barechat_core/src/lib.rs" >&2
  exit 3
fi

STAMP="$(date +%H%M%S)"
# Two runs inside the same second would ask for the same username and the
# second one would be refused (measured: the second POST in the same second
# answers 401 with no flow it can finish), so the names carry randomness.
USER="probe_${STAMP}_$$"
PASS="TmpPass-$(date +%s)-${RANDOM}-x"

say() { printf '\n=== %s\n' "$*"; }
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

say "P0 register: $BARECHAT_HS"
# The same endpoint matrix-sdk's register goes to, with a password so the
# stand hands back a token. This stand asks for user interaction first and
# offers `m.login.dummy` (the stage that requires no input — the core's
# register_with_uia_loop walks the same flow), so the first POST comes back
# 401 with a session to continue and the second one carries that stage.
POST_REGISTER() { # $1 = extra JSON for the request body
  curl -sS --noproxy '*' -o "$WORK/register.json" -w '%{http_code}' \
    -X POST -H 'Content-Type: application/json' \
    --data "{\"username\":\"${USER}\",\"password\":\"${PASS}\",\"initial_device_display_name\":\"profile-probe\"${1}}" \
    "${BARECHAT_HS}/_matrix/client/v3/register"
}

HTTP_CODE="$(POST_REGISTER "")" || {
  echo "curl failed against $BARECHAT_HS" >&2
  exit 5
}
if [[ "$HTTP_CODE" != "200" ]]; then
  UIA_SESSION="$(python3 -c '
import json, sys
with open(sys.argv[1]) as fh:
    doc = json.load(fh)
print(doc.get("session", "") or "")
' "$WORK/register.json" 2>/dev/null || true)"
  if [[ -z "$UIA_SESSION" ]]; then
    echo "register returned $HTTP_CODE with no flow to continue:" >&2
    cat "$WORK/register.json" >&2
    exit 4
  fi
  # The session goes INSIDE `auth`. Measured on this stand 2026-10-04: the same
  # request with `session` as a sibling of `auth` comes back 401 with a fresh
  # session, so the flow restarts instead of completing.
  HTTP_CODE="$(POST_REGISTER ",\"auth\":{\"type\":\"m.login.dummy\",\"session\":\"${UIA_SESSION}\"}")" || {
    echo "curl failed against $BARECHAT_HS" >&2
    exit 5
  }
fi
if [[ "$HTTP_CODE" != "200" ]]; then
  echo "register returned $HTTP_CODE; this probe cannot continue:" >&2
  cat "$WORK/register.json" >&2
  exit 4
fi

read -r USER_ID ACCESS_TOKEN < <(python3 - "$WORK/register.json" <<'PY'
import json, sys
with open(sys.argv[1]) as fh:
    doc = json.load(fh)
print(doc.get('user_id', ''), doc.get('access_token', ''))
PY
)
if [[ -z "$USER_ID" || -z "$ACCESS_TOKEN" ]]; then
  echo "register did not yield a user/token — the probe cannot continue:" >&2
  cat "$WORK/register.json" >&2
  exit 4
fi
printf 'registered %s\n' "$USER_ID"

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
echo "re-run this script (new user per run, STAMP-derived)."
echo "the user it created is a throwaway on the stand: $USER"