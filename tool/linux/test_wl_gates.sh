#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_GATES
# purpose: Offline test of the gate verdicts of the live scenario: the raw /messages reader of
#   wl_peer.py is run against a local stub server that serves fixture chunks, and its output line
#   is fed to the verdict functions of wl_gates_lib.sh.
# intent: Both directions are checked for every gate: G2 is RED when the raw chunk holds a
#   cleartext m.reaction and GREEN when the new event from A is only m.room.encrypted; G1 is RED on the
#   placeholder and GREEN on the last message; a message count that grows is RED; a typed line
#   with a lost tail is "truncated". WL_TEST_MUTATE=1 breaks the cleartext check and the placeholder
#   check and the chip evidence (label text and chip-shaped patch) in a copy; the test must then end red.
#   The chip cases read real frames of a live run (fixtures/g2_*.png) through tesseract (rus+eng) and
#   ImageMagick, so they need those tools; without them each of those cases FAILS, it is never skipped.
# context: Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1. Needs python3.
# END_TEST_WL_GATES
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'kill $srv 2>/dev/null; rm -rf "$tmp"' EXIT
cp "$here/wl_gates_lib.sh" "$tmp/lib.sh"
if [ "${WL_TEST_MUTATE:-0}" = 1 ]; then
  sed -i 's/\[ "\$pr" -gt 0 \]/[ "$pr" -gt 99 ]/; s/\*"пока нет сообщений"\*|\*"no messages yet"\*/*"zzz-never"*/; s/\*реакци\*|\*reaction\*|\*нажмите\*/*zzz-never*/; s/-ge 20 \]/-ge 999999 ]/; s/\[ -n "\$t" \] \&\&/[ -n "" ] \&\&/; s/\*"\$5"\*) why="\${why:+\$why; }text still shown on A"/*"zzz-never"*) why="x"/; s/\[ "\$ma" -gt 0 \]/[ "$ma" -gt -9 ]/; s/\[ "\$6" = "\$7" \] ||/[ 1 = 1 ] ||/' "$tmp/lib.sh"
fi
# shellcheck source=/dev/null
. "$tmp/lib.sh"
# a stub homeserver: /messages serves the fixture named by the file $tmp/chunk
cat >"$tmp/srv.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        b = open(sys.argv[2], "rb").read()
        self.send_response(200); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
port=$((20000 + RANDOM % 20000))
python3 "$tmp/srv.py" "$port" "$tmp/chunk" & srv=$!
printf tok >"$tmp/tok"; chmod 600 "$tmp/tok"
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break; sleep 0.2; done
raw() { WL_HS_URL="http://127.0.0.1:$port" python3 "$here/wl_peer.py" raw "$tmp/tok" '!r:x' "$1"; }
A='"sender":"@bc_lin_a1:x"'; B='"sender":"@bc_lin_b1:x"'
# fixtures
chunk_before='{"chunk":[{"type":"m.room.encrypted",'"$B"'},{"type":"m.room.create",'"$A"'}]}'
chunk_enc='{"chunk":[{"type":"m.room.encrypted",'"$A"'},{"type":"m.room.encrypted",'"$B"'}]}'
chunk_plain='{"chunk":[{"type":"m.reaction",'"$A"'},{"type":"m.room.encrypted",'"$A"'},{"type":"m.room.encrypted",'"$B"'}]}'
chunk_none='{"chunk":[{"type":"m.room.encrypted",'"$B"'}]}'
chunk_redact='{"chunk":[{"type":"m.room.redaction",'"$A"'},{"type":"m.room.encrypted",'"$A"'},{"type":"m.room.encrypted",'"$B"'}]}'
serve() { printf '%s' "$1" >"$tmp/chunk"; raw bc_lin_a1; }
before="$(serve "$chunk_before")"
l_enc="$(serve "$chunk_enc")"; l_plain="$(serve "$chunk_plain")"; l_none="$(serve "$chunk_none")"; l_red="$(serve "$chunk_redact")"
n=0; bad=""
not() { ! "$@"; }
t() { local name="$1"; shift; n=$((n + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
v() { case "$(g_wire_verdict "$1" "$2")" in "$3"*) return 0 ;; *) return 1 ;; esac; }
t peer_reads_counts test "$l_plain" = "raw ok plain_reactions=1 encrypted_from_sender=1 redactions_from_sender=0 plain_messages_from_sender=0"
t peer_encrypted_only test "$l_enc" = "raw ok plain_reactions=0 encrypted_from_sender=1 redactions_from_sender=0 plain_messages_from_sender=0"
t peer_counts_redaction test "${l_red#*redactions_from_sender=}" = "1 plain_messages_from_sender=0"
t g2_green_encrypted_only v "$before" "$l_enc" "GREEN"
t g2_red_cleartext_reaction v "$before" "$l_plain" "RED: reaction left the app as cleartext"
t g2_blocked_nothing_sent v "$before" "$l_none" "BLOCKED"
t g2_blocked_unreadable v "raw failed http=500" "$l_enc" "BLOCKED"
t g2_cleartext_wins_over_encrypted v "$before" "$l_plain" "RED"
t count_green test "$(g_count_verdict 3 3 | cut -c1-5)" = GREEN
t count_red_growth test "$(g_count_verdict 3 4 | cut -c1-3)" = RED
t count_blocked_empty test "$(g_count_verdict 3 '' | cut -c1-7)" = BLOCKED
t g1_red_placeholder test "$(g_preview_verdict "чаты scn-1 пока нет сообщений" last-1 | cut -c1-3)" = RED
t g1_red_placeholder_en test "$(g_preview_verdict "chats scn-1 no messages yet" last-1 | cut -c1-3)" = RED
t g1_green_last_message test "$(g_preview_verdict "чаты scn-1 last-1 сейчас" last-1 | cut -c1-5)" = GREEN
t g1_blocked_unknown test "$(g_preview_verdict "чаты scn-1" last-1 | cut -c1-7)" = BLOCKED
t typed_ok test "$(g_typed_class "hello from b")" = ok
t typed_ok_ocr_noise test "$(g_typed_class "© т _ hello fromsb >")" = ok
t typed_truncated_from test "$(g_typed_class "hello from")" = truncated
t lost_placeholder test "$(g_typed_class "ir сообщение..." "")" = lost
t lost_placeholder_en test "$(g_typed_class "message..." "")" = lost
t counter_ok test "$(g_typed_class "" 12)" = ok
t counter_wins_over_text test "$(g_typed_class "hello from b" 1)" = truncated
t counter_truncated test "$(g_typed_class "" 1)" = truncated
t counter_extra test "$(g_typed_class "" 24)" = extra
t counter_zero_unread test "$(g_typed_class "" 0)" = unread
t typed_truncated test "$(g_typed_class "h")" = truncated
t typed_truncated_mid test "$(g_typed_class "hello fr")" = truncated
t typed_unread test "$(g_typed_class "")" = unread
t focus_probe_seen test "$(g_focus_state 1)" = focus
t focus_probe_sample test "$(g_focus_state 12)" = focus
t focus_probe_absent test "$(g_focus_state "")" = lost-focus
t focus_probe_zero test "$(g_focus_state 0)" = lost-focus
# ---- reaction chip, on real frames: b-05/a-07b are before, b-06/a-09 after a reaction, b-07 after the revoke ----
fx="$here/testdata/g2"; w=hello-from-b-180737
cs() { g_chip_state "$fx/g2_$1.png" "$w"; }
# the 134827 run: B's own bubble (right-aligned, pale label on blue) lost the chip under the old
# bubble-colour strip (2409 px against a 2400 limit) — a false RED on a frame that shows the chip
w2=hello-from-b-134827
cs2() { g_chip_state "$fx/g2_134827_$1.png" "$w2"; }
have_ocr() { command -v magick >/dev/null && command -v tesseract >/dev/null && tesseract --list-langs 2>&1 | grep -qx rus; }
if have_ocr; then
  sBb="$(cs b-05-before-react)"; sBa="$(cs b-06-react-b)"; sAb="$(cs a-07b-before-react-a)"; sAa="$(cs a-09-react-a)"; sRb="$(cs b-07-revoke-b)"
  s2b="$(cs2 b-05-before-react)"; s2a="$(cs2 b-06-react-b)"
else sBb=x; sBa=x; sAb=x; sAa=x; sRb=x; s2b=x; s2a=x; bad="$bad ocr_tools_missing"; fi
t chip_states_real test "$sBb $sBa $sAb $sAa" = "none chip none chip"
t chip_states_own_bubble_134827 test "$s2b $s2a" = "none chip"
t g2_both_green_own_bubble_134827 test "$(g_both_verdict "$sAb" "$sAa" "$s2b" "$s2a" | cut -c1-5)" = GREEN
t g2_both_green_real_frames test "$(g_both_verdict "$sAb" "$sAa" "$sBb" "$sBa" | cut -c1-5)" = GREEN
t g2_both_red_no_change test "$(g_both_verdict "$sBb" "$(cs b-05-before-react)" "$sBb" "$(cs b-05-before-react)" | cut -c1-3)" = RED
t g2_both_red_one_side test "$(g_both_verdict "$sAb" "$sAa" "$sBb" "$sBb" | cut -c1-3)" = RED
t g2_both_blocked_chip_before test "$(g_both_verdict "$sBa" "$sBa" "$sBb" "$sBa" | cut -c1-7)" = BLOCKED
t g2_both_blocked_chip_before_b_only test "$(g_both_verdict none chip chip chip | cut -c1-7)" = BLOCKED
t g2_both_blocked_chip_before_b_stays test "$(g_both_verdict none none chip none | cut -c1-7)" = BLOCKED
t g2_both_blocked_no_text test "$(g_both_verdict none none none notext | cut -c1-7)" = BLOCKED
t chip_notext_other_word test "$(g_chip_state "$fx/g2_b-06-react-b.png" qqqzzzxx)" = notext
# revoke: the real revoke frame still has the chip and a new "Сообщение удалено" bubble and a count of 2
dl=0; case "$(g_ocr_text "$fx/g2_b-07-revoke-b.png")" in *"сообщение удалено"*) dl=1 ;; esac
rv="$(g_revoke_verdict none "$sRb" "$dl" 1 2 1)"
t revoke_red_real_frame test "${rv%%:*}" = RED
t revoke_names_deleted_bubble test -n "$(printf '%s' "$rv" | grep 'Сообщение удалено')"
t revoke_green_clean test "$(g_revoke_verdict none none 0 1 1 1 | cut -c1-5)" = GREEN
t revoke_red_new_bubble_only test "$(g_revoke_verdict none none 1 1 1 1 | cut -c1-3)" = RED
t revoke_red_count_grew test "$(g_revoke_verdict none none 0 1 2 1 | cut -c1-3)" = RED
t revoke_red_chip_stays test "$(g_revoke_verdict chip none 0 1 1 1 | cut -c1-3)" = RED
t revoke_red_no_redaction test "$(g_revoke_verdict none none 0 1 1 0 | cut -c1-3)" = RED
# ---- B's chat list: a real frame (b_list_scn-210504.png, OCR reads the name as "$сп-210504") ----
if have_ocr; then
  lt_yes="$(g_ocr_text "$here/testdata/b_list_scn-210504.png")"; lt_no="$(g_ocr_text "$here/testdata/b_list_noroom.png")"
else lt_yes=x; lt_no=x; bad="$bad ocr_tools_missing_list"; fi
t b_list_green_real_frame g_room_listed "$lt_yes" scn-210504
t b_list_red_without_room not g_room_listed "$lt_no" scn-210504
t b_list_red_other_room not g_room_listed "$lt_yes" scn-999999
t b_list_garbled_prefix g_room_listed 'чаты (1) $сп-210504 пока нет сообщений' scn-210504
t b_list_regex_is_digits_bounded test "$(g_room_re scn-210504)" = '(^|[^0-9])210504([^0-9]|$)'
t b_list_foreign_longer_digits_not_matched not g_room_listed 'чаты $сп-2105041 x' scn-210504
t b_list_cyrillic_prefix_own_digits g_room_listed 'чаты $сп-210504' scn-210504
# ---- delete gate verdicts (texts as OCR gives them) ----
dA0="чаты del-1 привет"; dB0="del-1 привет"; dA1="чаты сообщение удалено привет"; dB1="сообщение удалено привет"
dv() { case "$(g_delete_verdict "$dA0" "$dB0" "$1" "$2" del-1 "$3" "$4" api)" in "$5"*) return 0 ;; *) return 1 ;; esac; }
t del_green dv "$dA1" "$dB1" 3 3 GREEN
t del_green_en dv "чаты message deleted" "message deleted" 3 3 GREEN
t del_red_text_still_on_a dv "$dA1 del-1" "$dB1" 3 3 RED
t del_red_text_still_on_b dv "$dA1" "$dB1 del-1" 3 3 RED
t del_red_no_marker_on_b dv "$dA1" "привет" 3 3 RED
t del_red_no_marker_on_a dv "привет" "$dB1" 3 3 RED
t del_red_count_changed dv "$dA1" "$dB1" 3 4 RED
t del_blocked_count_unread dv "$dA1" "$dB1" 3 "" BLOCKED
t del_blocked_never_appeared test "$(g_delete_verdict "чаты" "$dB0" "$dA1" "$dB1" del-1 3 3 api | cut -c1-7)" = BLOCKED
t del_red_marker_already_before test "$(g_delete_verdict "$dA1 del-1" "$dB0" "$dA1 del-1" "$dB1" del-1 3 3 api | cut -c1-3)" = RED
t del_row_names_path test -n "$(g_delete_verdict "$dA0" "$dB0" "$dA1" "$dB1" del-1 3 3 api | grep 'path api')"
kill "$srv" 2>/dev/null
if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi
echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1
