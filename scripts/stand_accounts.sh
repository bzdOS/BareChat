#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Register and look up throwaway test accounts on a Matrix test stand.
#
#   scripts/stand_accounts.sh register <suffix>   create <prefix><suffix>
#   scripts/stand_accounts.sh get <suffix>        print the user name
#   scripts/stand_accounts.sh get <suffix> --password   print the password
#
# Environment (set by the caller; nothing is defaulted here):
#   STAND_HOMESERVER      base URL of the homeserver, e.g. scheme://host:port
#   STAND_ACCOUNTS_FILE   credentials file; created 600 under umask 077
#   STAND_USER_PREFIX     optional user-name prefix, bc_[a-z]+_ ; default bc_lin_
#
# The password is generated here, sent on stdin (never in argv), written only
# to the file under flock, and never printed by `register`. `get` prints it
# only when asked with --password, for use in command substitution.
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY

die() { printf 'stand_accounts: %s\n' "$*" >&2; exit 1; }

cmd="${1:-}"; suffix="${2:-}"
[ -n "$cmd" ] && [ -n "$suffix" ] || die "usage: $0 register|get <suffix> [--password]"
case "$suffix" in *[!a-z0-9]*|'') die "suffix must be [a-z0-9]+";; esac
: "${STAND_ACCOUNTS_FILE:?STAND_ACCOUNTS_FILE is not set}"
prefix="${STAND_USER_PREFIX:-bc_lin_}"
[[ "$prefix" =~ ^bc_[a-z]+_$ ]] || die "STAND_USER_PREFIX must match bc_[a-z]+_"
user="${prefix}${suffix}"
umask 077

case "$cmd" in
register)
  : "${STAND_HOMESERVER:?STAND_HOMESERVER is not set}"
  touch "$STAND_ACCOUNTS_FILE"; chmod 600 "$STAND_ACCOUNTS_FILE"
  exec 9>>"$STAND_ACCOUNTS_FILE"
  flock 9
  if grep -q "^${user}=" "$STAND_ACCOUNTS_FILE"; then
    die "$user already recorded in the accounts file"
  fi
  pw="$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n' | head -c 24)"
  [ "${#pw}" -ge 16 ] || die "could not generate a password"
  resp="$(mktemp)"; trap 'rm -f "$resp"' EXIT
  url="${STAND_HOMESERVER%/}/_matrix/client/v3/register"
  # Step 1: the server answers 401 with a UIA session id (some servers insist on it).
  curl -sS -o "$resp" -X POST -H 'Content-Type: application/json' -d '{}' "$url" || die "request failed"
  sess="$(grep -o '"session":"[^"]*"' "$resp" | head -1 | cut -d'"' -f4 || true)"
  auth='{"type":"m.login.dummy"}'
  [ -z "$sess" ] || auth="$(printf '{"type":"m.login.dummy","session":"%s"}' "$sess")"
  body="$(printf '{"auth":%s,"username":"%s","password":"%s","inhibit_login":true}' "$auth" "$user" "$pw")"
  code="$(printf '%s' "$body" | curl -sS -o "$resp" -w '%{http_code}' \
      -H 'Content-Type: application/json' --data-binary @- "$url")" || die "request failed"
  if [ "$code" != 200 ]; then
    die "register $user: HTTP $code $(grep -o '"errcode":"[A-Z_]*"' "$resp" | head -1)"
  fi
  printf '%s=%s\n' "$user" "$pw" >&9
  printf 'registered %s\n' "$user"
  ;;
get)
  line="$(grep "^${user}=" "$STAND_ACCOUNTS_FILE" | tail -1)" || die "$user not in the accounts file"
  if [ "${3:-}" = "--password" ]; then printf '%s\n' "${line#*=}"; else printf '%s\n' "$user"; fi
  ;;
*) die "unknown command: $cmd";;
esac
