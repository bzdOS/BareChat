# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_GATES
# purpose: Release-gate blocks of the live scenario, run in an END-TO-END ENCRYPTED room with a real
#   second app instance as side B: G1 chat-list preview of the encrypted room after a restart with
#   the saved session, G2 a reaction made by A, and R a repeated typed line in B's window.
# intent: Side B is a second copy of the same app (own nested sway, own profile, own session bus),
#   because only the app itself encrypts and the room must be encrypted for G2 to mean anything;
#   an API client cannot send into it. B's API session (peer) only reads the server: raw /messages
#   with B's token is the wire evidence for G2. A gate is RED when the product shows the defect
#   (the row says what was seen), BLOCKED when the precondition for judging it is missing (the
#   driving did not work), GREEN otherwise; a red gate does not stop the later blocks.
#   Input is real keys and pointer through the nested sways; nothing writes into an app's state.
# context: Sourced by wl_scenario.sh (WL_GATES=1) after the room_state step; uses its helpers and
#   globals (shot, ocr, wait_text, word_at, click_at, step, fail, peer, tokB, rid, run, pids, out).
#   Env: WL_R_N (repeats of R, default 20), WL_R_PAUSE (s between the focus click and typing in R,
#   default 0; a second set runs with WL_R_PAUSE2, default 2, empty = none), WL_R_SETTLE (s after each send, default 6), (the hover bar is found on the frame by its yellow emoji, g_bar_find;
#   the old WL_HOVER_DX/WL_HOVER_DY offsets are gone). Output: rows in the table, lines `GATE G1|G2: GREEN|RED|BLOCKED ...`,
#   `REPEAT: n=N ok=K truncated=M` (plus `lost`, `focus_lost` when a one-character probe did not
#   reach the composer either, `wtype_fail` when the input call itself failed), then
#   `SCENARIO: OK|FAIL step=<first red gate> table=<file>`.
# END_WL_GATES

# shellcheck source=wl_gates_lib.sh
. "$here/wl_gates_lib.sh"

# ---------- driving helpers ----------

runB="$out/runb"; homeB="$out/profile-b"; mkdir -p "$runB"; chmod 700 "$runB"
appsA="$app_pids"; appsB=""
a_dead=0; gate_red=""   # first red or blocked gate step
# purpose: Run a command with the pointer, keyboard and frames pointed at side B's nested sway.
with_b() { local sv="$STAND_WL_RUN" rc; STAND_WL_RUN="$runB"; "$@"; rc=$?; STAND_WL_RUN="$sv"; return $rc; }
# purpose: Record a gate step. input: $1 step, $2 verdict line "GREEN|RED|BLOCKED: reason", $3 frame.
gate_row() {
  local v="${2%%:*}"
  last_frame="$3"
  if [ "$v" = GREEN ]; then steps=$((steps + 1)); steps_row "$table" "$1" OK "$3" "$2"
  else steps_row "$table" "$1" FAIL "$3" "$2"; [ -n "$gate_red" ] || gate_red="$1"; fi
  say "$1 $2"; printf 'GATE %s: %s\n' "$1" "$2"
}
# purpose: Header message count of the chat in a frame text ("· N сообщ."). output: integer or nothing.
header_count() { printf '%s' "$1" | grep -Eo '[0-9]+ ?(сообщ|msg)' | head -1 | grep -Eo '[0-9]+'; }
# purpose: OCR of the composer strip only (the last 60 px). input: $1 png. output: lower-case text.
composer_text() {
  local w h; read -r w h <<<"$(frame_size "$1")"
  magick "$1" -crop "$(( w * 60 / 100 ))x60+$(( w * 22 / 100 ))+$((h - 60))" +repage -colorspace Gray -resize 300% "$out/.cmp.png" &&
    tesseract "$out/.cmp.png" - -l rus+eng --psm 7 2>/dev/null | python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
}
# purpose: The character count the app shows above the composer ("12 символов"). input: $1 png.
# output: the number, or nothing when the line is not readable.
typed_count() {
  local w h; read -r w h <<<"$(frame_size "$1")"
  magick "$1" -crop "$(( w * 60 / 100 ))x24+0+$((h - 115))" +repage -colorspace Gray -resize 400% "$out/.cnt.png" &&
    tesseract "$out/.cnt.png" - -l rus+eng --psm 6 2>/dev/null | grep -Eo '[0-9]+ ?(симв|char)' | head -1 | grep -Eo '[0-9]+'
}
# purpose: What the current frame of the current side shows. output: global login_st = form, ready (chat list or a
# chat screen) or other. A fresh frame is taken on every call.
login_state() {
  local txt; shot "$1" "$2"; txt="$(ocr "$last_frame")"
  if has_all "$txt" 'вход в barechat|имя пользователя'; then login_st=form
  elif has_all "$txt" 'поиск комнат|сообщение'; then login_st=ready
  else login_st=other; fi
}
# purpose: Sign in through the form on the current side. input: $1 user, $2 step name.
# Nothing is typed unless a fresh frame shows the login form: a blind retry after a successful
# sign-in would type into the chat composer and send it.
ui_login() {
  local u="$1" try st i
  for try in 1 2 3; do
    login_state "$2-form$try" "$2"; st="$login_st"
    [ "$st" = ready ] && return 0
    [ "$st" = form ] || return 1
    [ "$try" -gt 1 ] && { wl_input key shift+Tab; wl_input key shift+Tab; }
    wl_input key ctrl+a; printf '%s' "$WL_HS_URL" | wl_input type; sleep 0.5
    wl_input key Tab; wl_input key ctrl+a; printf '%s' "bc_lin_$u" | wl_input type; sleep 0.5
    wl_input key Tab; wl_input key ctrl+a; pw_of "$u" | tr -d '\n' | wl_input type; sleep 0.5
    wl_input key Return
    for i in 1 2 3 4 5 6 7 8 9 10 11 12 13; do
      sleep 3
      login_state "$2-wait$try" "$2"; st="$login_st"
      [ "$st" = ready ] && break
    done
    [ "$st" = ready ] && return 0
    [ "$st" = form ] || return 1
  done
  return 1
}
# purpose: Type one line into the open chat's composer on the current side and send it.
# input: $1 text, $2 step. The line is read back from a frame before Return (a key may be lost).
type_send() {
  local ok=0 w h i want; want="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
  read -r w h <<<"$(frame_size "$last_frame")"
  click_at "$(( w / 2 ))" "$(( h - 35 ))" || fail "$2" "click on the composer"
  sleep 0.5
  for i in 1 2 3; do
    wl_input key ctrl+a; printf '%s' "$1" | wl_input type; sleep 1
    shot "typed-$2" "$2"
    case "$(composer_text "$last_frame")$(ocr "$last_frame")" in *"$want"*) ok=1; break ;; esac
  done
  [ "$ok" = 1 ] || fail "$2" "typed text visible in the composer before Return"
  wl_input key Return; sleep 2
}
# purpose: Move A's pointer onto a message word and click the first emoji of the hover bar.
# input: $1 word, $2 frame to find it in, $3 name of the hover frame. output: none; sets last_frame.
hover_react() {
  local xy x y t sock bar=0 bxy bx by
  xy="$(word_at "$2" "$1")" || return 1
  read -r x y <<<"$xy"
  sock="$(ls "$STAND_WL_RUN"/xdg/sway-ipc.*.sock 2>/dev/null | head -1)"
  # the bar shows only after the app saw the pointer move over the row; it is judged on the frame itself
  # (g_bar_find, band from 90 px above the message word to its line) and its first emoji is clicked where
  # it was found (a bottom-anchored message has its bar 25 px above the word, not 69). Each failed try
  # closes whatever bar or tooltip is open before the next one.
  for t in 1 2 3 4; do
    swaymsg -s "$sock" seat seat0 cursor set "$((x + t * 4))" "$((y + t))" >/dev/null; sleep 0.7
    swaymsg -s "$sock" seat seat0 cursor set "$((x + t * 4 + 2))" "$((y + t + 1))" >/dev/null; sleep 1.2
    shot "$3" react
    bxy="$(g_bar_find "$last_frame" "$((y > 90 ? y - 90 : 0))" "$((y + 5))")" && { bar=1; break; }
    close_bar
  done
  say "hover bar seen=$bar after $t tries"
  [ "$bar" = 1 ] || { close_bar; return 2; }
  read -r bx by <<<"$bxy"
  click_at "$bx" "$by"
  sleep 3
  shot "$3-after" react
  case "$(ocr "$last_frame")" in *"скопировать id пользователя"*) say "sender sheet opened by the click, closed"; wl_input key Escape; sleep 1 ;; esac
  close_bar
}
# purpose: Park the pointer, and if a hover bar is still open on a fresh frame press Escape and park again
#   (three tries), so that no bar or tooltip covers the next bubble (14b: the bar of a failed hover stayed
#   open and hid the next message).
close_bar() {
  local i
  for i in 1 2 3; do
    park_pointer
    shot pp-check close_bar
    g_bar_find "$last_frame" >/dev/null || return 0
    say "hover bar still open after parking (try $i), Escape"
    wl_input key Escape; sleep 1
  done
  say "hover bar could not be closed"
}
# purpose: Park the pointer on empty background so that no hover bar or tooltip is in a frame.
park_pointer() {
  local sock w h; sock="$(ls "$STAND_WL_RUN"/xdg/sway-ipc.*.sock 2>/dev/null | head -1)"
  read -r w h <<<"$(frame_size "$last_frame")"
  swaymsg -s "$sock" seat seat0 cursor set "$((w / 2))" "$((h * 25 / 100))" >/dev/null; sleep 1
}
# purpose: Count of differing pixels between the same region of two frames (0 = identical).
# input: $1 png, $2 png, $3 region WxH+X+Y. output: integer.
reg_diff() { magick compare -metric AE -fuzz 12% "$1[$3]" "$2[$3]" null: 2>&1 | grep -Eo '^[0-9]+' | head -1; }

# ================= side B: second app instance =================
with_b wl_nested_start >>"$log" 2>&1 || fail b_start "nested sway of side B started"
pids="$pids $(cat "$runB/sway.pid")"
with_b app_start "$homeB" "$out/app-b.log"; appsB="$app_pids"; app_pids="$appsA"
with_b wl_wait_first_frame "$out/app-b.log" 90 2>>"$log" || fail b_start "first frame of side B's app"
with_b wait_text b-01-start b_start 'вход в barechat|имя пользователя' 30 || fail b_start "login form on side B"
with_b ui_login "$ub" b-02-login || fail b_login "side B's app signed in"
with_b wait_text b-03-list b_list "$(g_room_re "$room")" 40 || fail b_list "room $room listed on side B"
xy="$(word_at "$last_frame" "$rkey")" || fail b_list "room row of $room found on B's frame"
# shellcheck disable=SC2086
set -- $xy
for i in 1 2 3; do
  with_b click_at "$1" "$2"
  with_b wait_text b-04-chat b_open "$chat_re" 12 && break
done
printf '%s' "$text" | grep -Eq -- "$chat_re" || fail b_open "chat screen of the room on side B"
step b_start "side B is a second app instance, signed in, room $room open (server: $enc)"

# ---- B writes through its composer, A decrypts and shows it ----
mb="hello-from-b-$run"
with_b type_send "$mb" b_to_a
wait_text 07-b-to-a b_to_a "$chat_re && $mb" 60 || fail b_to_a "B's encrypted message shown decrypted in A's chat (A is in the open room)"
step b_to_a "B typed $mb in its own window; A's chat shows it decrypted"
b_frame_before="$out/b-05-before-react.png"
park_pointer; shot 07b-before-react-a b_to_a; a_before="$out/07b-before-react-a.png"
with_b park_pointer; with_b shot b-05-before-react b_to_a
msgs_before="$(header_count "$(ocr "$a_before")")"
raw_before="$(peer raw "$tokB" "$rid" "bc_lin_$ua")"; say "raw before: $raw_before"

# ================= G2: reaction by A =================
hover_rc=0; hover_react "$mb" "$a_before" 08-hover-a || hover_rc=$?
if [ "$hover_rc" = 0 ]; then
  park_pointer; shot 09-react-a g2_react
  a_react="$out/09-react-a.png"; text="$(ocr "$a_react")"
  say "pointer put on B's message, first emoji of the hover bar clicked (frames 08, 08-after, 09); whether it took is judged by the wire"
  raw_after="$(peer raw "$tokB" "$rid" "bc_lin_$ua")"; say "raw after: $raw_after"
  gate_row g2_wire "$(g_wire_verdict "$raw_before" "$raw_after")" "$a_react"
  gate_row g2_count "$(g_count_verdict "$msgs_before" "$(header_count "$text")")" "$a_react"
  with_b park_pointer; with_b shot b-06-react-b g2_both
  # the chip is judged on each frame itself: the bubble grows upward when a chip appears, so the message
  # text is located again on every frame (a band taken from the before frame hit the footer, changed px 0)
  cba="$(g_chip_state "$a_before" "$mb")"; caa="$(g_chip_state "$a_react" "$mb")"
  cbb="$(g_chip_state "$b_frame_before" "$mb")"; cab="$(g_chip_state "$out/b-06-react-b.png" "$mb")"
  say "chip state A before=$cba after=$caa, B before=$cbb after=$cab"
  v="$(g_both_verdict "$cba" "$caa" "$cbb" "$cab")"
  gate_row g2_both_sides "$v" "$out/b-06-react-b.png"
  # revoke: the same emoji again removes it
  hover_react "$mb" "$a_react" 10-hover-revoke-a || true
  sleep 3
  a_pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  park_pointer; shot 11-revoke-a g2_revoke; with_b shot b-07-revoke-b g2_revoke
  raw_rev="$(peer raw "$tokB" "$rid" "bc_lin_$ua")"; say "raw revoke: $raw_rev"
  if [ -z "$a_pid" ] || ! kill -0 "$a_pid" 2>/dev/null; then
    a_dead=1
    gate_row g2_revoke "RED: A's app process is gone after the reaction was toggled off (crash; see the last frames, nothing of it was asked to stop); $raw_rev" "$out/11-revoke-a.png"
  else
    c2a="$(g_chip_state "$out/11-revoke-a.png" "$mb")"; c2b="$(g_chip_state "$out/b-07-revoke-b.png" "$mb")"
    rd0="$(printf '%s' "$raw_after" | sed -n 's/.*redactions_from_sender=\([0-9]*\).*/\1/p')"
    rd1="$(printf '%s' "$raw_rev" | sed -n 's/.*redactions_from_sender=\([0-9]*\).*/\1/p')"
    dl=0
    case "$(g_ocr_text "$out/11-revoke-a.png") $(g_ocr_text "$out/b-07-revoke-b.png")" in *"сообщение удалено"*|*"message deleted"*) dl=1 ;; esac
    cn2="$(header_count "$(g_ocr_text "$out/11-revoke-a.png")")"; cn1="$(header_count "$(g_ocr_text "$a_react")")"
    say "revoke: chip A=$c2a B=$c2b deleted-bubble=$dl count $cn1 to $cn2 redactions $rd0 to $rd1"
    v="$(g_revoke_verdict "$c2a" "$c2b" "$dl" "$cn1" "$cn2" "$([ "${rd1:-0}" -gt "${rd0:-0}" ] && echo 1 || echo 0)")"
    gate_row g2_revoke "$v" "$out/11-revoke-a.png"
  fi
elif [ "$hover_rc" = 2 ]; then
  gate_row g2_wire "BLOCKED: the message word was found but no hover bar showed after 4 tries, nothing clicked" "$out/08-hover-a.png"
else
  gate_row g2_wire "BLOCKED: B's message word not found in A's frame, nothing clicked" "$a_before"
fi

# ================= G3: delete a message =================
# B sends "del-<run>", A shows it, then it is removed. Path: the wire (wl_peer.py redact as B), because the hover
# bar / context menu delete action of B's own bubble could not be confirmed to be reachable by pointer here and
# the live scenario is not run by the author of this block; the row says "path api".
md="del-$run"; del_path=api
close_bar   # an open hover bar of an earlier step would cover the next bubble
with_b type_send "$md" g3_delete
if wait_text 14b-del-before-a g3_delete "$chat_re && $md" 60; then
  park_pointer; shot 14b-del-before-a g3_delete; dba="$out/14b-del-before-a.png"
  with_b park_pointer; with_b shot b-08-del-before-b g3_delete
  ta_b="$(g_ocr_marks_text "$dba")"; tb_b="$(g_ocr_marks_text "$out/b-08-del-before-b.png")"
  cdb="$(header_count "$(g_ocr_text "$dba")")"
  rd="$(peer redact "$tokB" "$rid" "bc_lin_$ub" 2>&1)"; say "redact: $rd"
  case "$rd" in redacted*) ;; *) gate_row g3_delete "BLOCKED: the redaction was not accepted by the server ($rd)" "$dba" ;; esac
  if [ "${rd%% *}" = redacted ]; then
    wait_text 15-del-a g3_delete 'сообщение удалено|message deleted' 30 || true
    park_pointer; shot 15-del-a g3_delete
    with_b wait_text b-08-del-b g3_delete 'сообщение удалено|message deleted' 30 || true
    with_b park_pointer; with_b shot b-08-del-b g3_delete
    ta_a="$(g_ocr_marks_text "$out/15-del-a.png")"; tb_a="$(g_ocr_marks_text "$out/b-08-del-b.png")"
    cda="$(header_count "$(g_ocr_text "$out/15-del-a.png")")"
    say "delete: marks A $(g_deleted_marks "$ta_b") to $(g_deleted_marks "$ta_a"), B $(g_deleted_marks "$tb_b") to $(g_deleted_marks "$tb_a"), count $cdb to $cda"
    gate_row g3_delete "$(g_delete_verdict "$ta_b" "$tb_b" "$ta_a" "$tb_a" "$md" "$cdb" "$cda" "$del_path")" "$out/15-del-a.png"
  fi
else
  gate_row g3_delete "BLOCKED: B's message $md never appeared in A's chat (path $del_path, nothing deleted)" "$out/14b-del-before-a.png"
fi

# ================= G1: preview after restart =================
ml="last-$run"
if [ "$a_dead" = 1 ]; then
  # A crashed at the revoke: start it again with the saved session; it stays on the chat list, whose row
  # must show B's last message live before the restart under test
  app_pids="$appsA"; app_stop
  app_start "$homeA" "$out/app-a1b.log"; appsA="$app_pids"
  wl_wait_first_frame "$out/app-a1b.log" 90 2>>"$log" || fail restart_a "first frame of A after the crash"
  wait_text 11b-after-crash-a restart_a "поиск комнат" 60 || fail restart_a "chat list after the crash restart"
  with_b type_send "$ml" g1_last
  wait_text 12-last-a g1_last "$ml" 60 || fail g1_last "B's last message shown in A's chat list before the restart under test"
  step g1_last "after A's crash and fresh start, B's last message $ml shown in A's chat list"
else
  close_bar
  with_b type_send "$ml" g1_last
  wait_text 12-last-a g1_last "$chat_re && $ml" 60 || fail g1_last "B's last message shown in A's chat before the restart"
  step g1_last "B's last message $ml shown in A's chat before the restart"
fi

# purpose: Restart A with its saved session and judge the list row of the room; the first list frame
#   and the settled one (5 s later) are both read, a placeholder in either is RED.
# input: $1 step name, $2 frame prefix, $3 "term" or "kill" (how the old process ends).
g1_restart() {
  local lt1 lt2 v
  app_pids="$appsA"
  [ "$3" = kill ] && { kill -9 $app_pids 2>/dev/null; sleep 1; }   # only pids this run recorded
  app_stop
  app_start "$homeA" "$out/app-$2.log"; appsA="$app_pids"
  wl_wait_first_frame "$out/app-$2.log" 90 2>>"$log" || fail restart_a "first frame of the restarted app ($3)"
  wait_text "$2-list-first" restart_a "поиск комнат" 60 || fail restart_a "chat list shown after restart ($3)"
  printf '%s' "$text" | grep -Eq 'вход в barechat|имя пользователя' && fail restart_a "sign-in form shown after restart ($3)"
  lt1="$text"
  sleep 5; shot "$2-list-settled" restart_a; lt2="$(ocr "$last_frame")"
  g_room_listed "$lt2" "$room" || { gate_row "$1" "BLOCKED: room $room not in the list after restart ($3)" "$last_frame"; return; }
  v="$(g_preview_verdict "$lt1" "$ml")"
  case "$v" in RED*) v="$v (first list frame, $3 restart)" ;; *) v="$(g_preview_verdict "$lt2" "$ml") ($3 restart)" ;; esac
  gate_row "$1" "$v" "$last_frame"
}
g1_restart g1_preview 13 term
# a second restart, the old process killed hard instead of asked to stop
g1_restart g1_preview_kill 14 kill

# ================= R: repeated typing in B's window =================
# Each repeat: click on the composer, optional pause, ctrl+a, probe that the field took a one-character
# line, ctrl+a, type the full line, read the app's own character count above the composer from a frame
# (12 = whole line), then Return. The snackbar that follows a send covers the composer for a few seconds
# and swallows the next click, so the loop waits it out first.
# purpose: Separate a lost click/focus from a lost keystroke. Types one character into the composer
#   after the focus click, reads the app's counter, then clears the field. input: $1 tag, $2 iteration.
#   output: focus | lost-focus; sideEffects: one frame and one extra type call.
r_focus_probe() {
  local cn
  with_b wl_input key ctrl+a
  printf 'x' | with_b wl_input type
  sleep 0.4
  with_b shot "r-$1-$2-focus" repeat
  cn="$(typed_count "$last_frame")"
  with_b wl_input key ctrl+a
  g_focus_state "$cn"
}
# purpose: One set of repeats. input: $1 tag, $2 pause s. output: sets r_ok r_tr r_lost r_other,
#   r_focus_lost, r_typefail, prints the line.
r_set() {
  local i c cn w h f wrc rn="${WL_R_N:-20}"
  r_ok=0; r_tr=0; r_lost=0; r_other=0; r_focus_lost=0; r_typefail=0
  with_b shot "b-08-r-$1-start" repeat
  read -r w h <<<"$(frame_size "$last_frame")"
  for i in $(seq 1 "$rn"); do
    sleep "${WL_R_SETTLE:-6}"
    with_b click_at "$(( w / 2 ))" "$(( h - 35 ))"
    [ "$2" != 0 ] && sleep "$2"
    f="$(r_focus_probe "$1" "$(printf %02d "$i")")"
    [ "$f" = focus ] || r_focus_lost=$((r_focus_lost + 1))
    with_b wl_input key ctrl+a; printf '%s' "hello from B" | with_b wl_input type
    wrc=$?
    [ "$wrc" = 0 ] || r_typefail=$((r_typefail + 1))
    sleep 0.8
    with_b shot "r-$1-$(printf %02d "$i")" repeat
    cn="$(typed_count "$last_frame")"
    c="$(g_typed_class "$(composer_text "$last_frame")" "$cn")"
    case "$c" in
      ok) r_ok=$((r_ok + 1)) ;;
      truncated) r_tr=$((r_tr + 1)); say "R $1 $i truncated: app count=${cn:-?}" ;;
      lost) r_lost=$((r_lost + 1)); say "R $1 $i nothing typed reached the composer (focus=$f, wtype rc=$wrc)" ;;
      *) r_other=$((r_other + 1)) ;;
    esac
    steps_row "$table" "r_$1_$(printf %02d "$i")" "$([ "$c" = ok ] && echo OK || echo FAIL)" "$last_frame" "typed line read as: $c, the app counts ${cn:-?} characters, focus probe=$f, wtype rc=$wrc (pause before typing $2 s)"
    with_b wl_input key Return
  done
  rline="REPEAT: n=$rn ok=$r_ok truncated=$r_tr"
  [ "$r_lost" -gt 0 ] && rline="$rline lost=$r_lost"
  [ "$r_other" -gt 0 ] && rline="$rline other=$r_other"
  [ "$r_focus_lost" -gt 0 ] && rline="$rline focus_lost=$r_focus_lost"
  [ "$r_typefail" -gt 0 ] && rline="$rline wtype_fail=$r_typefail"
}
rp="${WL_R_PAUSE:-0}"
r_set p0 "$rp"
say "$rline"; steps_row "$table" repeat "$([ "$r_ok" = "${WL_R_N:-20}" ] && echo OK || echo FAIL)" "" "$rline pause=${rp}s"
printf '%s\n' "$rline"
if [ -n "${WL_R_PAUSE2-2}" ] && [ "${WL_R_PAUSE2-2}" != "$rp" ]; then
  r_set p2 "${WL_R_PAUSE2-2}"
  say "$rline (pause ${WL_R_PAUSE2-2}s)"; steps_row "$table" repeat_pause "$([ "$r_ok" = "${WL_R_N:-20}" ] && echo OK || echo FAIL)" "" "$rline pause=${WL_R_PAUSE2-2}s"
  printf '%s  (pause before typing %ss)\n' "$rline" "${WL_R_PAUSE2-2}"
fi
# the instrument is shown to see a cut line: a deliberately short line must be read as truncated
read -r w h <<<"$(frame_size "$last_frame")"
sleep "${WL_R_SETTLE:-6}"
with_b click_at "$(( w / 2 ))" "$(( h - 35 ))"; with_b wl_input key ctrl+a; printf '%s' "hello fr" | with_b wl_input type; sleep 1
with_b shot r-probe repeat; cn="$(typed_count "$last_frame")"
pc="$(g_typed_class "$(composer_text "$last_frame")" "$cn")"
steps_row "$table" r_probe "$([ "$pc" = truncated ] && echo OK || echo FAIL)" "$last_frame" "instrument check: the 8-character line 'hello fr' is read as $pc (count ${cn:-?})"
with_b wl_input key ctrl+a; with_b wl_input key BackSpace

# ---- finish ----
left="$(teardown_pids "$pids")" || fail teardown "all processes of this run stopped (alive: $left)"
pids=""
lo_end="$(lo_check "$(date +%s)")"
new=""
for p in $(lo_pids "$lo_end"); do case " $base_pids " in *" $p "*) ;; *) new="$new $p" ;; esac; done
[ -z "$new" ] || fail leftover_end "processes not in the start baseline:$new ($lo_end)"
steps_row "$table" leftover_end OK "" "no new leftover; $lo_end"
done_flag=1
if [ -n "$gate_red" ]; then printf 'SCENARIO: FAIL step=%s table=%s\n' "$gate_red" "$table"; exit 1; fi
printf 'SCENARIO: OK steps=%s table=%s\n' "$steps" "$table"
exit 0
