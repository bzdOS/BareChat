#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_LITE_CHECKS
# purpose: Offline test of wl_lite_checks.sh with stub peer, accounts and seed commands (no server).
# intent: The console part is OK only when sign-in, room, send and read-back all work with the
#   scenario's existing accounts; the showcase part only when the seed dry run lists personas. Neither
#   part may ever register an account: the accounts stub logs every verb and any `register`, and any
#   seed run without --dry-run, turns the test red. Each stub defect must turn exactly its part red.
#   Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# context: LITE_FAKE_REGISTER=1 makes a copy of the script under test call `accounts register`
#   (falsification of the no-register check).
# END_TEST_WL_LITE_CHECKS
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || fails="$fails ${1// /_}"; [ "$2" = "$3" ] || printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }
S="$T/wl_lite_checks.sh"; cp "$here/wl_lite_checks.sh" "$S"
# the injected register call goes right after the `bad()` line, so it runs for every part
[ -z "${LITE_FAKE_REGISTER:-}" ] || { { sed -n '1,/^bad()/p' "$here/wl_lite_checks.sh"; echo 'accounts register zz >/dev/null 2>&1'; sed -n '/^bad()/,$p' "$here/wl_lite_checks.sh" | sed 1d; } > "$S"; }
# peer stub: LITE_BREAK=login|create|send|wait makes that command fail
cat > "$T/peer" <<'EOS'
[ "${LITE_BREAK:-}" != "$1" ] || { echo broken; exit 1; }
echo "$*" >> "$PEERLOG"
case "$1" in create) echo '!room:x' ;; login) echo SECRETTOKEN > "$3"; echo ok ;; *) echo ok ;; esac
EOS
# accounts stub: logs every verb; LITE_BREAK=noacct makes `get` fail
printf '#!/bin/sh\necho "$1 $2" >> "%s/acclog"\n[ "${LITE_BREAK:-}" != noacct ] || exit 1\nif [ "$1" = get ]; then echo pw; else echo registered; fi\n' "$T" > "$T/acc"; chmod +x "$T/acc"
# seed stub: logs its arguments; prints a dry-run plan only with --dry-run
cat > "$T/seed" <<'EOS'
echo "$*" >> "$SEEDLOG"
case " $* " in *" --dry-run "*) [ "${LITE_BREAK:-}" = seedfail ] && exit 1; echo "account p_x displayname X"; echo "dry run: nothing sent" ;; *) echo "seed done" ;; esac
EOS
export WL_HS_URL=http://x WL_ACCOUNTS="$T/accounts" WL_SERVER_NAME=x WL_RUN_ID=123456 WL_USER_A=fixa WL_USER_B=fixb WL_PEER_CMD="bash $T/peer" WL_ACCOUNTS_CMD="$T/acc" \
  WL_SEED_CMD="bash $T/seed" SEEDLOG="$T/seedlog" PEERLOG="$T/peerlog"
run() { : > "$T/peerlog"; : > "$T/acclog"; : > "$SEEDLOG"; bash "$S" "$1" 2>&1; }
noreg() { chk "$1 registers nothing and seeds only as dry run" "$(grep -c register "$T/acclog" 2>/dev/null; grep -vc -- '--dry-run' "$SEEDLOG" 2>/dev/null)" "$(printf '0\n0')"; }

out="$(run console)"; chk "console green" "$? $out" "0 LITE console: OK sign-in, room, send, read-back"
noreg console
chk "console creates the room without an invitee" "$(grep '^create ' "$T/peerlog" | awk '{print NF}')" 3
chk "console signs in as the fixed pair" "$(grep -c '^get fixb' "$T/acclog" | tr -d ' ' | sed 's/^[1-9][0-9]*$/many/')" many
for b in login create send wait noacct; do
  out="$(LITE_BREAK=$b run console)"; rc=$?
  chk "console red on $b" "$rc $(printf '%s' "$out" | grep -c '^LITE console: FAIL')" "1 1"
done
out="$(run console)"; tf="$(grep '^logout ' "$T/peerlog" | cut -d' ' -f2)"
chk "console logs its session out once, on a token file that is gone" "$(grep -c '^logout ' "$T/peerlog") $([ -n "$tf" ] && [ ! -e "$tf" ] && echo gone)" "1 gone"
out="$(LITE_BREAK=send run console)"; tf="$(grep '^logout ' "$T/peerlog" | cut -d' ' -f2)"
chk "console logs out also when red" "$(grep -c '^logout ' "$T/peerlog") $([ -n "$tf" ] && [ ! -e "$tf" ] && echo gone)" "1 gone"
out="$(WL_RUN_ID= run console)"; chk "console without WL_RUN_ID is red" "$([ $? != 0 ] && echo y)" y
out="$(run showcase)"; chk "showcase green" "$? $out" "0 LITE showcase: OK showcase data loads, dry run lists personas and rooms"
noreg showcase
out="$(LITE_BREAK=seedfail run showcase)"; chk "showcase red when the dry run fails" "$? $(printf '%s' "$out" | grep -c '^LITE showcase: FAIL')" "1 1"
bash "$S" nope >/dev/null 2>&1; chk "unknown part refused" "$?" 2

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1
