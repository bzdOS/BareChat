#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_SYNC_STATE
# purpose: chats_syncing of wl_scenario.sh on the OCR text of real frames.
# intent: A real frame of the app right after sign-in (header «Чаты (0)», spinner, no rows,
#   testdata/login_a_chats0_spinner.png) must read as SYNCING; a list with its search field, a
#   login form and a bare "чаты" must not. Real tesseract (rus+eng) and ImageMagick are needed;
#   when they are missing the test FAILS (never exit 77), the gate must not be skippable.
#   Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# context: red on a wl_scenario.sh without chats_syncing (the function is then absent).
# END_TEST_WL_SYNC_STATE
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
command -v tesseract >/dev/null || { echo "TEST: FAIL tesseract is missing"; exit 1; }
if ! command -v magick >/dev/null; then
  command -v convert >/dev/null || { echo "TEST: FAIL ImageMagick is missing"; exit 1; }
  magick() { convert "$@"; }
fi
command -v identify >/dev/null || { echo "TEST: FAIL identify is missing"; exit 1; }
out="$T"
eval "$(sed -n '/^ocr() {/,/^}/p' "$here/wl_scenario.sh")"
eval "$(sed -n '/^chats_syncing() {/,/^}/p;/^list_needle() /p' "$here/wl_scenario.sh")"
type chats_syncing >/dev/null 2>&1 || { echo "TEST: FAIL chats_syncing is not defined in wl_scenario.sh"; exit 1; }

real="$(ocr "$here/testdata/login_a_chats0_spinner.png")"
echo "OCR of the real frame: $real" >&2
chats_syncing "$real"; chk "real chats0 spinner frame is syncing" "$?" 0
chats_syncing "чаты (83) поиск комнат все 8"; chk "list with search field is not syncing" "$?" 1
chats_syncing "чаты (83) < поиск комна co все 8"; chk "list with the cut placeholder is not syncing" "$?" 1
chats_syncing "вход в barechat имя пользователя"; chk "login form is not syncing" "$?" 1
chats_syncing "чаты сообщение"; chk "bare header without a count is not syncing" "$?" 1
chats_syncing "chats (0)"; chk "english header is syncing" "$?" 0
l="$T/list.png"
magick -size 956x1051 xc:'#fafafa' -fill '#222222' -pointsize 22 -annotate +14+118 'Чаты (3)' \
  -annotate +14+168 'Поиск комнат' "$l"
chats_syncing "$(ocr "$l")"; chk "drawn list frame is not syncing" "$?" 1

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1; fi
