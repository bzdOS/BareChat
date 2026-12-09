#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_SYNC_STATE
# purpose: chats_syncing of wl_scenario.sh on the accessibility-tree text (no frame, no OCR).
# intent: A tree right after sign-in (header «Чаты (0)», no search field) reads as SYNCING; a list with its
#   search field, a login form and a bare "чаты" must not. Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# context: red on a wl_scenario.sh without chats_syncing (the function is then absent).
# END_TEST_WL_SYNC_STATE
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
. "$here/l10n_re.sh"
eval "$(sed -n '/^chats_syncing() {/,/^}/p;/^list_needle() /p' "$here/wl_scenario.sh")"
type chats_syncing >/dev/null 2>&1 || { echo "TEST: FAIL chats_syncing is not defined in wl_scenario.sh"; exit 1; }
chats_syncing "чаты (0)"; chk "chats0 tree is syncing" "$?" 0
chats_syncing "чаты (83) поиск комнат все 8"; chk "list with search field is not syncing" "$?" 1
chats_syncing "chats (3) search rooms all"; chk "english list with search field is not syncing" "$?" 1
chats_syncing "вход в barechat имя пользователя"; chk "login form is not syncing" "$?" 1
chats_syncing "чаты сообщение"; chk "bare header without a count is not syncing" "$?" 1
chats_syncing "chats (0)"; chk "english header is syncing" "$?" 0
if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1; fi
