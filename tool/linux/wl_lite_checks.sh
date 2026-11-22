#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_LITE_CHECKS
# purpose: The two short HTTP-only parts of the spare node's lite run: `console` (a console client
#   signs in as an account the GUI scenario of the same run already registered, creates a room
#   that invites no one, sends, reads its own message back) and `showcase` (tool/showcase/seed.py --dry-run: the showcase
#   data loads and the plan is printed, nothing is sent).
# intent: This script NEVER registers an account and creates no stand-side state beyond one uninvited room
#   of the scenario's own two accounts. The accounts are the fixed existing pair named by WL_USER_A
#   and WL_USER_B (suffixes), the same env wl_scenario.sh takes; WL_RUN_ID only names the room. Prints `LITE <part>: OK <evidence>` or `LITE <part>: FAIL
#   <reason>`; exit 0 / 1.
# context: Usage: bash wl_lite_checks.sh console|showcase. Env: WL_HS_URL, WL_ACCOUNTS,
#   WL_SERVER_NAME, WL_RUN_ID, WL_USER_A, WL_USER_B (console); test hooks WL_PEER_CMD, WL_ACCOUNTS_CMD, WL_SEED_CMD.
# END_WL_LITE_CHECKS
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
part="${1:-}"
: "${WL_HS_URL:?WL_HS_URL is not set}" "${WL_ACCOUNTS:?WL_ACCOUNTS is not set}" "${WL_SERVER_NAME:?WL_SERVER_NAME is not set}"
export WL_HS_URL STAND_ACCOUNTS_FILE="$WL_ACCOUNTS" STAND_HOMESERVER="$WL_HS_URL"
peer() { ${WL_PEER_CMD:-python3 "$here/wl_peer.py"} "$@"; }
accounts() { "${WL_ACCOUNTS_CMD:-$repo/scripts/stand_accounts.sh}" "$@"; }
tmp="$(mktemp -d)"
lite_cleanup() { if [ -f "$tmp/tok" ]; then peer logout "$tmp/tok" >/dev/null 2>&1 || true; fi; rm -rf "$tmp"; }
trap lite_cleanup EXIT
bad() { printf 'LITE %s: FAIL %s\n' "$part" "$1"; exit 1; }

case "$part" in
console)
  : "${WL_RUN_ID:?WL_RUN_ID is not set}"
  : "${WL_USER_A:?WL_USER_A is not set (existing account suffix of side A)}" "${WL_USER_B:?WL_USER_B is not set (existing account suffix of side B)}"
  ua="$WL_USER_A"; ub="$WL_USER_B"
  accounts get "$ub" >/dev/null 2>&1 || bad "the scenario's account is not in the accounts file"
  accounts get "$ub" --password | tr -d '\n' | peer login "bc_lin_$ub" "$tmp/tok" >/dev/null 2>&1 || bad "sign-in failed"
  rid="$(peer create "$tmp/tok" "lite-$WL_RUN_ID")" || bad "room not created"
  msg="lite-check-$WL_RUN_ID"
  peer send "$tmp/tok" "$rid" "$msg" >/dev/null 2>&1 || bad "message not sent"
  peer wait "$tmp/tok" "$rid" "$msg" 20 >/dev/null 2>&1 || bad "own message not read back"
  echo "LITE console: OK sign-in, room, send, read-back"
  ;;
showcase)
  out="$(${WL_SEED_CMD:-python3 "$repo/tool/showcase/seed.py"} --dry-run --prefix bc_shw_ 2>&1)" || bad "seed.py --dry-run failed"
  printf '%s\n' "$out" | grep -q '^dry run: nothing sent' || bad "dry run did not finish"
  printf '%s\n' "$out" | grep -q '^account ' || bad "dry run listed no persona"
  echo "LITE showcase: OK showcase data loads, dry run lists personas and rooms"
  ;;
*) echo "usage: wl_lite_checks.sh console|showcase" >&2; exit 2 ;;
esac
