#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_LOGIN_FRAMES
# purpose: Login-state classification of the live scenario (login_a, gate ui_login of side B) on real frames.
# intent: Real frames "Chats (0) + first-sync spinner" (testdata/login_*-wait1.png) are SYNCING and the real
#   login forms (testdata/login_*-form1.png) are not (both directions). ui_login of wl_gates.sh is run with
#   scripted frames: form, then syncing past the 39 s budget, then ready, must succeed; syncing forever must
#   fail only after the bounded extra wait; a login form that stays must fail and never count as syncing.
#   login_a decides with the same chats_syncing on the same OCR text (asserted on the real frames).
#   Real tesseract and ImageMagick are needed; missing tools FAIL the test. Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# END_TEST_WL_LOGIN_FRAMES
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
command -v tesseract >/dev/null || { echo "TEST: FAIL tesseract is missing"; exit 1; }
if ! command -v magick >/dev/null; then command -v convert >/dev/null || { echo "TEST: FAIL ImageMagick is missing"; exit 1; }; magick() { convert "$@"; }; fi
out="$T"
eval "$(sed -n '/^ocr() {/,/^}/p' "$here/wl_scenario.sh")"
# OCR is memoised per path (the scripted frames repeat)
eval "$(declare -f ocr | sed '1s/ocr/ocr_raw/')"
ocr() { local k="$T/c.$(printf '%s' "$1" | md5sum | cut -c1-12)"; [ -f "$k" ] || ocr_raw "$1" >"$k"; cat "$k"; }
eval "$(sed -n '/^has_all() {/,/^}/p' "$here/wl_scenario.sh")"
eval "$(sed -n '/^chats_syncing() {/,/^}/p;/^list_needle() /p' "$here/wl_scenario.sh")"
type chats_syncing >/dev/null 2>&1 || { echo "TEST: FAIL chats_syncing is not defined in wl_scenario.sh"; exit 1; }
for f in login_054658-wait1 login_055515-wait1 login_054658-form1 login_055515-form1; do
  t="$(ocr "$here/testdata/$f.png")"
  case "$f" in *wait1) want=0 ;; *) want=1 ;; esac
  chats_syncing "$t"; chk "real frame $f syncing=$want" "$?" "$want"
done
# ui_login with scripted frames
eval "$(sed -n '/^login_state() {/,/^}/p' "$here/wl_gates.sh")"
eval "$(sed -n '/^ui_login_sync_wait() {/,/^}/p' "$here/wl_gates.sh")"
eval "$(sed -n '/^ui_login() {/,/^}/p' "$here/wl_gates.sh")"
type ui_login_sync_wait >/dev/null 2>&1 || { echo "TEST: FAIL ui_login_sync_wait is not defined in wl_gates.sh"; exit 1; }
magick -size 956x1051 xc:'#fafafa' -fill '#222222' -pointsize 22 -annotate +14+118 'Чаты (3)' -annotate +14+168 'Поиск комнат' "$T/ready.png"
D="$here/testdata"; FORM="$D/login_054658-form1.png"; WAIT="$D/login_054658-wait1.png"; READY="$T/ready.png"
sleep() { :; }; wl_input() { cat >/dev/null 2>&1 </dev/null; :; }; pw_of() { echo pw; }
WL_HS_URL=x; shots=0; script=()
shot() { local n=${#script[@]} i=$shots; [ "$i" -lt "$n" ] || i=$((n-1)); last_frame="${script[$i]}"; shots=$((shots+1)); }
run() { shots=0; WL_SYNC_EXTRA=3; ui_login a step >/dev/null 2>&1; rc=$?; }
# form, 13 wait polls syncing (the 39 s budget gone), 2 more syncing, then ready
script=("$FORM"); for i in $(seq 14); do script+=("$WAIT"); done; script+=("$WAIT" "$READY"); run
chk "syncing past 39s budget then ready: signed in" "$rc" 0
# syncing for ever: fails, bounded
script=("$FORM" "$WAIT"); run
chk "syncing for ever: fails" "$rc" 1
[ "$shots" -le $((1 + 13 + 1 + 3)) ]; chk "syncing for ever: bounded polls ($shots)" "$?" 0
# already syncing at the first look
script=("$WAIT" "$WAIT" "$READY"); run; chk "syncing at first look then ready" "$rc" 0
# a real login form that stays is never syncing: fails, no extra sync wait
script=("$FORM"); run; chk "form that stays: fails" "$rc" 1
[ "$shots" -le $((3 * 14 + 1)) ]; chk "form that stays: no sync wait ($shots polls)" "$?" 0
if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1; fi
