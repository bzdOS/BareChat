#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_DECLINE_SELECT
# purpose: which rooms of side A the scenario declines at its start (wl_peer.py select-stale).
# intent: Only pending invites named scn-<digits> or lite-<digits> that are not the current run's
#   room are selected; joined rooms, other names and the current room are never touched.
#   Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# context: Pure selection, no homeserver. Red when the select-stale command is missing.
# END_TEST_WL_DECLINE_SELECT
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
sel() { printf '%b' "$2" | python3 "$here/wl_peer.py" select-stale "$1" 2>&1 | tr '\n' ' '; }

in='!a:x\tscn-111\tinvite\n!b:x\tlite-222\tinvite\n!c:x\tscn-999\tinvite\n!d:x\tscn-333\tjoin\n!e:x\tlite-444\tjoin\n!f:x\tother-room\tinvite\n!g:x\tscn-keep\tinvite\n!h:x\tscn-12x\tinvite\n!hubd-1:x\thubd-team\tinvite\n!i:x\t\tinvite\n'
chk "stale scn and lite invites declined, current kept" "$(sel scn-999 "$in")" '!a:x !b:x '
chk "joined rooms never touched" "$(sel scn-000 "$in" | grep -c '!d:x\|!e:x')" 0
chk "non-matching names never touched" "$(sel scn-999 "$in" | grep -c '!f:x\|!g:x\|!h:x\|!hubd-1:x\|!i:x')" 0
chk "current lite room kept" "$(sel lite-222 "$in")" '!a:x !c:x '
chk "empty list selects nothing" "$(sel scn-1 '')" ''

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1
