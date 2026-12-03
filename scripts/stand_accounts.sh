#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAND_ACCOUNTS
# purpose: Register and look up throwaway accounts on a test stand.
# intent: Registration works against servers that accept dummy auth in one request and against servers that demand a User-Interactive Auth session first.
# context: See usage below; the register step posts once, then repeats with the session on 401.
# END_STAND_ACCOUNTS
#
# Register and look up throwaway test accounts on a Matrix test stand.
#
#   scripts/stand_accounts.sh register <suffix>   create <prefix><suffix>
#   scripts/stand_accounts.sh get <suffix>        print the user name
#   scripts/stand_accounts.sh get <suffix> --password   print the password
#   scripts/stand_accounts.sh passwd [--apply|--check] NAME... | --prefix bc_xxx_
#       change the password of bc_* accounts through the homeserver API
#       (default: dry run, prints names only; --apply changes; --check logs in
#       with the password from the file and prints LOGIN_OK|LOGIN_FAIL <name>)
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

ncurl() { env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY curl "$@"; }

# passwd: names (or a prefix) -> API login with the old password, account
# password change, then the file line replaced. No password reaches argv,
# stdout or stderr: bodies and the token header go through stdin / a 600 file.
passwd_main() {
  local mode=dry prefix="" names=() n
  while [ $# -gt 0 ]; do
    case "$1" in
      --apply) mode=apply;;
      --check) mode=check;;
      --prefix) shift; prefix="${1:-}"; [[ "$prefix" =~ ^bc_[a-z]+_$ ]] || die "--prefix must match bc_[a-z]+_";;
      -*) die "unknown option: $1";;
      *) names+=("$1");;
    esac
    shift
  done
  for n in "${names[@]+"${names[@]}"}"; do
    [[ "$n" =~ ^bc_[a-z]+_[a-z0-9]+$ ]] || die "refused: only bc_* accounts ($n)"
  done
  [ -n "$prefix" ] || [ "${#names[@]}" -gt 0 ] || die "passwd: give names or --prefix"
  [ -z "$prefix" ] || [ "${#names[@]}" -eq 0 ] || die "passwd: names or --prefix, not both"
  [ -f "$STAND_ACCOUNTS_FILE" ] || die "accounts file missing"
  if [ -n "$prefix" ]; then
    mapfile -t names < <({ cut -d= -f1 "$STAND_ACCOUNTS_FILE" | grep -E "^${prefix}[a-z0-9]+$"
      grep -E '^[A-Z0-9_]+_USER=' "$STAND_ACCOUNTS_FILE" | cut -d= -f2- | grep -E "^${prefix}[a-z0-9]+$"; } | sort -u || true)
  fi
  [ "$mode" != dry ] || { for n in "${names[@]+"${names[@]}"}"; do printf 'WOULD_CHANGE %s\n' "$n"; done; return 0; }
  : "${STAND_HOMESERVER:?STAND_HOMESERVER is not set}"
  local rc=0; base="${STAND_HOMESERVER%/}/_matrix/client/v3"
  resp="$(mktemp)"; hdr="$(mktemp)"; trap 'rm -f "$resp" "$hdr"' EXIT
  for n in "${names[@]+"${names[@]}"}"; do
    if [ "$mode" = check ]; then
      if acct_login "$n" "$(acct_pw "$n")"; then printf 'LOGIN_OK %s\n' "$n"; else printf 'LOGIN_FAIL %s\n' "$n"; rc=1; fi
    else
      acct_change "$n" || rc=1
    fi
  done
  return $rc
}

# key of the file line holding the password: "<name>" or "<X>_PASS" for an X_USER pair
acct_key() {
  if grep -q "^$1=" "$STAND_ACCOUNTS_FILE"; then printf '%s' "$1"; return; fi
  local k; k="$(grep -m1 -E "^[A-Z0-9_]+_USER=$1\$" "$STAND_ACCOUNTS_FILE" | cut -d= -f1)" || true
  [ -n "$k" ] && printf '%s_PASS' "${k%_USER}"
}
acct_pw() { local k; k="$(acct_key "$1")" || true; [ -n "$k" ] || return 0
  grep "^${k}=" "$STAND_ACCOUNTS_FILE" | tail -1 | cut -d= -f2-; }
# login: prints nothing; the token stays in $tok
acct_login() {
  [ -n "$2" ] || return 1
  local code
  code="$(printf '{"type":"m.login.password","identifier":{"type":"m.id.user","user":"%s"},"password":"%s"}' "$1" "$2" |
    ncurl -sS -o "$resp" -w '%{http_code}' -H 'Content-Type: application/json' --data-binary @- "$base/login" 2>/dev/null)" || return 1
  [ "$code" = 200 ] || return 1
  tok="$(grep -o '"access_token" *: *"[^"]*"' "$resp" | head -1 | cut -d'"' -f4)"
  [ -n "$tok" ]
}
# replace one key's value in the file atomically, mode kept
acct_store() {
  local tmp; tmp="$(mktemp "$STAND_ACCOUNTS_FILE.XXXXXX")" || return 1
  KEY="$1" NEWPW="$2" awk 'BEGIN{FS=OFS="="} $1==ENVIRON["KEY"]{print ENVIRON["KEY"] "=" ENVIRON["NEWPW"]; next} {print}' \
    "$STAND_ACCOUNTS_FILE" > "$tmp" && chmod --reference="$STAND_ACCOUNTS_FILE" "$tmp" && mv -f "$tmp" "$STAND_ACCOUNTS_FILE" || { rm -f "$tmp"; return 1; }
}
acct_change() {
  local u="$1" old new key code sess auth
  key="$(acct_key "$u")" || true; old="$(acct_pw "$u")"
  if [ -z "$key" ] || [ -z "$old" ]; then printf 'FAIL %s not in the accounts file\n' "$u"; return 1; fi
  acct_login "$u" "$old" || { printf 'FAIL %s login with the recorded password\n' "$u"; return 1; }
  new="$(head -c 24 /dev/urandom | base64 | tr -d '/+=\n' | head -c 24)"
  [ "${#new}" -ge 16 ] || { printf 'FAIL %s could not generate a password\n' "$u"; return 1; }
  printf 'Authorization: Bearer %s\n' "$tok" > "$hdr"
  post() { printf '{"auth":%s,"new_password":"%s","logout_devices":false}' "$1" "$new" |
    ncurl -sS -o "$resp" -w '%{http_code}' -H 'Content-Type: application/json' -H @"$hdr" --data-binary @- "$base/account/password" 2>/dev/null; }
  # file first (the new value must never exist only in memory), rolled back on failure
  acct_store "$key" "$new" || { printf 'FAIL %s could not update the file\n' "$u"; return 1; }
  auth="$(printf '{"type":"m.login.password","identifier":{"type":"m.id.user","user":"%s"},"user":"%s","password":"%s"}' "$u" "$u" "$old")"
  code="$(post "$auth")" || code=000
  if [ "$code" = 401 ]; then
    sess="$(grep -o '"session" *: *"[^"]*"' "$resp" | head -1 | cut -d'"' -f4 || true)"
    if [ -n "$sess" ]; then
      auth="$(printf '{"type":"m.login.password","identifier":{"type":"m.id.user","user":"%s"},"user":"%s","password":"%s","session":"%s"}' "$u" "$u" "$old" "$sess")"
      code="$(post "$auth")" || code=000
    fi
  fi
  if [ "$code" != 200 ]; then
    acct_store "$key" "$old" || printf 'FAIL %s file rollback failed\n' "$u"
    printf 'FAIL %s HTTP %s %s\n' "$u" "$code" "$(grep -o '"errcode" *: *"[A-Z_]*"' "$resp" | head -1)"
    return 1
  fi
  printf 'CHANGED %s\n' "$u"
}

if [ "${1:-}" = passwd ]; then
  shift
  : "${STAND_ACCOUNTS_FILE:?STAND_ACCOUNTS_FILE is not set}"
  umask 077
  passwd_main "$@"
  exit $?
fi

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
  # User-Interactive Auth in two steps. Step 1: the full request without auth. A
  # server that needs UIA answers 401 (or flows + session); step 2 repeats the
  # same request with m.login.dummy and that session. A server that accepts the
  # first request outright is done after step 1.
  # The stand is LAN-local: the caller's proxy must never see these requests
  # (a proxy in the environment has answered 502 for the stand's address).
  post() { printf '%s' "$1" | curl -sS --max-time 30 --noproxy '*' -o "$resp" -w '%{http_code}' \
      -H 'Content-Type: application/json' --data-binary @- "$url"; }
  fields="$(printf '"username":"%s","password":"%s","inhibit_login":true' "$user" "$pw")"
  code="$(post "{$fields}")" || die "request failed"
  if [ "$code" = 401 ] || { [ "$code" != 200 ] && grep -q '"flows"' "$resp" && grep -q '"session"' "$resp"; }; then
    sess="$(grep -o '"session" *: *"[^"]*"' "$resp" | head -1 | cut -d'"' -f4 || true)"
    auth='{"type":"m.login.dummy"}'
    [ -z "$sess" ] || auth="$(printf '{"type":"m.login.dummy","session":"%s"}' "$sess")"
    code="$(post "{\"auth\":$auth,$fields}")" || die "request failed"
  fi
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
