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
#   The repeat room check reads the header off the committed frames of the wrong-room run of 30.11
#   (testdata/r_repeat_*.png): a clean "12 символов" in another room's composer counted ok there, the
#   header of the same frame is what must separate the run's room from the room the click opened.
# context: Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1. Needs python3.
# END_TEST_WL_GATES
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"; trap 'kill $srv 2>/dev/null; rm -rf "$tmp"' EXIT
cp "$here/wl_gates_lib.sh" "$tmp/lib.sh"
if [ "${WL_TEST_MUTATE:-0}" = 1 ]; then
  sed -i 's/-threshold 75% -negate/-threshold 99% -negate/' "$tmp/lib.sh"
  sed -i 's/\[ "\$pr" -gt 0 \]/[ "\$pr" -gt 99 ]/; s/\*"пока нет сообщений"\*|\*"no messages yet"\*/*"zzz-never"*/; s/\*реакци\*|\*reaction\*|\*нажмите\*/*zzz-never*/; s/-ge 20 \]/-ge 999999 ]/; s/n < 200/n < 999999/; s/\[ -n "\$t" \] \&\&/[ -n "" ] \&\&/; s/\*"\$5"\*) why="\${why:+\$why; }text still shown on A"/*"zzz-never"*) why="x"/; s/\[ "\$ma" -gt 0 \]/[ "\$ma" -gt -9 ]/; s/\[ "\$6" = "\$7" \] ||/[ 1 = 1 ] ||/; s/if g_room_listed "\$2" "\$3"; then printf '\''ok'\''; else printf '\''wrongroom'\''; fi/printf '\''ok'\'';/' "$tmp/lib.sh"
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
# shellcheck source=/dev/null
. "$here/stand_deps.sh"
have_ocr() { stand_deps_have_ocr; }
# purpose: like t, for a case that reads a frame through tesseract and ImageMagick: SKIPPED (named on stdout,
#   not counted as passed) when the build node lacks them, never failed and never silently passed.
skipped=0
to() { local name="$1"; shift
  if have_ocr; then t "$name" "$@"; else skipped=$((skipped + 1)); echo "SKIP $name: needs tesseract (rus), ImageMagick magick - see stand-deps.txt"; fi; }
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
# rus+eng reads the trailing B of "hello from B" as Cyrillic В since the quiet focus ring
# (commit 7be5061): the observed composer_text of every 25-26.11 run was "т hello from в"; the look-alike mapping
# must turn both it and the noisier form ok, without touching the placeholder
t typed_ok_cyrillic_lookalikes test "$(g_typed_class "т hello from в")" = ok
t typed_ok_cyrillic_lookalikes_noise test "$(g_typed_class "© т _ hello from в")" = ok
t typed_lost_placeholder_unmapped test "$(g_typed_class "сообщение..." "")" = lost
# a repeat set is a verdict, not a note: full set GREEN, any missed line RED with the counts
t repeat_green_full test "$(g_repeat_verdict 20 20)" = GREEN
t repeat_green_small test "$(g_repeat_verdict 6 6)" = GREEN
t repeat_red_zero test "$(g_repeat_verdict 0 20)" = "RED: 20/20 lines did not land whole"
t repeat_red_partial test "$(g_repeat_verdict 19 20)" = "RED: 1/20 lines did not land whole"
t repeat_red_unread test "$(g_repeat_verdict "" 20)" = "RED: 20/20 lines did not land whole"
t repeat_red_bad_n test "$(g_repeat_verdict 20 x)" = "RED: 20/x lines did not land whole"
# ---- r_set burst: the line is typed back-to-back after the composer click and the app's own
# count, read from one frame after the burst, judges it. Between the click and the burst sits only
# the field's own grey (composer_focused, a pixel scan): a field that reads unfocused gets up to
# two more clicks and types only focused; a field that reads focused, takes the burst at wtype
# rc=0 and still shows nothing is lost_focused and judges the product with no retry — that is the
# loss the gate exists to catch. The old typed focus probe needed tesseract between the probe and
# the line, and the 29.11 run lost a line exactly in that shot->tesseract window (the probe's 'x'
# stayed in the field, the line typed ~1.5 s later went nowhere; with a 2 s pause the same run
# went clean). burst_input_shape holds the "no keystroke between the click and the typing" half;
# that a live window loses a line under load is a stand fact no scripted stub can reproduce, so
# this section carries no mutation.
sed -n '/^r_set() {/,/^}/p' "$here/wl_gates.sh" >"$tmp/rs.sh"
# shellcheck source=/dev/null
. "$tmp/rs.sh"
run_rs() { # $@ = scripted typed_count readings, consumed in call order; prints the set's rline.
          # FOCUS_Q = scripted composer_focused readings ("yes"/"no", one per click try), default focused
  (
    # the counter indices live in files: typed_count and composer_focused run inside command
    # substitution, and a shell variable would reset to the same line on every call
    printf '%s\n' "$@" >"$tmp/rq"; : >"$tmp/rqn"
    typed_count() {
      local i v
      i=$(( $(cat "$tmp/rqn") + 1 ))
      printf '%s\n' "$i" >"$tmp/rqn"
      v="$(sed -n "${i}p" "$tmp/rq")"
      printf '%s' "$v"
    }
    printf '%s\n' ${FOCUS_Q:-yes yes} >"$tmp/fq"; : >"$tmp/fqn"
    composer_focused() {
      local i v
      i=$(( $(cat "$tmp/fqn") + 1 ))
      printf '%s\n' "$i" >"$tmp/fqn"
      v="$(sed -n "${i}p" "$tmp/fq")"
      [ "$v" = yes ]
    }
    composer_text() { printf '%s' "${CTEXT:-сообщение...}"; }
    frame_size() { echo 636 1051; }
    shot() { last_frame="$1"; }
    sleep() { :; }
    say() { :; }
    steps_row() { printf '%s\n' "$2 $3 $5" >>"$tmp/rrows"; }
    with_b() { "$@"; }
    wl_input() { printf '%s\n' "$*" >>"$tmp/rb"; return 0; }
    # a fixed clock: each call to date is one moment of the scenario (the focus timing, then the
    # typing moment, 1 s apart, two per repeat), so the app log's INPUTTRACE lines can sit before,
    # between and after the typing moments at known offsets; the counter lives in a file because
    # date runs inside command substitution
    : >"$tmp/dn"
    date() { local i; i=$(( $(cat "$tmp/dn") + 1 )); printf '%s\n' "$i" >"$tmp/dn"
             printf '%s' "$(( ${TRACE_T0:-1700000000000} + (i - 1) * 1000 ))"; }
    # the app log for trace-mode cases: one landed edit just after repeat 1's typing moment (that
    # repeat is ok), then — by TRACE_MODE — keys without edits after repeat 2's typing moment (a
    # product loss: received, lost) or nothing more (a delivery miss: the burst never entered the
    # app) or nothing at all (two delivery misses)
    if [ -n "${TRACE_MODE:-}" ]; then
      {
        [ "${TRACE_MODE:-}" != empty ] && printf 'INPUTTRACE %s in TextInputClient.updateEditingState client=4 len=12\n' "$(( ${TRACE_T0:-1700000000000} + 1001 ))"
        [ "${TRACE_MODE:-}" = keys ] && printf 'INPUTTRACE %s key #1 down\nINPUTTRACE %s key #1 up\n' "$(( ${TRACE_T0:-1700000000000} + 3005 ))" "$(( ${TRACE_T0:-1700000000000} + 3007 ))"
        [ "${TRACE_MODE:-}" = empty ] && printf 'INPUTTRACE %s in TextInputClient.updateEditingState client=4 len=12\n' "$(( ${TRACE_T0:-1700000000000} - 500 ))"
      } >"$tmp/app-b.log"
    else : >"$tmp/app-b.log"; fi
    click_at() { printf '%s\n' "click_at $1 $2" >>"$tmp/rb"; }
    r_reopen_room() { printf '%s\n' "reopen" >>"$tmp/rb"; }
    room=scn-042421
    header_room_text() { printf '%s' "${HRTEXT:-scn-042421}"; }
    out="$tmp"; table="$tmp/t.tsv"; WL_R_N=2; : >"$tmp/rrows"; : >"$tmp/rb"
    r_set p2 2
    printf '%s\n' "$rline"
  )
}
# green set: two whole lines, both focused at the first click; the input log shows the burst shape —
# one click, one ctrl+a, one type, one Return per repeat
r_out="$(run_rs 12 12)"
t burst_green_set test "$r_out" = "REPEAT: n=2 ok=2 truncated=0"
t burst_rows_ok test "$(grep -c 'r_p2_0[12] OK' "$tmp/rrows")" = 2
t burst_input_shape test "$(cat "$tmp/rb")" = "click_at 318 1016
key ctrl+a
type
key Return
click_at 318 1016
key ctrl+a
type
key Return"
# a focused field that takes the burst and still reads nothing is lost_focused: the row is red and
# there is NO retry — exactly one click for that line, the product answers for the loss
r_out="$(run_rs "" 12)"
t burst_lost_focused_red_set test "$r_out" = "REPEAT: n=2 ok=1 truncated=0 lost_focused=1"
t burst_lost_focused_row_red test "$(grep -c 'r_p2_01 FAIL' "$tmp/rrows")" = 1
t burst_lost_focused_row_names_it test -n "$(grep 'lost_focused' "$tmp/rrows")"
t burst_lost_focused_no_retry test "$(grep -c 'click_at' "$tmp/rb")" = 2
# the app's own trace separates a product loss from a delivery miss: keys reached Dart but no edit
# followed is still lost_focused — the product received the burst and lost it. No key line at all
# is nodelivery: the burst died in the stand's delivery before the app process (wtype rc=0, the
# composer read focused, the app stayed focused), and the product cannot answer for keys it never
# received. One delivery miss keeps the set green with nodelivery=K named; two keep it red.
r_out="$(TRACE_MODE=keys run_rs 12 "")"
t burst_trace_keys_red_set test "$r_out" = "REPEAT: n=2 ok=1 truncated=0 lost_focused=1"
t burst_trace_keys_row_names_it test -n "$(grep 'lost_focused' "$tmp/rrows")"
r_out="$(TRACE_MODE=none run_rs 12 "")"
t burst_trace_none_green_set test "$r_out" = "REPEAT: n=2 ok=1 truncated=0 nodelivery=1"
t burst_trace_none_row_names_it test -n "$(grep 'nodelivery' "$tmp/rrows")"
t burst_trace_none_row_unjudged test -n "$(grep 'not judged against the product' "$tmp/rrows")"
r_out="$(TRACE_MODE=empty run_rs "" "")"
t burst_trace_two_misses_named test "$r_out" = "REPEAT: n=2 ok=0 truncated=0 nodelivery=2"
# the set's verdict: a single nodelivery line does not color it, two do, no nodelivery is unchanged
sed -n '/^r_finish_row() {/,/^}/p' "$here/wl_gates.sh" >"$tmp/rfr.sh"
# shellcheck source=/dev/null
. "$tmp/rfr.sh"
rfr() { ( r_ok=$1; r_nodelivery=$2; rline=$3; table="$tmp/rfr.tsv"; :>"$tmp/rfr.tsv"
          steps_row() { printf '%s\n' "$5"; }; WL_R_N=2; gate_red=""; r_finish_row repeat 2 ); }
t finish_one_nodelivery_green test "$(rfr 1 1 'REPEAT: n=2 ok=1 truncated=0 nodelivery=1')" = "REPEAT: n=2 ok=1 truncated=0 nodelivery=1 pause=2s GREEN"
t finish_two_nodelivery_red test "$(rfr 0 2 'REPEAT: n=2 ok=0 truncated=0 nodelivery=2')" = "REPEAT: n=2 ok=0 truncated=0 nodelivery=2 pause=2s RED: 2/2 lines did not land whole"
t finish_plain_unchanged test "$(rfr 1 0 'REPEAT: n=2 ok=1 truncated=0')" = "REPEAT: n=2 ok=1 truncated=0 pause=2s RED: 1/2 lines did not land whole"
# a field that reads unfocused after the click is a missed click: it is clicked again and the line
# types only focused — the set stays green, the REPEAT line marks refocus=K
r_out="$(FOCUS_Q="no yes yes" run_rs 12 12)"
t burst_refocus_green_set test "$r_out" = "REPEAT: n=2 ok=2 truncated=0 refocus=1"
t burst_refocus_input_shape test "$(cat "$tmp/rb")" = "click_at 318 1016
click_at 318 1016
key ctrl+a
type
key Return
click_at 318 1016
key ctrl+a
type
key Return"
t burst_refocus_rows_ok test "$(grep -c 'r_p2_0[12] OK' "$tmp/rrows")" = 2
t burst_refocus_row_notes_try test -n "$(grep 'focus try 1' "$tmp/rrows")"
# a field that never reads focused is not typed into: no ctrl+a, no type for that line, the row
# says the line was not judged, the set carries nofocus=K and stays red
r_out="$(FOCUS_Q="no no no yes" run_rs 12 12)"
t burst_nofocus_red_set test "$r_out" = "REPEAT: n=2 ok=1 truncated=0 nofocus=1"
t burst_nofocus_not_typed test "$(cat "$tmp/rb")" = "click_at 318 1016
click_at 318 1016
click_at 318 1016
click_at 318 1016
key ctrl+a
type
key Return"
t burst_nofocus_row_red test "$(grep -c 'r_p2_01 FAIL' "$tmp/rrows")" = 1
t burst_nofocus_row_unjudged test -n "$(grep 'not typed into anything' "$tmp/rrows")"
# a partially landed line is a red row, not a note
r_out="$(run_rs 5 12)"
t burst_truncated_red_set test "$r_out" = "REPEAT: n=2 ok=1 truncated=1"
t burst_truncated_row_red test "$(grep -c 'r_p2_01 FAIL' "$tmp/rrows")" = 1
# ---- composer_focused on frames: the field's grey is #E2E2E2 idle and #D9D9D9 focused or hovered;
# focus also needs the blue caret (#245FA6, drawn into the focused frame). Two drawn
# frames (the field at the geometry of the 30.11 run frames, 632x1022, rows 967..1014, x 37..563)
# carry red/green, and the committed frames of the 30.11 run tie the function to the evidence the
# lost lines were judged on: r-p0-04 (lost, field focused) and the freshly opened chat (idle).
sed -n '/^composer_focused() {/,/^}/p;/^caret_pixels() {/,/^}/p' "$here/wl_gates.sh" >"$tmp/cf.sh"
# shellcheck source=/dev/null
. "$tmp/cf.sh"
mkdir -p "$tmp/cf"
if have_ocr; then
  magick -size 632x1022 xc:'#f9f9f9' -fill '#d9d9d9' -draw 'roundrectangle 37,967 563,1014 12,12' -fill '#245fa6' -draw 'rectangle 80,967 81,1014' "$tmp/cf/focused.png" 2>/dev/null
  magick -size 632x1022 xc:'#f9f9f9' -fill '#e2e2e2' -draw 'roundrectangle 37,967 563,1014 12,12' "$tmp/cf/idle.png" 2>/dev/null
  composer_focused "$tmp/cf/focused.png"; cf_focused=$?
  composer_focused "$tmp/cf/idle.png"; cf_idle=$?
  composer_focused "$here/testdata/r_focus_lost_focused.png"; cf_real_lost=$?
  composer_focused "$here/testdata/r_focus_chat_idle.png"; cf_real_idle=$?
else cf_focused=x; cf_idle=x; cf_real_lost=x; cf_real_idle=x; fi
to composer_focus_drawn_focused test "$cf_focused" = 0
to composer_focus_drawn_idle test "$cf_idle" = 1
# that frame is hover grey without a caret (hover counted as focus): not focus
to composer_focus_real_lost_focused test "$cf_real_lost" != 0
to composer_focus_real_chat_idle test "$cf_real_idle" = 1
# the grey alone is not focus: Linux paints the same #D9D9D9 on mouse hover (hover grey, tooltip, no
# caret). Real stand frames (bottom 120 px of 632x1022 frames), tied to the lines they were judged on:
# lost_focused lines whose focus frame had no caret must read not-focused (rc != 0), the focus frames
# of OK lines with the blue caret must read focused. Needs ImageMagick, so the to guard.
for f in r-p0-09-focus1 r-p2-04-focus1 r-p2-06-focus0 r-p2-11-focus0; do
  composer_focused "$here/testdata/cf_$f.png"; cfr=$?
  to "composer_focus_hover_no_caret_$f" test "$cfr" != 0
  to "composer_focus_hover_no_caret_pixels_$f" test "$(caret_pixels "$here/testdata/cf_$f.png" 65 112)" = 0
done
for f in r-p0-08-focus0 r-p0-10-focus0; do
  composer_focused "$here/testdata/cf_$f.png"; cfr=$?
  to "composer_focus_caret_$f" test "$cfr" = 0
done
# ---- the caret blinks 500 ms on, 500 ms off on a free-running 1 s period, and a click on a focused
# field does not restart it. Frames started at blink_wait phases 0, 333, 667 ms see the caret for
# EVERY blink phase; the old single extra frame ~1.0 s later (same phase) misses for half of them.
sed -n '/^blink_wait() {/,/^}/p' "$here/wl_gates.sh" >"$tmp/bw.sh"
# shellcheck source=/dev/null
. "$tmp/bw.sh"
# caret on at time ms for blink phase off-start $2: off during [p, p+500) mod 1000
caret_on() { local x=$(( ( ($1 - $2) % 1000 + 1000 ) % 1000 )); [ "$x" -ge 500 ]; }
bw_miss_new=0; bw_miss_old=0
for p in $(seq 0 10 990); do
  # each shot + judgement takes 450 ms (the live ~0.45 s) before the next wait is computed
  at=0; seen=""; caret_on 0 "$p" && seen=1
  for ph in 333 667; do
    el=$(( at + 450 )); wm=$(blink_wait "$el" "$ph" | tr -d .); at=$(( el + 10#$wm ))
    caret_on "$at" "$p" && seen=1
  done
  [ -n "$seen" ] || bw_miss_new=$((bw_miss_new + 1))
  caret_on 0 "$p" || caret_on 1000 "$p" || bw_miss_old=$((bw_miss_old + 1))
done
t blink_wait_phase_333_after_450 test "$(blink_wait 450 333)" = 0.883
t blink_wait_phase_667_after_1450 test "$(blink_wait 1450 667)" = 0.217
t blink_wait_on_phase test "$(blink_wait 333 333)" = 0.000
t blink_three_phases_always_see_caret test "$bw_miss_new" = 0
t blink_old_one_period_spacing_misses test "$bw_miss_old" -gt 0
# ---- the repeat room check: a clean count in another room's composer counted ok in the run of
# 30.11 (lines 8-20 landed in lite-125239, every one read 12), so the counter verdict stands only
# when the same frame's header names the run's room. Pure classes first, then the harness with a
# foreign header, then the committed frames of that run (testdata/r_repeat_*.png).
t room_line_green_own_room test "$(g_room_line_class ok scn-041421 scn-041421)" = ok
t room_line_garbled_prefix_ok test "$(g_room_line_class ok '$сп-041421' scn-041421)" = ok
t room_line_red_foreign_room test "$(g_room_line_class ok lite-125239 scn-041421)" = wrongroom
t room_line_red_foreign_digits_close test "$(g_room_line_class ok scn-0414211 scn-041421)" = wrongroom
t room_line_red_empty_header test "$(g_room_line_class ok "" scn-041421)" = wrongroom
t room_line_counter_verdict_untouched test "$(g_room_line_class lost lite-125239 scn-041421)" = lost
t room_line_truncated_untouched test "$(g_room_line_class truncated "" scn-041421)" = truncated
HRTEXT='lite-125239'; r_out="$(run_rs 12 12)"; unset HRTEXT
t wrongroom_red_set test "$r_out" = "REPEAT: n=2 ok=0 truncated=0 wrongroom=2"
t wrongroom_rows_red test "$(grep -c 'r_p2_0[12] FAIL' "$tmp/rrows")" = 2
t wrongroom_row_names_rooms test -n "$(grep 'the header shows lite-125239' "$tmp/rrows")"
t wrongroom_nothing_typed test "$(grep -cE 'ctrl\+a|^type$' "$tmp/rb")" = 0
t wrongroom_set_reopened test "$(grep -c reopen "$tmp/rb")" = 2
r_out="$(run_rs 12 12)"
t rightroom_set_unchanged test "$r_out" = "REPEAT: n=2 ok=2 truncated=0"
sed -n '/^header_room_text() {/,/^}/p' "$here/wl_gates.sh" >"$tmp/hr.sh"
cat >>"$tmp/hr.sh" <<'EOF'
frame_size() { identify -format '%w %h' "$1"; }
EOF
# shellcheck source=/dev/null
. "$tmp/hr.sh"
if have_ocr; then
  hr_ok="$(header_room_text "$here/testdata/r_repeat_scn-041421.png")"
  hr_bad="$(header_room_text "$here/testdata/r_repeat_lite-125239.png")"
else hr_ok=x; hr_bad=x; fi
to room_header_real_run_room test "$hr_ok" = scn-041421
to room_header_real_foreign_room test "$hr_bad" = lite-125239
to room_line_real_green test "$(g_room_line_class ok "$hr_ok" scn-041421)" = ok
to room_line_real_red test "$(g_room_line_class ok "$hr_bad" scn-041421)" = wrongroom
# ---- reaction chip, on real frames: b-05/a-07b are before, b-06/a-09 after a reaction, b-07 after the revoke ----
fx="$here/testdata/g2"; w=hello-from-b-180737
cs() { g_chip_state "$fx/g2_$1.png" "$w"; }
# the 134827 run: B's own bubble (right-aligned, pale label on blue) lost the chip under the old
# bubble-colour strip (2409 px against a 2400 limit) — a false RED on a frame that shows the chip
w2=hello-from-b-134827
cs2() { g_chip_state "$fx/g2_134827_$1.png" "$w2"; }
if have_ocr; then
  sBb="$(cs b-05-before-react)"; sBa="$(cs b-06-react-b)"; sAb="$(cs a-07b-before-react-a)"; sAa="$(cs a-09-react-a)"; sRb="$(cs b-07-revoke-b)"
  s2b="$(cs2 b-05-before-react)"; s2a="$(cs2 b-06-react-b)"
else sBb=x; sBa=x; sAb=x; sAa=x; sRb=x; s2b=x; s2a=x; fi
to chip_states_real test "$sBb $sBa $sAb $sAa" = "none chip none chip"
to chip_states_own_bubble_134827 test "$s2b $s2a" = "none chip"
to g2_both_green_own_bubble_134827 test "$(g_both_verdict "$sAb" "$sAa" "$s2b" "$s2a" | cut -c1-5)" = GREEN
to g2_both_green_real_frames test "$(g_both_verdict "$sAb" "$sAa" "$sBb" "$sBa" | cut -c1-5)" = GREEN
to g2_both_red_no_change test "$(g_both_verdict "$sBb" "$(cs b-05-before-react)" "$sBb" "$(cs b-05-before-react)" | cut -c1-3)" = RED
to g2_both_red_one_side test "$(g_both_verdict "$sAb" "$sAa" "$sBb" "$sBb" | cut -c1-3)" = RED
to g2_both_blocked_chip_before test "$(g_both_verdict "$sBa" "$sBa" "$sBb" "$sBa" | cut -c1-7)" = BLOCKED
t g2_both_blocked_chip_before_b_only test "$(g_both_verdict none chip chip chip | cut -c1-7)" = BLOCKED
t g2_both_blocked_chip_before_b_stays test "$(g_both_verdict none none chip none | cut -c1-7)" = BLOCKED
t g2_both_blocked_no_text test "$(g_both_verdict none none none notext | cut -c1-7)" = BLOCKED
to chip_notext_other_word test "$(g_chip_state "$fx/g2_b-06-react-b.png" qqqzzzxx)" = notext
# the 231707 run of 28.11 20:17 judged the g2 gates BLOCKED notext on these B-side sender frames
# where the bubble is visible (the 20:59 run of identical code passed the same gates), so the
# reader, not the product, missed the line; the final no-magick pass must find it, and the chip
# state on the frame must read none.
to text_y_finds_own_bubble_231707 test -n "$(g_text_y "$fx/g2_b-05-before-react-231707.png" hello-from-b-231707)"
to chip_none_on_231707_frame test "$(g_chip_state "$fx/g2_b-05-before-react-231707.png" hello-from-b-231707)" = none
# revoke: the real revoke frame still has the chip and a new "Сообщение удалено" bubble and a count of 2
dl=0; case "$(g_ocr_text "$fx/g2_b-07-revoke-b.png")" in *"сообщение удалено"*) dl=1 ;; esac
rv="$(g_revoke_verdict none "$sRb" "$dl" 1 2 1)"
to revoke_red_real_frame test "${rv%%:*}" = RED
to revoke_names_deleted_bubble test -n "$(printf '%s' "$rv" | grep 'Сообщение удалено')"
t revoke_green_clean test "$(g_revoke_verdict none none 0 1 1 1 | cut -c1-5)" = GREEN
t revoke_red_new_bubble_only test "$(g_revoke_verdict none none 1 1 1 1 | cut -c1-3)" = RED
t revoke_red_count_grew test "$(g_revoke_verdict none none 0 1 2 1 | cut -c1-3)" = RED
t revoke_red_chip_stays test "$(g_revoke_verdict chip none 0 1 1 1 | cut -c1-3)" = RED
t revoke_red_no_redaction test "$(g_revoke_verdict none none 0 1 1 0 | cut -c1-3)" = RED
# ---- B's chat list: a real frame (b_list_scn-210504.png, OCR reads the name as "$сп-210504") ----
if have_ocr; then
  lt_yes="$(g_ocr_text "$here/testdata/b_list_scn-210504.png")"; lt_no="$(g_ocr_text "$here/testdata/b_list_noroom.png")"
else lt_yes=x; lt_no=x; fi
to b_list_green_real_frame g_room_listed "$lt_yes" scn-210504
to b_list_red_without_room not g_room_listed "$lt_no" scn-210504
to b_list_red_other_room not g_room_listed "$lt_yes" scn-999999
t b_list_garbled_prefix g_room_listed 'чаты (1) $сп-210504 пока нет сообщений' scn-210504
t b_list_regex_is_digits_bounded test "$(g_room_re scn-210504)" = '(^|[^0-9])210504([^0-9]|$)'
t b_list_foreign_longer_digits_not_matched not g_room_listed 'чаты $сп-2105041 x' scn-210504
t b_list_cyrillic_prefix_own_digits g_room_listed 'чаты $сп-210504' scn-210504
# ---- delete gate verdicts (texts as OCR gives them) ----
dA0="чаты del-1 привет"; dB0="del-1 привет"; dA1="чаты сообщение удалено привет"; dB1="сообщение удалено привет"
dv() { case "$(g_delete_verdict "$dA0" "$dB0" "$1" "$2" del-1 "$3" "$4" api)" in "$5"*) return 0 ;; *) return 1 ;; esac; }
t del_green dv "$dA1" "$dB1" 2 1 GREEN
t del_green_row_has_numbers test -n "$(g_delete_verdict "$dA0" "$dB0" "$dA1" "$dB1" del-1 2 1 api | grep -F "count 2 -> 1")"
t del_green_3_to_2 dv "$dA1" "$dB1" 3 2 GREEN
t del_red_count_same dv "$dA1" "$dB1" 2 2 RED
t del_red_count_same_row_has_numbers test -n "$(g_delete_verdict "$dA0" "$dB0" "$dA1" "$dB1" del-1 2 2 api | grep -F "2 -> 2")"
t del_red_count_two_to_zero dv "$dA1" "$dB1" 2 0 RED
t del_green_en dv "чаты message deleted" "message deleted" 3 2 GREEN
t del_red_text_still_on_a dv "$dA1 del-1" "$dB1" 3 2 RED
t del_red_text_still_on_b dv "$dA1" "$dB1 del-1" 3 2 RED
t del_red_no_marker_on_b dv "$dA1" "привет" 3 2 RED
t del_red_no_marker_on_a dv "привет" "$dB1" 3 2 RED
t del_red_count_grew dv "$dA1" "$dB1" 3 4 RED
t del_blocked_count_unread dv "$dA1" "$dB1" 3 "" BLOCKED
t del_blocked_never_appeared test "$(g_delete_verdict "чаты" "$dB0" "$dA1" "$dB1" del-1 3 2 api | cut -c1-7)" = BLOCKED
t del_red_marker_already_before test "$(g_delete_verdict "$dA1 del-1" "$dB0" "$dA1 del-1" "$dB1" del-1 3 2 api | cut -c1-3)" = RED
t del_row_names_path test -n "$(g_delete_verdict "$dA0" "$dB0" "$dA1" "$dB1" del-1 3 2 api | grep 'path api')"
# ---- delete, both modes (keep = Allow erase off, erase = Allow erase on) ----
# keep (judged on A only, default settings): text must stay on A and the red mark (red pixel growth >= 8) must appear on A
kv() { case "$(g_delete_keep_verdict "$dA0" "$dB0" "$1" "$2" del-1 "$3" "$4" api)" in "$5"*) return 0 ;; *) return 1 ;; esac; }
t keep_green kv "$dA0" "$dB0" 0 40 GREEN
t keep_green_row_names_mode test -n "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 0 40 api | grep -F 'mode keep')"
t keep_red_text_kept_but_no_mark kv "$dA0" "$dB0" 0 3 RED
t keep_red_no_mark_row_has_numbers test -n "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 5 5 api | grep -F 'red pixels 5 -> 5')"
t keep_red_text_erased_on_a kv "$dA1" "$dB0" 0 40 RED
t keep_green_b_erased_not_judged kv "$dA0" "$dB1" 0 40 GREEN   # B has Allow erase on
t keep_red_mark_shrank kv "$dA0" "$dB0" 40 0 RED
t keep_blocked_pixels_unread kv "$dA0" "$dB0" "" 40 BLOCKED
t keep_blocked_pixels_not_number kv "$dA0" "$dB0" 0 x BLOCKED
t keep_blocked_never_on_a test "$(g_delete_keep_verdict "чаты" "$dB0" "$dA0" "$dB0" del-1 0 40 api | cut -c1-7)" = BLOCKED
t keep_blocked_never_on_b test "$(g_delete_keep_verdict "$dA0" "чаты" "$dA0" "$dB0" del-1 0 40 api | cut -c1-7)" = BLOCKED
t keep_red_stub_with_text_and_mark test "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0 сообщение удалено" "$dB0" del-1 0 40 api | cut -c1-3)" = RED
# erase (own deletion on B, default settings): text replaced by the stub, count down by one
dE1="$dB1"
ev() { case "$(g_delete_erase_verdict "$dB0" "$1" del-1 "$2" "$3" api)" in "$4"*) return 0 ;; *) return 1 ;; esac; }
t erase_green ev "$dE1" 2 1 GREEN
t erase_green_row_names_mode test -n "$(g_delete_erase_verdict "$dB0" "$dE1" del-1 2 1 api | grep -F 'mode erase')"
t erase_red_text_still_shown ev "$dE1 del-1" 2 1 RED
t erase_red_text_kept_with_stub ev "$dB1 del-1" 2 1 RED
t erase_red_text_kept_no_stub ev "$dB0" 2 1 RED
t erase_red_text_gone_no_stub ev "привет" 2 1 RED
t erase_red_count_same ev "$dE1" 2 2 RED
t erase_blocked_never_shown test "$(g_delete_erase_verdict "чаты" "$dE1" del-1 2 1 api | cut -c1-7)" = BLOCKED
# erase_receiver (other's deletion on A with Allow erase on): same rules
rv() { case "$(g_delete_erase_receiver_verdict "$dA0" "$1" del-1 "$2" "$3" api)" in "$4"*) return 0 ;; *) return 1 ;; esac; }
t erase_receiver_green rv "чаты сообщение удалено привет" 2 1 GREEN
t erase_receiver_row_names_mode test -n "$(g_delete_erase_receiver_verdict "$dA0" "чаты сообщение удалено привет" del-1 2 1 api | grep -F 'erase receiver')"
t erase_receiver_red_text_kept rv "$dA0" 2 1 RED
t erase_receiver_red_no_stub rv "чаты привет" 2 1 RED
t erase_receiver_red_count_same rv "чаты сообщение удалено привет" 2 2 RED
# the old prefs write on side B must not come back; the receiver pass writes it for A only
t script_no_allowerase_write_for_b test -z "$(grep -n 'allowErase' "$here/wl_gates.sh" | grep -i 'homeB')"
t script_allowerase_only_in_a_pass test "$(grep -c 'flutter.allowErase' "$here/wl_gates.sh")" = 1
t script_a_pass_writes_to_homeA test -n "$(grep -B3 'flutter.allowErase' "$here/wl_gates.sh" | grep -F 'homeA')"
# red mark detector on generated frames: a frame with a red 12 px cross vs the same frame without it
mkdir -p "$tmp/rc"
magick -size 636x1051 xc:'#fafafa' -fill '#e6e6e6' -draw 'roundrectangle 8,932 300,977 14,14' "$tmp/rc/none.png" 2>/dev/null
magick "$tmp/rc/none.png" -stroke '#b3261e' -strokewidth 2 -draw 'line 250,940 262,952' -draw 'line 262,940 250,952' "$tmp/rc/cross.png" 2>/dev/null
rc0="$(g_red_count "$tmp/rc/none.png")"; rc1="$(g_red_count "$tmp/rc/cross.png")"
t redcount_none_zero test "${rc0:-x}" = 0
to redcount_cross_seen test "${rc1:-0}" -ge 8
to redcount_into_verdict_green test "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 "$rc0" "$rc1" api | cut -c1-5)" = GREEN
t redcount_into_verdict_red_without_cross test "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 "$rc0" "$rc0" api | cut -c1-3)" = RED
# the hover bar: generated frames (a real frame carries a login and is never committed). A bar-free frame
# has an orange sender name and a bubble; the bar frame adds a white pill with four yellow emoji and a
# grey tooltip; the chip frame has one yellow emoji only. The detector must see the bar on the second
# frame and neither on the first nor on the single chip, and must name the first emoji's x.
mkdir -p "$tmp/bar"
magick -size 636x1051 xc:'#fafafa' -fill '#e6e6e6' -draw 'roundrectangle 68,883 227,977 12,12' \
  -fill '#f08a1c' -draw 'circle 22,872 22,862' "$tmp/bar/free.png" 2>/dev/null
magick "$tmp/bar/free.png" -fill white -draw 'roundrectangle 4,862 222,896 17,17' -fill '#ffcc40' \
  -draw 'circle 20,879 20,869' -draw 'circle 46,879 46,869' -draw 'circle 73,879 73,869' -draw 'circle 102,879 102,869' \
  -fill '#707070' -draw 'roundrectangle 60,928 236,950 4,4' "$tmp/bar/open.png" 2>/dev/null
magick "$tmp/bar/free.png" -fill '#ffcc40' -draw 'circle 90,950 90,945' "$tmp/bar/chip.png" 2>/dev/null
t bar_none_on_free_frame test -z "$(g_bar_find "$tmp/bar/free.png")"
t bar_none_on_single_chip test -z "$(g_bar_find "$tmp/bar/chip.png")"
to bar_seen_on_open_frame test -n "$(g_bar_find "$tmp/bar/open.png")"
to bar_first_emoji_x test "$(g_bar_find "$tmp/bar/open.png" | cut -d' ' -f1)" -ge 10 -a "$(g_bar_find "$tmp/bar/open.png" | cut -d' ' -f1)" -le 20
t bar_outside_band_not_seen test -z "$(g_bar_find "$tmp/bar/open.png" 900 1000)"
# ---- chip vs the peer's avatar ring: generated frames (no real stand frames) ----
# The peer's avatar (orange ring, ~22 px) sits left of the bubble, level with its bottom. Only the strip
# from the message text rightwards may count: ring and no emoji = none; ring plus a yellow emoji under
# the text = chip; text only = none. (Falsified: on the full-width strip the ring-only frame reads chip.)
mkdir -p "$tmp/av"
magick -size 636x1051 xc:'#fafafa' -fill '#e6e6e6' -draw 'roundrectangle 68,883 400,977 12,12' \
  -fill black -pointsize 40 -annotate +80+925 'zebra' "$tmp/av/text.png" 2>/dev/null
magick "$tmp/av/text.png" -fill none -stroke '#f08a1c' -strokewidth 4 -draw 'circle 23,941 23,931' "$tmp/av/ring.png" 2>/dev/null
magick "$tmp/av/ring.png" -stroke none -fill '#ffcc40' -draw 'circle 110,950 110,940' "$tmp/av/ringemoji.png" 2>/dev/null
to avatar_text_only_none test "$(g_chip_state "$tmp/av/text.png" zebra)" = none
to avatar_ring_no_emoji_none test "$(g_chip_state "$tmp/av/ring.png" zebra)" = none
to avatar_ring_and_emoji_chip test "$(g_chip_state "$tmp/av/ringemoji.png" zebra)" = chip
# ---- deleted marker in own (blue, light text) bubbles: generated frames ----
# A blue own bubble with white text must be read; a frame whose blue bubble holds other white text must
# count 0; a grey peer bubble with dark text is still read by the plain path; an empty frame counts 0.
mkdir -p "$tmp/mk"
if have_ocr; then
  magick -size 636x1051 xc:'#fafafa' -fill '#245ca5' -draw 'roundrectangle 443,932 628,977 14,14' \
    -fill white -pointsize 16 -annotate +460+960 'Сообщение удалено' "$tmp/mk/own_del.png" 2>/dev/null
  magick -size 636x1051 xc:'#fafafa' -fill '#245ca5' -draw 'roundrectangle 443,932 628,977 14,14' \
    -fill white -pointsize 16 -annotate +460+960 'hello-from-b-1' "$tmp/mk/own_text.png" 2>/dev/null
  magick -size 636x1051 xc:'#fafafa' -fill '#e6e6e6' -draw 'roundrectangle 8,932 193,977 14,14' \
    -fill '#202020' -pointsize 16 -annotate +25+960 'Сообщение удалено' "$tmp/mk/peer_del.png" 2>/dev/null
  mk_own="$(g_deleted_marks "$(g_ocr_marks_text "$tmp/mk/own_del.png")")"
  mk_txt="$(g_deleted_marks "$(g_ocr_marks_text "$tmp/mk/own_text.png")")"
  mk_peer="$(g_deleted_marks "$(g_ocr_marks_text "$tmp/mk/peer_del.png")")"
  mk_blank="$(g_deleted_marks "$(g_ocr_marks_text "$here/testdata/b_list_noroom.png")")"
else mk_own=x; mk_txt=x; mk_peer=x; mk_blank=x; fi
to marks_own_blue_bubble_read test "$mk_own" = 1
to marks_own_blue_other_text_zero test "$mk_txt" = 0
to marks_peer_grey_bubble_read test "$mk_peer" = 1
to marks_unrelated_frame_zero test "$mk_blank" = 0
t marks_max_over_lines test "$(g_deleted_marks "$(printf 'x\nсообщение удалено\nсообщение удалено')")" = 1
# ---- the erase verdict re-reads the stub frame before calling the marker absent: a single own-bubble
# read missed it on real runs (a red on a frame that holds the stub), so the best-of-3 reader must find
# it on the committed frame of a real own deletion (testdata/g3), and a frame without the marker must
# come back empty.
if have_ocr; then
  mk_best="$(g_deleted_marks "$(g_marks_text_best "$here/testdata/g3/b-08-del-b.png")")"
  mk_best_blank="$(g_marks_text_best "$here/testdata/b_list_noroom.png")"
else mk_best=x; mk_best_blank=x; fi
to marks_best_finds_real_stub test "$mk_best" -ge 1
to marks_best_absent_marker_empty test -z "$mk_best_blank"
# ---- message-text locator and chat-area read on the committed frames of the failing live run
# (testdata/g2/g2_082103_11-revoke-a.png, testdata/g3/14b-del-before-a.png): its gates judged
# BLOCKED notext on frames where the bubble is visible, because the full-frame OCR produced no row
# for the lone bubble line of a quiet room; the cropped readers must locate the word in the lower
# chat area and carry the peer line the delete gate matches against.
tyf="$here/testdata/g2/g2_082103_11-revoke-a.png"
if have_ocr; then
  ty="$(g_text_y "$tyf" hello-from-b-082103)"; ty_rc=$?
  ty_h="$(identify -format %h "$tyf")"; ty_y="${ty#* }"
  tyb="$(g_text_y "$fx/g2_b-05-before-react.png" "$w")"; tyb_rc=$?
  dt="$(g_ocr_marks_text "$here/testdata/g3/14b-del-before-a.png")"
else ty_rc=9; ty_h=0; ty_y=0; tyb_rc=9; dt=x; fi
to text_y_finds_quiet_room_bubble test "$ty_rc" -eq 0
to text_y_bubble_in_lower_chat test "$ty_y" -gt "$(( ty_h * 80 / 100 ))"
to text_y_still_finds_listed_run_bubble test "$tyb_rc" -eq 0
to marks_text_carries_peer_line test "$(printf '%s' "$dt" | grep -c 'del-082103')" -ge 1
# ---- typed_count band: the counter line sits 63..88 px above the bottom edge (y 972..988 of 1051
# in every kept run); the old 24 px band at h-115 read nothing in every run, so the focus probe
# always counted lost-focus. Generated lines at the real position plus the committed frame of a
# real run (testdata/r_composer_count.png, counter "12 символов") must all read.
sed -n '/^typed_count() {/,/^}/p' "$here/wl_gates.sh" >"$tmp/tc.sh"
cat >>"$tmp/tc.sh" <<'EOF'
frame_size() { identify -format '%w %h' "$1"; }
out="$tmp"
EOF
# shellcheck source=/dev/null
. "$tmp/tc.sh"
if have_ocr; then
  magick -size 636x1051 xc:'#fafafa' -fill black -pointsize 16 -annotate +40+985 '12 символов 3 слова' "$tmp/cnt12.png" 2>/dev/null
  magick -size 636x1051 xc:'#fafafa' -fill black -pointsize 16 -annotate +40+985 '1 символ 1 слово' "$tmp/cnt1.png" 2>/dev/null
  c12="$(typed_count "$tmp/cnt12.png")"; c1="$(typed_count "$tmp/cnt1.png")"
  cr="$(typed_count "$here/testdata/r_composer_count.png")"
else c12=x; c1=x; cr=x; fi
to counter_band_reads_generated_line test "$c12" = 12
to counter_band_reads_generated_probe test "$c1" = 1
to counter_band_reads_real_frame test "$cr" = 12
# ---- ui_login: never types without a fresh frame showing the form (functions cut out of the sources) ----
sed -n '/^has_all() {/,/^}/p;/^chats_syncing() {/,/^}/p;/^list_needle() /p' "$here/wl_scenario.sh" >"$tmp/ul.sh"
sed -n '/^login_state() {/,/^}/p;/^ui_login() {/,/^}/p' "$here/wl_gates.sh" >>"$tmp/ul.sh"
if [ "${WL_TEST_MUTATE:-0}" = 1 ]; then sed -i "s/\[ \"\$st\" = form \] || return 1/:/" "$tmp/ul.sh"; fi
# shellcheck source=/dev/null
. "$tmp/ul.sh"
FORM='вход в barechat имя пользователя'; LIST='поиск комнат чаты'; CHAT='сообщение отправить'
# frames come from the queue $@ of login_run (the last one repeats); wl_input records its calls
login_run() {
  frames=("$@"); fi=0; : >"$tmp/calls"; WL_HS_URL=http://x; out="$tmp"
  shot() { last_frame="${frames[$(( fi < ${#frames[@]} ? fi : ${#frames[@]} - 1 ))]}"; fi=$((fi + 1)); }
  ocr() { printf '%s' "$1"; }
  sleep() { :; }
  pw_of() { echo pw; }
  wl_input() { printf '%s %s\n' "$1" "${2:-}" >>"$tmp/calls"; [ "$1" = type ] && cat >/dev/null; return 0; }
  ui_login u1 st; lrc=$?
  calls="$(cat "$tmp/calls")"; ntype=$(grep -c '^type ' "$tmp/calls")
}
login_run "$FORM" "$LIST"
t login_form_seen_types test "$ntype" = 3 -a "$lrc" = 0
t login_presses_return test -n "$(printf '%s' "$calls" | grep '^key Return')"
login_run "$FORM" "$CHAT"
t login_chat_after_attempt1_no_second_typing test "$ntype" = 3 -a "$lrc" = 0
# the real OCR of the first-sync-complete list reads the placeholder cut at the ellipsis
LIST_CUT='< поиск комна co все чаты'
login_run "$LIST_CUT"
t login_list_cut_placeholder_is_ready test "$ntype" = 0 -a "$lrc" = 0
login_run "$FORM" "$LIST_CUT"
t login_form_then_cut_list_is_ready test "$ntype" = 3 -a "$lrc" = 0
needle="$(list_needle)"
t needle_not_in_login_form test -z "$(printf '%s' "$FORM" | grep -E "$needle")"
t needle_not_in_chat_view test -z "$(printf '%s' "$CHAT" | grep -E "$needle")"
t needle_in_cut_list test -n "$(printf '%s' "$LIST_CUT" | grep -E "$needle")"
login_run "$CHAT"
t login_chat_at_start_types_nothing test "$ntype" = 0 -a "$lrc" = 0
login_run "пусто"
t login_no_form_no_typing_fails test "$ntype" = 0 -a "$lrc" = 1
login_run "$FORM" "пусто"
t login_form_gone_unknown_fails_without_more_typing test "$ntype" = 3 -a "$lrc" = 1
login_run "$FORM" "spinner" "spinner" "$LIST"
t login_transient_other_then_ready_succeeds test "$ntype" = 3 -a "$lrc" = 0
login_run "$FORM" "spinner"
t login_other_for_whole_wait_fails test "$ntype" = 3 -a "$lrc" = 1
login_run "$FORM"
t login_form_stays_retries_then_fails test "$ntype" = 9 -a "$lrc" = 1
# prefs merge: an existing key survives, allowErase becomes true, a missing file is created, junk is replaced
pj() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d.get(sys.argv[2]) if sys.argv[2] in d else "ABSENT"))' "$1" "$2"; }
pf="$tmp/prefs.json"
printf '{"flutter.theme_mode":"dark","flutter.allowErase":false}' >"$pf"; g_prefs_set_true "$pf" flutter.allowErase
t prefs_merge_keeps_existing_key test "$(pj "$pf" flutter.theme_mode)" = '"dark"'
t prefs_merge_sets_allow_erase_true test "$(pj "$pf" flutter.allowErase)" = true
rm -f "$tmp/new.json"; g_prefs_set_true "$tmp/new.json" flutter.allowErase
t prefs_missing_file_created test "$(pj "$tmp/new.json" flutter.allowErase)" = true
printf 'not json' >"$pf"; g_prefs_set_true "$pf" flutter.allowErase
t prefs_garbage_replaced test "$(pj "$pf" flutter.allowErase)" = true
# app-side judgment of a typed line: fixture logs of the app's input trace (the 04.12 r_p0_07 shape)
al="$tmp/app.log"; nl="$tmp/app-notrace.log"
{ echo "INPUTTRACE 1796347034000 in TextInputClient.updateEditingState client=4 len=12"
  echo "INPUTTRACE 1796347034500 out TextInput.setEditingState len=0 sel=0..0"
  for k in 1 2 3 4 5 6 7 8 9 10 11 12; do echo "INPUTTRACE $((1796347034900 + k * 30)) in TextInputClient.updateEditingState client=4 len=$k"; done
} >"$al"
echo "plain app log line" >"$nl"
t app_len_last_after_since_is_12 test "$(g_app_composer_len "$al" 1796347034800)" = 12
t app_len_before_since_ignored test -z "$(g_app_composer_len "$al" 1796347035500)"
t app_len_no_trace_empty test -z "$(g_app_composer_len "$nl" 0)"
t app_class_12_with_lost_frame_ok test "$(g_app_line_class 12 lost)" = ok
t app_class_empty_lost test "$(g_app_line_class "" ok)" = lost
t app_class_7_truncated test "$(g_app_line_class 7 ok)" = truncated
t app_class_13_extra test "$(g_app_line_class 13 ok)" = extra
t app_class_notrace_keeps_lost test "$(g_app_line_class notrace lost)" = lost
t app_class_notrace_keeps_ok test "$(g_app_line_class notrace ok)" = ok
# falsification: the old frame judgment of an empty-composer frame is lost although the app said 12
t old_frame_judgment_says_lost_on_empty_frame test "$(g_typed_class "сообщение..." "")" = lost
# open-chat marker: the 04.12 b_to_a frame's OCR read the header count but not the faint hint; the
# list frame of the same run has neither word, so a preview of the message in the list must not pass
eval "$(grep -E "^chat_re=" "$here/wl_scenario.sh")"
[ "${WL_TEST_MUTATE:-0}" = 1 ] && chat_re='сообщение'
CHAT_NOHINT='scn-190658 < 1 сообщ. - 2 участника q hello-from-b-190658 только что'
LIST_PREVIEW='поиск комнат все чаты scn-190658 hello-from-b-190658 4 сообщения'
t chat_marker_header_count_passes has_all "$CHAT_NOHINT" "$chat_re && hello-from-b-190658"
t chat_marker_hint_alone_passes has_all "сообщение... hello-from-b-190658" "$chat_re && hello-from-b-190658"
t chat_marker_list_preview_fails test -z "$(has_all "$LIST_PREVIEW" "$chat_re && hello-from-b-190658" && echo y)"
kill "$srv" 2>/dev/null
if [ -n "$bad" ]; then echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; fi
if [ "$skipped" -gt 0 ]; then echo "TEST: SKIP $skipped OCR cases ($((n - skipped))/$n passed) - install per stand-deps.txt"; exit 77; fi
echo "TEST: OK $n/$n"; exit 0
