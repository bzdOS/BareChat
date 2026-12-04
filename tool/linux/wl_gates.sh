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
#   `REPEAT: n=N ok=K truncated=M` (plus `lost_focused` when a whole line read nothing while the
#   field was focused at typing — judged with no retry, it is the loss the gate exists to catch;
#   `wtype_fail` when the input call itself failed; `nofocus` when no click focused the field in
#   three tries and the line was not typed into anything; `refocus=K` lines that typed after K
#   extra clicks — the click was the miss, not the app; `nodelivery` when the app's own trace
#   shows zero key events since the typing began — the burst died in the stand's delivery before
#   the app process, one such line keeps the set green, two color it red); a set that missed lines
#   is a red gate
#   (step=repeat) — it used to only note FAIL rows while SCENARIO stayed OK, then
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
# purpose: Whether the composer field of a frame holds focus. input: $1 png. The field's own grey
#   says it: #E2E2E2 idle, #D9D9D9 focused (the same two shades the composer read masks, each at
#   fuzz 1%, so the shades stay apart). The lowest grey run of the lower 70% is the field (the same
#   row scan as the composer read in wl_scenario.sh); the run's own shade then decides — pixels of
#   the #D9D9D9 shade dominate the run's rows only when the field is focused. A pixel scan, not an
#   OCR: nothing here must sit seconds between the click and the burst. output: rc 0 focused,
#   rc 1 idle or no field grey found (a covered or unfocused field is a miss for the caller),
#   rc 2 focused grey but no caret in this frame (hover, or the caret is in its blink-off half).
#   The grey is not enough (hover paints it too): the caret must also be seen (caret_pixels).
composer_focused() {
  local h y0 y1
  h="$(identify -format '%h' "$1")"
  read -r y0 y1 <<<"$(magick "$1" -alpha off -fuzz 1% -fill white -opaque '#E2E2E2' -opaque '#D9D9D9' -fill black +opaque white -colorspace Gray -scale "1x${h}!" -depth 8 txt:/dev/stdout 2>/dev/null |
    awk -F'[,: ]+' -v lo="$((h * 70 / 100))" 'NR>1 && $2 >= lo { v = substr($0, index($0, "gray(") + 5) + 0
      if (v > 12) { if (s == "") s = $2; e = $2; next }
      if (s != "" && e - s >= 19) { rs = s; re = e } s = "" }
      END { if (s != "" && e - s >= 19) { rs = s; re = e } if (rs != "") print rs, re }')"
  [ -n "$y1" ] || return 1
  [ "$(magick "$1" -crop "x$((y1 - y0 + 1))+0+$y0" +repage -alpha off -fuzz 1% -fill white -opaque '#D9D9D9' -fill black +opaque white -colorspace Gray -scale '1x1!' -depth 8 txt:/dev/stdout 2>/dev/null |
    awk -F'[,: ]+' 'NR>1 { v = substr($0, index($0, "gray(") + 5) + 0 } END { print (v > 12 ? "yes" : "no") }')" = yes ] || return 1
  # the grey alone is not focus: on Linux the same #D9D9D9 shows on mouse hover. Focus needs the
  # text caret, a thin vertical Material-primary bar inside the field (left 60%, inside y0..y1).
  [ "$(caret_pixels "$1" "$y0" "$y1")" -ge 8 ] || return 2
}
# purpose: Count the caret-blue pixels (blue clearly above red, red low) in the left part of the
#   composer band y0..y1 of a frame. input: $1 png, $2 y0, $3 y1. output: integer. Pixel read only.
caret_pixels() {
  local w; w="$(identify -format '%w' "$1")"
  magick "$1" -alpha off -crop "$(( w * 60 / 100 ))x$(( $3 - $2 + 1 ))+$(( w * 5 / 100 ))+$2" +repage -depth 8 txt:/dev/stdout 2>/dev/null |
    awk -F'[(),: ]+' 'NR>1 && $5 - $3 >= 90 && $3 < 90 && $5 >= 140 { n++ } END { print n + 0 }'
}
# purpose: The character count the app shows above the composer ("12 символов"). input: $1 png.
# output: the number, or nothing when the line is not readable. The line sits 63..88 px above the
# bottom edge in every kept run (23-26.11, both focus-ring layouts: glyphs at y 972..988 of 1051),
# so the old 24 px band at h-115 (936..960) read nothing in every run: the focus probe counted
# lost-focus and the count fell back to composer OCR. A 40 px band at h-92 covers 959..999.
typed_count() {
  local w h; read -r w h <<<"$(frame_size "$1")"
  magick "$1" -crop "$(( w * 60 / 100 ))x40+0+$((h - 92))" +repage -colorspace Gray -resize 400% "$out/.cnt.png" &&
    tesseract "$out/.cnt.png" - -l rus+eng --psm 6 2>/dev/null | grep -Eo '[0-9]+ ?(симв|char)' | head -1 | grep -Eo '[0-9]+'
}
# purpose: Lower-case OCR text of the chat header strip (the room title line, "scn-041421"), the same
#   line the repeat room check is judged on. The title sits after the avatar, before the search icon:
#   in every frame of the run of 30.11 (r-p0-01..20, 632x1022) the band 320x44+76+30 reads the name
#   exactly, hence the proportional crop w/2 x h*44/1000 at (w*12/100, h*30/1000). input: $1 png.
#   output: one line, or nothing when the band reads nothing.
header_room_text() {
  local t w h; read -r w h <<<"$(frame_size "$1")"; t="$(mktemp -d)"
  magick "$1" -crop "$(( w / 2 ))x$(( h * 44 / 1000 ))+$(( w * 12 / 100 ))+$(( h * 30 / 1000 ))" +repage -colorspace Gray -resize 300% "$t/a.png" &&
    tesseract "$t/a.png" - -l rus+eng --psm 7 2>/dev/null | python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
  rm -rf "$t"
}
# purpose: What the current frame of the current side shows. output: global login_st = form, ready (chat list or a
# chat screen), syncing (signed in, header «Чаты (N)» and the first-sync spinner, no list yet) or other. A fresh frame is taken on every call.
login_state() {
  local txt; shot "$1" "$2"; txt="$(ocr "$last_frame")"
  if has_all "$txt" 'вход в barechat|имя пользователя'; then login_st=form
  elif has_all "$txt" "$(list_needle)|сообщение"; then login_st=ready
  elif chats_syncing "$txt"; then login_st=syncing
  else login_st=other; fi
}
# purpose: Sign in through the form on the current side. input: $1 user, $2 step name.
# Nothing is typed unless a fresh frame shows the login form: a blind retry after a successful
# sign-in would type into the chat composer and send it.
# purpose: The sign-in succeeded and the first sync is still running: keep waiting for the chat list, bounded
#   by WL_SYNC_EXTRA polls of 3 s (default 30 = 90 s). input: $1 step name. rc 0 ready, 1 still not ready.
ui_login_sync_wait() {
  local i
  for i in $(seq 1 "${WL_SYNC_EXTRA:-30}"); do
    sleep 3
    login_state "$1-sync$i" "$1"
    [ "$login_st" = ready ] && return 0
    [ "$login_st" = syncing ] || return 1
  done
  return 1
}
ui_login() {
  local u="$1" try st i
  for try in 1 2 3; do
    login_state "$2-form$try" "$2"; st="$login_st"
    [ "$st" = ready ] && return 0
    [ "$st" = syncing ] && { ui_login_sync_wait "$2" && return 0; return 1; }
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
    [ "$st" = syncing ] && { ui_login_sync_wait "$2" && return 0; return 1; }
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
  local xy x y t sock bar=0 bxy bx by ox oy
  read -r ox oy <<<"$(wl_frame_origin)"
  xy="$(word_at "$2" "$1")" || return 1
  read -r x y <<<"$xy"
  sock="$(ls "$STAND_WL_RUN"/xdg/sway-ipc.*.sock 2>/dev/null | head -1)"
  # the bar shows only after the app saw the pointer move over the row; it is judged on the frame itself
  # (g_bar_find, band from 90 px above the message word to its line) and its first emoji is clicked where
  # it was found (a bottom-anchored message has its bar 25 px above the word, not 69). Each failed try
  # closes whatever bar or tooltip is open before the next one.
  for t in 1 2 3 4; do
    swaymsg -s "$sock" seat seat0 cursor set "$((x + ox + t * 4))" "$((y + oy + t))" >/dev/null; sleep 0.7
    swaymsg -s "$sock" seat seat0 cursor set "$((x + ox + t * 4 + 2))" "$((y + oy + t + 1))" >/dev/null; sleep 1.2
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
  local sock w h ox oy; sock="$(ls "$STAND_WL_RUN"/xdg/sway-ipc.*.sock 2>/dev/null | head -1)"
  read -r w h <<<"$(frame_size "$last_frame")"; read -r ox oy <<<"$(wl_frame_origin)"
  swaymsg -s "$sock" seat seat0 cursor set "$((ox + w / 2))" "$((oy + h * 25 / 100))" >/dev/null; sleep 1
}
# purpose: Count of differing pixels between the same region of two frames (0 = identical).
# input: $1 png, $2 png, $3 region WxH+X+Y. output: integer.
reg_diff() { magick compare -metric AE -fuzz 12% "$1[$3]" "$2[$3]" null: 2>&1 | grep -Eo '^[0-9]+' | head -1; }

# ================= side B: second app instance =================
with_b wl_nested_start >>"$log" 2>&1 || fail b_start "nested sway of side B started"
pids="$pids $(cat "$runB/sway.pid")"
# side B runs on default settings (Allow erase off): its own deletion must still erase on B (owner's rule),
# the receiver setting is tried on A in a second pass (g3_delete_erase_receiver).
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
with_b type_send "$md" g3_delete_keep
if wait_text 14b-del-before-a g3_delete_keep "$chat_re && $md" 60; then
  park_pointer; shot 14b-del-before-a g3_delete_keep; dba="$out/14b-del-before-a.png"
  with_b park_pointer; with_b shot b-08-del-before-b g3_delete_erase
  ta_b="$(g_ocr_marks_text "$dba")"; tb_b="$(g_ocr_marks_text "$out/b-08-del-before-b.png")"
  cdb="$(header_count "$(g_ocr_text "$dba")")"
  redb="$(g_red_count "$dba")"
  rd="$(peer redact "$tokB" "$rid" "bc_lin_$ub" 2>&1)"; say "redact: $rd"
  case "$rd" in redacted*) ;; *)
    gate_row g3_delete_keep "BLOCKED: the redaction was not accepted by the server ($rd)" "$dba"
    gate_row g3_delete_erase "BLOCKED: the redaction was not accepted by the server ($rd)" "$dba" ;; esac
  if [ "${rd%% *}" = redacted ]; then
    # B's own deletion erases its copy whatever the setting; the wait below is for the stub, which must NOT come, which gets the same redaction
    with_b wait_text b-08-del-b g3_delete_erase 'сообщение удалено|message deleted' 30 || true
    sleep 6
    park_pointer; shot 15-del-a g3_delete_keep
    with_b park_pointer; with_b shot b-08-del-b g3_delete_erase
    ta_a="$(g_ocr_marks_text "$out/15-del-a.png")"; tb_a="$(g_marks_text_best "$out/b-08-del-b.png")"
    cda="$(header_count "$(g_ocr_text "$out/15-del-a.png")")"
    reda="$(g_red_count "$out/15-del-a.png")"
    say "delete: red pixels on A $redb to $reda, marks B $(g_deleted_marks "$tb_b") to $(g_deleted_marks "$tb_a"), count B $(header_count "$(g_ocr_text "$out/b-08-del-before-b.png")") to $(header_count "$(g_ocr_text "$out/b-08-del-b.png")")"
    # keep: A, Allow erase off (default). erase: B, default settings, own deletion (owner's rule: always erased)
    gate_row g3_delete_keep "$(g_delete_keep_verdict "$ta_b" "$tb_b" "$ta_a" "$tb_a" "$md" "$redb" "$reda" "$del_path")" "$out/15-del-a.png"
    gate_row g3_delete_erase "$(g_delete_erase_verdict "$tb_b" "$tb_a" "$md" "$(header_count "$(g_ocr_text "$out/b-08-del-before-b.png")")" "$(header_count "$(g_ocr_text "$out/b-08-del-b.png")")" "$del_path")" "$out/b-08-del-b.png"
  fi
else
  gate_row g3_delete_keep "BLOCKED: B's message $md never appeared in A's chat (path $del_path, nothing deleted)" "$out/14b-del-before-a.png"
  gate_row g3_delete_erase "BLOCKED: B's message $md never appeared in A's chat (path $del_path, nothing deleted)" "$out/14b-del-before-a.png"
fi

# ---- second pass: the receiver setting. A gets Allow erase ON (prefs file read at start, so A is restarted
# with its saved session), B sends a new message and deletes it, the verdict is judged on A ----
# One A home and one run are kept: a second A home would need a second sign-in and device; a restart with the
# saved session is the same thing G1 already does.
wl_set_a_erase() {
  local pf="$homeA/.local/share/im.barechat/shared_preferences.json"
  mkdir -p "$homeA/.local/share/im.barechat"
  g_prefs_set_true "$pf" flutter.allowErase || return 1
  app_pids="$appsA"; app_stop
  app_start "$homeA" "$out/app-a-erase.log"; appsA="$app_pids"
  wl_wait_first_frame "$out/app-a-erase.log" 90 2>>"$log" || return 1
  wl_open_room_by_search 14c-a-erase-list g3_delete_erase_receiver
}
# purpose: From A's chat list, narrow the list to this run's room through the search field, click the row and
#   wait for the chat. Unread rooms of older runs sit above this (read) room, so the visible list is not enough.
#   input: $1 frame prefix, $2 step. Bounded: 3 tries, each with its own waits.
wl_open_room_by_search() {
  local pre="$1" stp="$2" try xy3 j
  for try in 1 2 3; do
    wait_text "$pre" "$stp" "$(list_needle)" 60 || continue
    xy3="$(WORD_AT_TOP=0 word_at "$last_frame" "комнат")" || continue
    # shellcheck disable=SC2086
    set -- $xy3
    click_at "$1" "$2"; sleep 1
    wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
    shot "$pre-s$try" "$stp"
    # the digits also stand in the search field and the "1 комната соответствует" line: take the lowest match, the row
    xy3="$(WORD_AT_PICK=last word_at "$last_frame" "$rkey")" || continue
    # shellcheck disable=SC2086
    set -- $xy3
    for j in 1 2 3; do
      click_at "$1" "$2"
      wait_text "$pre-chat" "$stp" "$chat_re" 12 && break
    done
    printf '%s' "$text" | grep -Eq -- "$chat_re" && return 0
  done
  return 1
}
if wl_set_a_erase; then
  me="delr-$run"
  with_b type_send "$me" g3_delete_erase_receiver
  if wait_text 14e-delr-before-a g3_delete_erase_receiver "$chat_re && $me" 60; then
    park_pointer; shot 14e-delr-before-a g3_delete_erase_receiver; ea0="$(g_ocr_marks_text "$last_frame")"
    ec0="$(header_count "$(g_ocr_text "$last_frame")")"
    rd="$(peer redact "$tokB" "$rid" "bc_lin_$ub" 2>&1)"; say "redact (receiver pass): $rd"
    if [ "${rd%% *}" = redacted ]; then
      sleep 8; park_pointer; shot 14f-delr-after-a g3_delete_erase_receiver
      ea1="$(g_marks_text_best "$last_frame")"; ec1="$(header_count "$(g_ocr_text "$last_frame")")"
      gate_row g3_delete_erase_receiver "$(g_delete_erase_receiver_verdict "$ea0" "$ea1" "$me" "$ec0" "$ec1" "$del_path")" "$last_frame"
    else
      gate_row g3_delete_erase_receiver "BLOCKED: the redaction was not accepted by the server ($rd)" "$last_frame"
    fi
  else
    gate_row g3_delete_erase_receiver "BLOCKED: B's message $me never appeared in A's chat (nothing deleted)" "$last_frame"
  fi
else
  gate_row g3_delete_erase_receiver "BLOCKED: A could not be restarted with Allow erase on and the room reopened" "$last_frame"
fi

# ================= G1: preview after restart =================
ml="last-$run"
if [ "$a_dead" = 1 ]; then
  # A crashed at the revoke: start it again with the saved session; it stays on the chat list, whose row
  # must show B's last message live before the restart under test
  app_pids="$appsA"; app_stop
  app_start "$homeA" "$out/app-a1b.log"; appsA="$app_pids"
  wl_wait_first_frame "$out/app-a1b.log" 90 2>>"$log" || fail restart_a "first frame of A after the crash"
  wait_text 11b-after-crash-a restart_a "$(list_needle)" 60 || fail restart_a "chat list after the crash restart"
  with_b type_send "$ml" g1_last
  wait_text 12-last-a g1_last "$ml" 60 || fail g1_last "B's last message shown in A's chat list before the restart under test"
  step g1_last "after A's crash and fresh start, B's last message $ml shown in A's chat list"
else
  close_bar
  # a failed receiver pass may have left A on the chat list: reopen the room first, never fail g1_last for it
  shot 12-pre-a g1_last
  case "$(ocr "$last_frame")" in *"$(list_needle)"*) wl_open_room_by_search 12-reopen-a g1_last || true ;; esac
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
  wait_text "$2-list-first" restart_a "$(list_needle)" 60 || fail restart_a "chat list shown after restart ($3)"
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

# purpose: Side B re-opens the run's room after the app navigated away mid-set (to the room list
#   or another room): Shift+H is the app's own "to the room list" key on the chat screen, the
#   search field then narrows the list to the run's room (stale rooms of older runs sit around —
#   the same reason wl_open_room_by_search searches on A), the lowest rkey match is the row.
#   input: none (reads $room, $rkey, $chat_re). output: rc 0 when the run room's chat is back on
#   B's frame (last_frame), rc 1 after 3 tries; the caller's next line re-checks the header anyway.
r_reopen_room() {
  local try xy3 j
  for try in 1 2 3; do
    with_b wl_input key shift+h
    sleep 2
    with_b wait_text "r-reopen-$try" r_reopen "$(list_needle)" 30 || continue
    xy3="$(WORD_AT_TOP=0 word_at "$last_frame" "комнат")" || continue
    # shellcheck disable=SC2086
    set -- $xy3
    with_b click_at "$1" "$2"; sleep 1
    with_b wl_input key ctrl+a; printf '%s' "$room" | with_b wl_input type; sleep 2
    xy3="$(WORD_AT_PICK=last word_at "$last_frame" "$rkey")" || continue
    # shellcheck disable=SC2086
    set -- $xy3
    for j in 1 2 3; do
      with_b click_at "$1" "$2"
      with_b wait_text "r-reopen-$try-chat" r_reopen_chat "$chat_re" 12 && return 0
    done
  done
  return 1
}

# ================= R: repeated typing in B's window =================
# Each repeat: click on the composer, the field's own grey decides what the click did — a pixel
# scan, not an OCR, so nothing slow sits between the click and the burst — then ctrl+a, the full
# line back-to-back, the app's own character count above the composer from one frame (12 = whole
# line) and Return. The snackbar that follows a send covers the composer for a few seconds and
# swallows the next click, so the loop waits it out first.
#   A field that reads unfocused after the click is a click that went somewhere else: up to two
# more clicks, each judged the same way, and the line types only once the field reads focused
# (refocus=K in the REPEAT line, the frame of every try kept as evidence) — the miss was the
# stand's delivery, not the app. A field that never reads focused is not typed into at all: a
# burst typed while unfocused lands in whatever holds focus, which is the wrongroom lie, not
# evidence (nofocus=K, the line is not judged, the set stays red). The typed one-character focus
# probe stays gone: verifying it needed tesseract between the probe and the line, and that
# shot->tesseract window is exactly where a whole line was lost under load — the probe's 'x'
# stayed in the field while the line typed seconds later went nowhere. The shade read is
# milliseconds (composer_focused), and it reads the state the burst types into.
#   A field that reads focused, takes the whole burst at wtype rc=0 and still shows nothing is
# the loss the gate exists to catch — a family's typed text vanishing — so it is lost_focused
# and judged with no retry: the product answers for it, the instrument does not hide it (the run
# of 30.11 lost 5 of 20 this way, every one of them on a focused field, r-p0-04 among them).
# The line is judged by the client's own composer state, not by the frame: the app log
# (app-b.log, input trace) carries "TextInputClient.updateEditingState ... len=<n>" for every edit,
# and the last one since the typing began (g_app_composer_len) is the length the composer held
# (g_app_line_class: 12 ok, 1..11 truncated, >12 extra, no edit at all lost). The frame is
# evidence for a human. Why: on 04.12 (autobuild d66f1294, run scn-20261204-040836) line r_p0_07
# was marked lost_focused by the frame read 0.8 s after typing, while the app's trace showed
# len=12 at 1796347035234 ms and the Return that emptied the field after it; the frame (01:17:16)
# showed an empty composer because the paint lagged under load of about 22. When the app says ok
# and the frame said otherwise the row stays green and counts framelag=K. A log with no input
# trace falls back to the frame judgment. Any class but ok is a red row — the gate
# still colors on the first missed line. The count alone does not say WHERE the line went:
# another room's composer counts just the same (the run of 30.11 typed lines 8-20 into
# lite-125239 and every one counted ok), so the same frame's header must show the run's room
# (g_room_line_class) — a line in any other room is wrongroom, a red row however clean the count.
#   The trace also says whether the burst entered the app at all: the same INPUTTRACE carries one
# "key" line per hardware key event reaching Dart (g_app_keys_since counts them). A judged row
# with NO edit AND NO key line since the typing began is nodelivery: the burst died in the
# stand's delivery before the app process — wtype rc=0, the composer read focused, the app stayed
# focused (its own composer lines say focus=true) and no surface received the line — and a product
# cannot answer for keys it never received, so the line is not judged against the product. One
# nodelivery line keeps the set green (nodelivery=K named in the REPEAT line); two or more keep
# it red (r_finish_row). Why: 04.12, run of the afternoon: under a load spike of 30 (sampler
# 15.5→30.0 across the window) line r_p0_06 read lost_focused while the app's trace showed zero
# key events between its Return at 14:35:36Z and 14:36:03Z — the fourth master red of that week
# on this gate, every earlier one closed by a mere green rerun of the next commit. A trace
# without key lines (older log) still judges by the composer length alone, as before.
# purpose: How long to sleep so the next shot starts at a given phase of the 1 s caret blink,
#   counted from the start of the first shot. input: $1 ms elapsed since then, $2 phase ms (0..999).
#   output: seconds as d.ddd, in 0.000..0.999 (the next time elapsed mod 1000 equals the phase).
blink_wait() {
  local wt=$(( ( ($2 - $1 % 1000) % 1000 + 1000 ) % 1000 ))
  printf '%d.%03d\n' $((wt / 1000)) $((wt % 1000))
}
# purpose: One set of repeats. input: $1 tag, $2 pause s. output: sets r_ok r_tr r_lost r_other,
#   r_typefail r_room r_refocus r_nofocus r_framelag r_nodelivery, prints the line.
r_set() {
  local i c c_frame al nk ts_ms cn w h wrc rn="${WL_R_N:-20}" hr note att fc cfr t0 fx k ph
  r_ok=0; r_tr=0; r_lost=0; r_other=0; r_typefail=0; r_room=0; r_refocus=0; r_nofocus=0; r_framelag=0; r_nodelivery=0
  with_b shot "b-08-r-$1-start" repeat
  read -r w h <<<"$(frame_size "$last_frame")"
  for i in $(seq 1 "$rn"); do
    sleep "${WL_R_SETTLE:-6}"
    # the pre-click frame is the state the click lands on: a click on the chat list opens the row
    # under (w/2, h-35) — the oldest room — and everything typed after goes there, not to the run's
    # room (the run of 30.11 lost lines 7-20 exactly this way); it is evidence for the cause, the
    # verdict below is read from the frame after the typing.
    with_b shot "r-$1-$(printf %02d "$i")-pre" repeat
    # the pre frame also decides the room: a header naming another room means the app navigated
    # away since the last Return — one such navigation (the run of 30.11 21:07Z, at line 14, right
    # after a send-completed snackbar) had the gate type the remaining 5 lines and the whole pause
    # set into the oldest stale room lite-check-130502. The line is not typed into the foreign
    # room: the row is red, the run room is re-opened, the next line measures the room again.
    # The check reads the pre frame, BEFORE the click — nothing slow sits between the click and
    # the burst: the old probe's tesseract window was exactly where a whole line was lost.
    hr="$(header_room_text "$last_frame")"
    if [ "$(g_room_line_class ok "$hr" "$room")" = wrongroom ]; then
      r_room=$((r_room + 1))
      say "R $1 $i not the run room before typing: ${hr:-none}, the run room is $room; nothing typed, re-opening"
      steps_row "$table" "r_$1_$(printf %02d "$i")" FAIL "$last_frame" "the app left the run room before the line was typed (the header shows ${hr:-none}, not the run room $room); nothing typed, the run room was re-opened"
      r_reopen_room || say "R $1 $i re-open failed; the next line re-checks the header"
      continue
    fi
    # the click is judged before anything is typed: the field's grey says whether it took focus
    fc=""
    for att in 0 1 2; do
      with_b click_at "$(( w / 2 ))" "$(( h - 35 ))"
      [ "$2" != 0 ] && sleep "$2"
      t0="$(date +%s%N)"
      with_b shot "r-$1-$(printf %02d "$i")-focus$att" repeat
      composer_focused "$last_frame"; cfr=$?
      if [ "$cfr" = 0 ]; then fc=$att; break; fi
      # grey without a caret: hover paints the same grey, but the caret also blinks (500 ms on,
      # 500 ms off, free-running: a click on a focused field does not restart it). One more frame
      # at a fixed delay can land in the same off phase every time (the 30.11-01.12 nofocus lines:
      # a ~1.0 s shot spacing against the 1.0 s blink period). So two more frames are started at
      # 1/3 and 2/3 of the period after this one (mod 1 s, measured from the start of each shot):
      # the off half-period covers at most two of three points a third apart, so a focused field
      # shows its caret in at least one. A caret in any frame is focus; none leaves it unfocused.
      if [ "$cfr" = 2 ]; then
        fx=""
        for k in b c; do
          [ "$k" = b ] && ph=333 || ph=667
          sleep "$(blink_wait "$(( ($(date +%s%N) - t0) / 1000000 ))" "$ph")"
          with_b shot "r-$1-$(printf %02d "$i")-focus${att}$k" repeat
          if composer_focused "$last_frame"; then fx=1; break; fi
        done
        if [ -n "$fx" ]; then fc=$att; break; fi
      fi
    done
    if [ -z "$fc" ]; then
      r_nofocus=$((r_nofocus + 1))
      say "R $1 $i nofocus: no click focused the composer in 3 tries, nothing typed (frames -focus0..2)"
      steps_row "$table" "r_$1_$(printf %02d "$i")" FAIL "$last_frame" "the click never focused the composer (3 tries, frames -focus0..2), the line was not typed into anything and is not judged (pause before typing $2 s)"
      continue
    fi
    [ "$fc" -gt 0 ] && r_refocus=$((r_refocus + 1))
    ts_ms="$(date +%s%3N)"
    with_b wl_input key ctrl+a; printf '%s' "hello from B" | with_b wl_input type
    wrc=$?
    [ "$wrc" = 0 ] || r_typefail=$((r_typefail + 1))
    sleep 0.8
    with_b shot "r-$1-$(printf %02d "$i")" repeat
    cn="$(typed_count "$last_frame")"
    c_frame="$(g_typed_class "$(composer_text "$last_frame")" "$cn")"
    if grep -q INPUTTRACE "$out/app-b.log" 2>/dev/null; then
      al="$(g_app_composer_len "$out/app-b.log" "$ts_ms")"
      nk="$(g_app_keys_since "$out/app-b.log" "$ts_ms")"
    else al=notrace; nk=notrace; fi
    c="$(g_app_line_class "$al" "$c_frame")"
    # keys the app never saw were never the app's to lose: no edit AND no key line since the
    # typing began means the burst died in the stand's delivery before the app process (the
    # 04.12 run under a load spike of 30: wtype rc=0, composer read focused, the app trace has
    # zero key lines, no surface received the line) — that is nodelivery, not a product loss.
    # The composer reporting an empty length (al=0) is an edit that arrived and lost text: lost.
    if [ "$c" = lost ] && [ -z "$al" ] && [ "$nk" = 0 ]; then c=nodelivery; fi
    hr="$(header_room_text "$last_frame")"
    c="$(g_room_line_class "$c" "$hr" "$room")"
    case "$c" in
      ok) r_ok=$((r_ok + 1))
        case "$c_frame" in ok) ;; *) r_framelag=$((r_framelag + 1)); say "R $1 $i the frame lagged the app: frame read $c_frame, the app's composer held $al characters" ;; esac ;;
      wrongroom) r_room=$((r_room + 1)); say "R $1 $i wrong room: ${hr:-none}, the run room is $room (the app's composer held ${al:-?} characters, the frame counts ${cn:-?})" ;;
      truncated) r_tr=$((r_tr + 1)); say "R $1 $i truncated: the app's composer held ${al:-?} characters, the frame counts ${cn:-?}" ;;
      lost) r_lost=$((r_lost + 1)); say "R $1 $i lost_focused: the field was focused when the burst was typed (focus try $fc), the app's composer received nothing since typing started (wtype rc=$wrc)" ;;
      nodelivery) r_nodelivery=$((r_nodelivery + 1)); say "R $1 $i nodelivery: no key event reached the app since typing started (wtype rc=$wrc, focus try $fc, the app trace shows zero key lines) — the burst died in the stand's delivery before the app process, the line is not judged against the product" ;;
      *) r_other=$((r_other + 1)) ;;
    esac
    note="typed line read as: $c, the app counts ${al:-none} characters (the frame counts ${cn:-?}), wtype rc=$wrc (pause before typing $2 s; the composer was focused at typing, focus try $fc)"
    [ "$c" = lost ] && note="$note; lost_focused: the app's composer received nothing since typing started, no retry"
    [ "$c" = nodelivery ] && note="$note; nodelivery: the app's trace shows no key event since typing started — the stand's delivery, not judged against the product"
    [ "$c" = ok ] && [ "$c_frame" != ok ] && note="$note; the frame lagged the app: frame read $c_frame, the app's composer held $al characters"
    [ "$c" = wrongroom ] && note="$note; the header shows ${hr:-none}, not the run room $room"
    [ "$fc" -gt 0 ] && note="$note; the click took focus on try $fc ($fc extra click(s) before typing)"
    steps_row "$table" "r_$1_$(printf %02d "$i")" "$([ "$c" = ok ] && echo OK || echo FAIL)" "$last_frame" "$note"
    with_b wl_input key Return
  done
  rline="REPEAT: n=$rn ok=$r_ok truncated=$r_tr"
  [ "$r_lost" -gt 0 ] && rline="$rline lost_focused=$r_lost"
  [ "$r_nodelivery" -gt 0 ] && rline="$rline nodelivery=$r_nodelivery"
  [ "$r_other" -gt 0 ] && rline="$rline other=$r_other"
  [ "$r_typefail" -gt 0 ] && rline="$rline wtype_fail=$r_typefail"
  [ "$r_room" -gt 0 ] && rline="$rline wrongroom=$r_room"
  [ "$r_nofocus" -gt 0 ] && rline="$rline nofocus=$r_nofocus"
  [ "$r_refocus" -gt 0 ] && rline="$rline refocus=$r_refocus"
  [ "$r_framelag" -gt 0 ] && rline="$rline framelag=$r_framelag"
}
# purpose: Record one repeat set's table row and turn a missed line into a red gate: before, an
#   ok=0/20 set only noted FAIL rows while SCENARIO stayed OK. The first missed set names the step
#   (repeat | repeat_pause), later ones keep the first. A single nodelivery line (the stand's
#   delivery lost the burst before the app, the app's trace proves it) does not color the set:
#   the line is not judged against the product. Two or more do — a compositor losing whole lines
#   repeatedly is a broken stand, not a green run. input: $1 row name, $2 pause s.
#   output: none. globals: r_ok, r_nodelivery, rline, gate_red, table.
r_finish_row() {
  local v ok
  ok=$(( ${r_ok:-0} + ${r_nodelivery:-0} ))
  [ "${r_nodelivery:-0}" -gt 1 ] && ok=${r_ok:-0}
  v="$(g_repeat_verdict "$ok" "${WL_R_N:-20}")"
  steps_row "$table" "$1" "$([ "${v%%:*}" = GREEN ] && echo OK || echo FAIL)" "" "$rline pause=$2s $v"
  case "$v" in GREEN*) ;; *) [ -n "$gate_red" ] || gate_red="$1" ;; esac
}
# The click-to-burst gap needs a floor: typed with no pause after the click the whole line was
# lost under load (runs of 29–30.11: 18/20 at pause 0, 19/20 at 0.1 s; 20/20 at 0.2 s — a person
# cannot type sooner than ~0.2 s after clicking), so the gate types after 0.3 s, just above the
# measured 0.2 s threshold. WL_R_PAUSE overrides.
rp="${WL_R_PAUSE:-0.3}"
r_set p0 "$rp"
say "$rline"; r_finish_row repeat "$rp"
printf '%s\n' "$rline"
if [ -n "${WL_R_PAUSE2-2}" ] && [ "${WL_R_PAUSE2-2}" != "$rp" ]; then
  r_set p2 "${WL_R_PAUSE2-2}"
  say "$rline (pause ${WL_R_PAUSE2-2}s)"; r_finish_row repeat_pause "${WL_R_PAUSE2-2}"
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
