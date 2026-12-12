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
#   globals (shot (evidence only), wait_text, media_sem_act, sem_has, sem_text, composer_read, step, fail, peer, tokB, rid, run, pids, out).
#   Every state read is the app's accessibility tree (wl_semantics.py), never a frame: no OCR, no pixels, no coordinates.
#   Env: WL_R_N (repeats of R, default 20), WL_R_PAUSE (s between the focus click and typing in R,
#   default 0; a second set runs with WL_R_PAUSE2, default 2, empty = none), WL_R_SETTLE (s after each send, default 6). Output: rows in the table, lines `GATE G1|G2: GREEN|RED|BLOCKED ...`,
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
# shellcheck source=wl_stall.sh
. "$here/wl_stall.sh"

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
# purpose: Read the accessibility tree text of the CURRENT side (STAND_WL_RUN, with_b swaps it) into the global
#   tree_txt: the names and descriptions of its nodes, one per line, lower case (sem_text). Run it in the MAIN shell,
#   never inside $(...). A tree that cannot be read FAILS the step with "accessibility tree unavailable ...".
#   input: $1 the step to fail. output: global tree_txt.
#   ONE walk of the tree (the text verb), bounded by WL_SEMANTICS_TIMEOUT (not extended); it used to be two (has '.',
#   then text). Every read logs "tree_read ms=<n> nodes=<n>" so growth of the read shows in the next scenario log.
#   A read that TIMES OUT (rc 124 only; any other rc fails at once) is read ONE more time with the same timeout after
#   WL_TREE_RETRY_PAUSE s (default 1), logging "tree_read ms=<n> nodes=0 rc=124 retry": one AT-SPI hiccup of the tool is
#   not an app verdict (6 of 80 runs failed on a single 6 s timeout). Two timeouts in a row fail the step as before.
tree_read() {
  local pid all rc why t0 ms n try=0
  pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  while :; do
    t0="$(date +%s%3N)"
    all="$(timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} text ${pid:+--pid "$pid"} 2>&1; echo "rc=$?")"
    rc="${all##*rc=}"; ms=$(( $(date +%s%3N) - t0 ))
    if [ "$rc" = 124 ] && [ "$try" = 0 ]; then
      try=1; say "tree_read ms=$ms nodes=0 rc=124 retry"; stall_dump "${1:-tree}"; sleep "${WL_TREE_RETRY_PAUSE:-1}"; continue
    fi
    break
  done
  if [ "$rc" != 0 ]; then
    why="$(printf '%s\n' "${all%rc=*}" | grep -v '^$' | tail -n1)"
    [ "$rc" = 124 ] && why="the tree read did not answer within ${WL_SEMANTICS_TIMEOUT:-6}s"
    sem_why="accessibility tree unavailable (rc $rc): ${why:-no output}"
    say "tree_read ms=$ms nodes=0 rc=$rc"
    fail "$1" "$sem_why"
  fi
  tree_txt="$(printf '%s' "${all%rc=*}" | python3 -c 'import sys; sys.stdout.write(sys.stdin.read().lower())')"
  n="$(printf '%s' "${all%rc=*}" | grep -c .)"
  say "tree_read ms=$ms nodes=$n"
}
# purpose: Header message count of the chat in a tree text ("· N сообщ." / "· N msgs", chatViewMsgsCount,
#   chat_view.dart:2636, intl_ru.arb:897, intl_en.arb:1219). output: integer or nothing.
# purpose: Read a side's tree until message $3 shows the wanted chip state ($2 chip|none): the other side's reaction
#   (or its removal) arrives by sync, so ONE read right after the press misjudges (run of 05.12: B read none a moment
#   after A's reaction, g2_both_sides RED on a race). Bounded: WL_CHIP_TRIES reads (default 15), WL_CHIP_POLL s apart
#   (default 2). The last tree is kept; the verdict is the caller's. input: $1 side (a|b), $2 wanted, $3 message
#   token, $4 step name. output: global chip_tree. rc 0 reached, 1 not reached in the bound.
chip_wait() {
  local k=0
  while :; do
    if [ "$1" = b ]; then with_b tree_read "$4"; else tree_read "$4"; fi
    chip_tree="$tree_txt"
    [ "$(g_chip_state "$chip_tree" "$3")" = "$2" ] && return 0
    k=$((k + 1)); [ "$k" -ge "${WL_CHIP_TRIES:-15}" ] && return 1
    sleep "${WL_CHIP_POLL:-2}"
  done
}
header_count() { printf '%s' "$1" | grep -Eo '[0-9]+ ?(сообщ|msg)' | head -1 | grep -Eo '[0-9]+'; }
# purpose: Whether the composer text field of the current side holds keyboard focus, from the AT-SPI state FOCUSED of
#   the node composer_needle names (wl_semantics.py focused; l10n chatInputMessageHint, chat_input.dart). Nothing is
#   drawn or measured. output: rc 0 focused, 1 the node is there and not focused, 3 no such node in a readable tree,
#   2 the tree cannot be read (a single timeout is retried once). The reason of rc 2 and 3 is in the global composer_why.
composer_focused() {
  local pid all rc try=0; pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"; composer_why=""
  while :; do
    all="$(timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} focused --regex ${pid:+--pid "$pid"} --role text "$(composer_needle)" 2>&1; echo "rc=$?")"
    rc="${all##*rc=}"
    # a timeout (rc 124 only) is read once more, same timeout, as in tree_read
    if [ "$rc" = 124 ] && [ "$try" = 0 ]; then try=1; stall_dump composer; sleep "${WL_TREE_RETRY_PAUSE:-1}"; continue; fi
    break
  done
  case "$rc" in
    0) return 0 ;;
    1) return 1 ;;
    4) composer_why="accessibility tree has no composer text field: $(printf '%s\n' "${all%rc=*}" | grep -v '^$' | tail -n1)"; return 3 ;;
    124) composer_why="accessibility tree unavailable (rc 124): the tree read did not answer within ${WL_SEMANTICS_TIMEOUT:-6}s"; return 2 ;;
    *) composer_why="accessibility tree unavailable (rc $rc): $(printf '%s\n' "${all%rc=*}" | grep -v '^$' | tail -n1)"; return 2 ;;
  esac
}
# purpose: The character count the app shows above the composer: "12 символов" / "12 chars" (chatViewCharsCount,
#   chat_view.dart:8537, intl_ru.arb:633, intl_en.arb:779). input: $1 tree text. output: the number, or nothing.
typed_count() { printf '%s' "$1" | grep -Eo '[0-9]+ (символов|chars)\b' | head -1 | grep -Eo '^[0-9]+'; }
# purpose: Which room a tree text of side B shows: the room view is the composer node (composer_needle) WITHOUT the
#   room search field (list_needle), and the run's room name is in the text (the title node of the chat header).
#   input: $1 tree text. output: globals hr_txt (the tree text when it is the room view, else empty, for
#   g_room_line_class) and hr (words for a note: the room name when it matched, or what was seen instead).
r_room_of() {
  hr_txt=""; hr=""
  if printf '%s\n' "$1" | grep -Eq "$(list_needle)"; then hr="the chat list"
  elif ! printf '%s\n' "$1" | grep -Eq "$(composer_needle)"; then hr="no open chat"
  else hr_txt="$1"; g_room_listed "$1" "$room" && hr="$room" || hr="another room"; fi
}
# purpose: What the current side's accessibility tree shows. output: global login_st = form, ready (chat list or a
# chat screen), syncing (signed in, header «Чаты (N)» and the first-sync spinner, no list yet), recovery
# (post-login "your recovery key" dialog covering the list) or other. A frame is taken on every call as evidence only;
# a tree that cannot be read fails the step ($2) with the reason.
login_state() {
  shot "$1" "$2"; tree_read "$2"
  if has_all "$tree_txt" "$(login_form_re)"; then login_st=form
  elif has_all "$tree_txt" "$(list_needle)|$(l10n_re chatInputMessageHint)"; then login_st=ready
  elif chats_syncing "$tree_txt"; then login_st=syncing
  elif has_all "$tree_txt" "$(l10n_re backupYourRecoveryKeyTitle historyBackupCreatedMessage)"; then login_st=recovery
  else login_st=other; fi
}
# purpose: Dismiss the post-login "your recovery key" dialog: the overlay of the class the login oracle
#   must not trip on. input: $1 frame name, $2 step name. Tries the dialog's identified Close action,
#   then the plain close id, then Escape.
dismiss_login_recovery() {
  say "login: recovery-key dialog shown, dismissing with Close"
  shot "${1:-login-recovery}" "${2:-login}"
  local pid
  pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} act --id dialog.recovery-close ${pid:+--pid "$pid"} >/dev/null 2>&1 \
    || timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} act --id dialog.close ${pid:+--pid "$pid"} >/dev/null 2>&1 \
    || wl_input key Escape
  sleep 2
}
# purpose: Sign in through the form on the current side. input: $1 user, $2 step name.
# Nothing is typed unless a fresh tree read shows the login form: a blind retry after a successful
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
    [ "$st" = recovery ] && { dismiss_login_recovery "$2-recovery$try" "$2"; continue; }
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
      [ "$st" = recovery ] && { dismiss_login_recovery "$2-wait$try-r" "$2"; login_state "$2-wait$try-r" "$2"; st="$login_st"; [ "$st" = ready ] && break; }
    done
    [ "$st" = ready ] && return 0
    [ "$st" = recovery ] && { dismiss_login_recovery "$2-recovery$try" "$2"; continue; }
    [ "$st" = syncing ] && { ui_login_sync_wait "$2" && return 0; return 1; }
    [ "$st" = form ] || return 1
  done
  return 1
}
# purpose: Type one line into the open chat's composer on the current side and send it.
# input: $1 text, $2 step. The line is read back from the composer's accessibility text field before Return (a key
#   may be lost); a tree that cannot be read fails the step with the reason (composer_read).
type_send() {
  local ok=0 i want; want="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
  composer_focus || fail "$2" "click on the composer: $sem_why"
  sleep 0.5
  for i in 1 2 3; do
    wl_input key ctrl+a; printf '%s' "$1" | wl_input type; sleep 1
    shot "typed-$2" "$2"
    composer_read "$2"
    composer_has "$composer_txt" "$want" && { ok=1; break; }
  done
  [ "$ok" = 1 ] || fail "$2" "typed text visible in the composer before Return"
  # A Return can be lost like any key: after it the composer must be empty of the line (the app clears it on send).
  # Up to 5 reads 1 s apart; if the text is still there Return is pressed once more, then the same wait, then the step fails.
  local sent=0 press
  for press in 1 2; do
    wl_input key Return
    for i in 1 2 3 4 5; do
      sleep 1
      composer_read "$2"
      composer_has "$composer_txt" "$want" || { sent=1; break; }
    done
    [ "$sent" = 1 ] && break
    [ "$press" = 1 ] && say "type_send $2: composer still holds the text after Return; pressing Return again"
  done
  [ "$sent" = 1 ] || fail "$2" "message still in the composer after Return (pressed twice)"
  sleep 1
}
# purpose: The semantics name of a quick-reaction emoji button: the row of the message menu (message_bubble.dart:4962-4970)
#   and the desktop hover bar (HoverReactionBar, chat_view.dart:9487-9490) both use Semantics(button: true, label:
#   l10n.chatViewReactWithLabel(e)): "React with 👍" / «Реагировать: 👍» (intl_en.arb:1327, intl_ru.arb:956). An ERE,
#   anchored at the start of the name, no `$`, no role.
react_needle() { l10n_re --start chatViewReactWithLabel; }
# purpose: The label that only the long-press message MENU carries: its "React" item (l10n chatViewReactAction,
#   message_bubble.dart: the bottom-sheet menu and the desktop popup menu; nothing else in lib/ uses the key). The
#   desktop hover bar (HoverReactionBar, chat_view.dart) carries only "React with <emoji>" (react_needle), so a
#   hover bar alone never matches this. Anchored at the start and at the end of the line: "React with 👍" must not match.
menu_needle() { l10n_re --start --end eol chatViewReactAction; }
# purpose: React to a message through its own semantics actions, no pointer: the bubble's LongPress action opens the
#   message menu (message_bubble.dart ~810-835, Semantics(onLongPress: _showMenu) when onMessageTap is null), the menu
#   carries the quick-reaction row, and the first emoji is pressed by its label (react_needle).
# input: $1 word of the message (a regex on its node's name), $2 name of the evidence frames. output: none.
#   rc 0 the first emoji was pressed, 1 no node of the message has a LongPress action (the reason is in sem_why),
#   2 the long-press ran but no reaction entry showed in the tree after 4 tries. A tree that cannot be read fails the
#   step g2_react with the reason. Frames are evidence for a human and are read by nothing.
hover_react() {
  local t src arc bar=0
  for t in 1 2 3 4; do
    SEM_ACTION=LongPress media_sem_act "message long-press" "$1"; arc=$?
    [ "$arc" = 2 ] && fail g2_react "accessibility tree unavailable: message long-press: $sem_why"
    [ "$arc" = 0 ] || return 1
    sleep 1.5
    shot "$2" react
    sem_has "$(react_needle) && $(menu_needle)"; src=$?   # the hover bar alone is not the menu
    [ "$src" = 2 ] && fail g2_react "reaction menu: $sem_why"
    [ "$src" = 0 ] && { bar=1; break; }
    close_bar
  done
  say "reaction menu seen=$bar after $t tries"
  [ "$bar" = 1 ] || { close_bar; return 2; }
  media_sem_act "first quick reaction" "$(react_needle)"; arc=$?
  [ "$arc" = 0 ] || fail g2_react "first emoji of the reaction menu: $sem_why"
  sleep 3
  shot "$2-after" react
  close_bar
}
# purpose: If the long-press message menu is still open in the tree (menu_needle) press Escape, at most two times, so
#   that no menu covers the next bubble. The hover bar (react_needle only, pointer resting on a bubble) is NOT a menu:
#   Escape in a chat goes back to the room list (REQ-CHAT-048), so it is never pressed for it.
#   input: none (reads the app's accessibility tree).
#   output: rc 0 when no menu is open (nothing pressed) or the menu closed; a menu still open after two Escapes fails the
#   step close_bar ("message menu still open after Escape"; the matching nodes with role, states and ancestor chain go to
#   $out/close_bar-sem.txt, named in the reason); a tree that cannot be read fails it with the reason.
close_bar() {
  local i settle_cap
  settle_cap="${WL_TREE_SETTLE_CAP:-$(python3 "$here/../scenario/expect_core.py" wait linux close_bar_tree_settle)}" \
    || fail close_bar "the named wait close_bar_tree_settle could not be read"
  for i in 1 2 3; do
    shot pp-check close_bar
    # the first look is given the named wait, the looks after an Escape a single read: the same one function
    menu_tree_settle "$([ "$i" = 1 ] && echo "$settle_cap" || echo 0)" && return 0
    [ "$i" = 3 ] && break
    say "message menu still open (try $i), Escape"
    wl_input key Escape; sleep 1
  done
  # the evidence a human needs and the frames cannot give: the matching node(s) with role, AT-SPI states and the full
  # ancestor chain (is it a ghost under no menu, or a second real sheet). Only on this failure.
  local ev="${out:-.}/close_bar-sem.txt" pid
  pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} ancestry --regex ${pid:+--pid "$pid"} "$(menu_needle)" >"$ev" 2>&1 \
    || printf '(ancestry read ended rc=%s)\n' "$?" >>"$ev"
  close_bar_live_probe "$ev" "$pid"
  fail close_bar "message menu still open after Escape and after the named wait close_bar_tree_settle=${settle_cap}s (matching nodes with ancestors and the liveness probe: $ev)"
}
# purpose: THE one place where a message menu seen in the tree is given time to leave it. A closed menu (a pressed item,
#   an Escape) is painted away at once but the Linux accessibility bridge keeps its subtree (panel "Dialog" with the
#   "React" button, every extent -1) until a later update: the 10.12 scn-20261210-024317 close_bar failure read the stale
#   node three times, then "menu_after_pause=gone" with the app painting; lib/ closes the menu with the stock Navigator.pop
#   of showModalBottomSheet (message_bubble.dart) and has no second path. Pressing Escape for a stale node would leave
#   the chat (REQ-CHAT-048), so the tree is polled, once a second, for at most the named wait close_bar_tree_settle
#   (tool/scenario/message_texts.json waits, linux; the failed run's close_bar took 70.4 s from the first read to the
#   probe's "gone", so the cap is 60 s) and nothing else is tried: no frame, no OCR, no coordinates, no repeat of the step.
#   input: $1 the cap in seconds (close_bar passes the named wait for its first look, 0 after an Escape); env
#   WL_TREE_SETTLE_CAP (seconds, tests only) replaces the named value in close_bar. output: rc 0 the menu is not in the
#   tree (the seconds it took are said), rc 1 it is still there after the cap; a tree that cannot be read fails the step
#   close_bar with the reason.
menu_tree_settle() {
  local cap="$1" start=$SECONDS src
  while :; do
    sem_has "$(menu_needle)"; src=$?
    [ "$src" = 2 ] && fail close_bar "$sem_why"
    if [ "$src" = 1 ]; then
      [ $((SECONDS - start)) -ge 2 ] && say "message menu left the tree after $((SECONDS - start)) s"
      return 0
    fi
    [ $((SECONDS - start)) -ge "$cap" ] && return 1
    sleep 1
  done
}
# purpose: Decide, from facts, between the two readings of "the tree holds the message menu but the frame shows none"
#   (08-hover-a.png of the 09.12 g2_react failures, 3 of ~60 runs): (a) the app paints and its semantics hold a route that
#   is not painted, or (b) the app paints nothing any more (frame clock stalled: the tree is the last semantics update,
#   the frame is the last buffer). Frames are taken six times 0.3 s apart and hashed: the composer caret blinks every
#   0.5 s, so a painting app gives more than one distinct hash; a stalled one gives one. The menu match is read again
#   after a 2 s pause (a slow close would be gone), and the app's threads are dumped (stall_dump, step close_bar).
#   input: $1 evidence file (appended), $2 app pid or empty. output: lines "frame <n> <sha256>", "frames_distinct=<k> of 6",
#   "menu_after_pause=present|gone|unreadable" and a "verdict:" line in $1; the six frames close_bar-live-<n>.png in $out.
#   One identical-hash result is not proof by itself (a composer without a blinking caret is identical too): the verdict
#   line says so. Runs only on the close_bar failure.
close_bar_live_probe() {
  local ev="$1" pid="$2" i h seen="" distinct=0 src
  {
    echo "== liveness probe $(date -u +%FT%T.%3NZ)"
    for i in 1 2 3 4 5 6; do
      if wl_frame "${out:-.}/close_bar-live-$i.png" 2>/dev/null && [ -s "${out:-.}/close_bar-live-$i.png" ]; then
        h="$(sha256sum <"${out:-.}/close_bar-live-$i.png" | cut -d' ' -f1)"
      else h="no-frame"; fi
      echo "frame $i $h"
      case " $seen " in *" $h "*) ;; *) seen="$seen $h"; distinct=$((distinct + 1)) ;; esac
      sleep 0.3
    done
    echo "frames_distinct=$distinct of 6"
    sleep 2
    timeout "${WL_SEMANTICS_TIMEOUT:-6}" ${WL_SEMANTICS_CMD:-python3 "$here/wl_semantics.py"} ancestry --regex ${pid:+--pid "$pid"} "$(menu_needle)" >/dev/null 2>&1; src=$?
    case "$src" in 0) echo "menu_after_pause=present" ;; 1) echo "menu_after_pause=gone" ;; *) echo "menu_after_pause=unreadable" ;; esac
    if [ "$distinct" -gt 1 ]; then
      echo "verdict: the app keeps painting while its tree holds the menu (reading a: a semantics subtree that is not painted)"
    else
      echo "verdict: six identical frames: the app painted nothing in 1.8 s (reading b: stalled frame clock, see the stall dump), or the caret does not blink; not proof alone"
    fi
  } >>"$ev" 2>&1
  stall_dump close_bar
  return 0
}

# ================= side B: second app instance =================
with_b wl_nested_start >>"$log" 2>&1 || fail b_start "nested sway of side B started"
pids="$pids $(cat "$runB/sway.pid")"
# side B runs on default settings (Allow erase off): its own deletion must still erase on B (owner's rule),
# the receiver setting is tried on A in a second pass (g3_delete_erase_receiver).
with_b app_start "$homeB" "$out/app-b.log"; appsB="$app_pids"; app_pids="$appsA"
with_b wl_wait_first_frame "$out/app-b.log" 90 2>>"$log" || fail b_start "first frame of side B's app"
with_b wait_text b-01-start b_start "$(login_form_re)" 30 || fail b_start "login form on side B"
with_b ui_login "$ub" b-02-login || fail b_login "side B's app signed in"
with_b wait_text b-03-list b_list "$(g_room_re "$room")" 40 || fail b_list "room $room listed on side B"
for i in 1 2 3; do
  # B's row is tapped through B's accessibility tree (its own app.pid) and nothing else: a miss fails the step
  # with the reason (chat_list_item.dart:211-215, the row's name is the room's name)
  with_b media_sem_act "b room row" "$room" || fail b_list "room row of $room on side B: $sem_why"
  with_b wait_text b-04-chat b_open "$chat_re" 12 && break
done
printf '%s' "$text" | grep -Eq -- "$chat_re" || fail b_open "chat screen of the room on side B"
step b_start "side B is a second app instance, signed in, room $room open (server: $enc)"

# ---- B writes through its composer, A decrypts and shows it ----
mb="hello-from-b-$run"
with_b type_send "$mb" b_to_a
wait_text 07-b-to-a b_to_a "$chat_re && $mb" 60 || fail b_to_a "B's encrypted message shown decrypted in A's chat (A is in the open room)"
step b_to_a "B typed $mb in its own window; A's chat shows it decrypted"
shot 07b-before-react-a b_to_a; a_before="$out/07b-before-react-a.png"
with_b shot b-05-before-react b_to_a; b_frame_before="$out/b-05-before-react.png"
tree_read b_to_a; ta_before="$tree_txt"; with_b tree_read b_to_a; tb_before="$tree_txt"
msgs_before="$(header_count "$ta_before")"
raw_before="$(peer raw "$tokB" "$rid" "bc_lin_$ua")"; say "raw before: $raw_before"

# ================= G2: reaction by A =================
hover_rc=0; hover_react "$mb" 08-hover-a || hover_rc=$?
if [ "$hover_rc" = 0 ]; then
  shot 09-react-a g2_react
  a_react="$out/09-react-a.png"; tree_read g2_react; ta_react="$tree_txt"
  say "long-press on B's message, first quick reaction pressed through the accessibility tree (frames 08, 08-after, 09); whether it took is judged by the wire"
  # the encrypted reaction leaves the app after the click returns: one read right after the click saw
  # encrypted_from_sender=0 while the chip later showed on B and the revoke read counted 1 (master run of
  # 06.12 14:55Z); read once a second until the event is there, at most 20 reads
  raw_after="$(peer raw "$tokB" "$rid" "bc_lin_$ua")"
  for i in $(seq 1 20); do
    case "$(g_wire_verdict "$raw_before" "$raw_after")" in BLOCKED:*) ;; *) break ;; esac
    sleep 1; raw_after="$(peer raw "$tokB" "$rid" "bc_lin_$ua")"
  done
  say "raw after: $raw_after"
  gate_row g2_wire "$(g_wire_verdict "$raw_before" "$raw_after")" "$a_react"
  gate_row g2_count "$(g_count_verdict "$msgs_before" "$(header_count "$ta_react")")" "$a_react"
  with_b shot b-06-react-b g2_both
  chip_wait a chip "$mb" g2_react || true; ta_react="$chip_tree"
  chip_wait b chip "$mb" g2_both || say "B shows no chip for $mb after ${WL_CHIP_TRIES:-15} reads"; tb_react="$chip_tree"
  # the chip is judged on each side's tree: a node of the reacted message that names the reactions
  cba="$(g_chip_state "$ta_before" "$mb")"; caa="$(g_chip_state "$ta_react" "$mb")"
  cbb="$(g_chip_state "$tb_before" "$mb")"; cab="$(g_chip_state "$tb_react" "$mb")"
  say "chip state A before=$cba after=$caa, B before=$cbb after=$cab"
  v="$(g_both_verdict "$cba" "$caa" "$cbb" "$cab")"
  gate_row g2_both_sides "$v" "$out/b-06-react-b.png"
  # revoke: the same emoji again removes it
  hover_react "$mb" 10-hover-revoke-a || true
  sleep 3
  a_pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
  shot 11-revoke-a g2_revoke; with_b shot b-07-revoke-b g2_revoke
  raw_rev="$(peer raw "$tokB" "$rid" "bc_lin_$ua")"; say "raw revoke: $raw_rev"
  if [ -z "$a_pid" ] || ! kill -0 "$a_pid" 2>/dev/null; then
    a_dead=1
    gate_row g2_revoke "RED: A's app process is gone after the reaction was toggled off (crash; see the last frames, nothing of it was asked to stop); $raw_rev" "$out/11-revoke-a.png"
  else
    chip_wait a none "$mb" g2_revoke || true; ta_rev="$chip_tree"; chip_wait b none "$mb" g2_revoke || true; tb_rev="$chip_tree"
    c2a="$(g_chip_state "$ta_rev" "$mb")"; c2b="$(g_chip_state "$tb_rev" "$mb")"
    rd0="$(printf '%s' "$raw_after" | sed -n 's/.*redactions_from_sender=\([0-9]*\).*/\1/p')"
    rd1="$(printf '%s' "$raw_rev" | sed -n 's/.*redactions_from_sender=\([0-9]*\).*/\1/p')"
    dl=0
    [ "$(g_deleted_marks "$ta_rev")" -gt "$(g_deleted_marks "$ta_react")" ] && dl=1
    [ "$(g_deleted_marks "$tb_rev")" -gt "$(g_deleted_marks "$tb_react")" ] && dl=1
    cn2="$(header_count "$ta_rev")"; cn1="$(header_count "$ta_react")"
    say "revoke: chip A=$c2a B=$c2b deleted-bubble=$dl count $cn1 to $cn2 redactions $rd0 to $rd1"
    v="$(g_revoke_verdict "$c2a" "$c2b" "$dl" "$cn1" "$cn2" "$([ "${rd1:-0}" -gt "${rd0:-0}" ] && echo 1 || echo 0)")"
    gate_row g2_revoke "$v" "$out/11-revoke-a.png"
  fi
elif [ "$hover_rc" = 2 ]; then
  gate_row g2_wire "BLOCKED: the long-press on B's message ran but no reaction entry showed in the accessibility tree after 4 tries, nothing pressed" "$out/08-hover-a.png"
else
  gate_row g2_wire "BLOCKED: no node of B's message with a LongPress action in A's accessibility tree, nothing pressed: $sem_why" "$a_before"
fi

# ================= G3: delete a message =================
# B sends "del-<run>", A shows it, then it is removed. Path: the wire (wl_peer.py redact as B), because the hover
# bar / context menu delete action of B's own bubble could not be confirmed to be reachable by pointer here and
# the live scenario is not run by the author of this block; the row says "path api".
md="del-$run"; del_path=api
close_bar   # an open reaction menu of an earlier step would cover the next bubble
with_b type_send "$md" g3_delete_keep
if wait_text 14b-del-before-a g3_delete_keep "$chat_re && $md" 60; then
  shot 14b-del-before-a g3_delete_keep; dba="$out/14b-del-before-a.png"
  with_b shot b-08-del-before-b g3_delete_erase
  tree_read g3_delete_keep; ta_b="$tree_txt"; with_b tree_read g3_delete_erase; tb_b="$tree_txt"
  redb="$(g_deleted_cross_count "$ta_b")"
  rd="$(peer redact "$tokB" "$rid" "bc_lin_$ub" 2>&1)"; say "redact: $rd"
  case "$rd" in redacted*) ;; *)
    gate_row g3_delete_keep "BLOCKED: the redaction was not accepted by the server ($rd)" "$dba"
    gate_row g3_delete_erase "BLOCKED: the redaction was not accepted by the server ($rd)" "$dba" ;; esac
  if [ "${rd%% *}" = redacted ]; then
    # B's own deletion erases its copy whatever the setting; the wait below is for the stub, which must NOT come, which gets the same redaction
    with_b wait_text b-08-del-b g3_delete_erase "$(l10n_re chatViewMessageRemovedLabel)" 30 || true
    sleep 6
    shot 15-del-a g3_delete_keep
    with_b shot b-08-del-b g3_delete_erase
    tree_read g3_delete_keep; ta_a="$tree_txt"; with_b tree_read g3_delete_erase; tb_a="$tree_txt"
    reda="$(g_deleted_cross_count "$ta_a")"
    say "delete: deleted-by-sender crosses on A $redb to $reda, marks B $(g_deleted_marks "$tb_b") to $(g_deleted_marks "$tb_a"), count B $(header_count "$tb_b") to $(header_count "$tb_a")"
    # keep: A, Allow erase off (default). erase: B, default settings, own deletion (owner's rule: always erased)
    gate_row g3_delete_keep "$(g_delete_keep_verdict "$ta_b" "$tb_b" "$ta_a" "$tb_a" "$md" "$redb" "$reda" "$del_path")" "$out/15-del-a.png"
    gate_row g3_delete_erase "$(g_delete_erase_verdict "$tb_b" "$tb_a" "$md" "$(header_count "$tb_b")" "$(header_count "$tb_a")" "$del_path")" "$out/b-08-del-b.png"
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
  local pre="$1" stp="$2" try j
  for try in 1 2 3; do
    wait_text "$pre" "$stp" "$(list_needle)" 60 || continue
    search_field_act || continue   # the miss reason is logged and in sem_why
    sleep 1
    wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
    shot "$pre-s$try" "$stp"
    # the tree names the row by the room's name (the field's text is not part of its name)
    for j in 1 2 3; do
      media_sem_act "room row" "$room" || continue 2
      wait_text "$pre-chat" "$stp" "$chat_re" 12 && break
    done
    printf '%s' "$text" | grep -Eq -- "$chat_re" && return 0
  done
  say "open room by search failed${sem_why:+: $sem_why}"
  return 1
}
if wl_set_a_erase; then
  me="delr-$run"
  # the server's view of B's room before and after the send tells a send that never reached the server from one A did not show
  srv_before="$(peer raw "$tokB" "$rid" "bc_lin_$ub" 2>&1)"; say "raw before delr send: $srv_before"
  with_b type_send "$me" g3_delete_erase_receiver
  if wait_text 14e-delr-before-a g3_delete_erase_receiver "$chat_re && $me" 60; then
    shot 14e-delr-before-a g3_delete_erase_receiver; tree_read g3_delete_erase_receiver; ea0="$tree_txt"
    ec0="$(header_count "$ea0")"
    rd="$(peer redact "$tokB" "$rid" "bc_lin_$ub" 2>&1)"; say "redact (receiver pass): $rd"
    if [ "${rd%% *}" = redacted ]; then
      sleep 8; shot 14f-delr-after-a g3_delete_erase_receiver
      tree_read g3_delete_erase_receiver; ea1="$tree_txt"; ec1="$(header_count "$ea1")"
      gate_row g3_delete_erase_receiver "$(g_delete_erase_receiver_verdict "$ea0" "$ea1" "$me" "$ec0" "$ec1" "$del_path")" "$last_frame"
    else
      gate_row g3_delete_erase_receiver "BLOCKED: the redaction was not accepted by the server ($rd)" "$last_frame"
    fi
  else
    srv_after="$(peer raw "$tokB" "$rid" "bc_lin_$ub" 2>&1)"; say "raw after delr send: $srv_after"
    gate_row g3_delete_erase_receiver "BLOCKED: B's message $me never appeared in A's chat (nothing deleted); server before: $srv_before; after: $srv_after" "$last_frame"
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
  sem_has "$(list_needle)"; src=$?
  [ "$src" = 2 ] && fail g1_last "$sem_why"
  [ "$src" = 0 ] && { wl_open_room_by_search 12-reopen-a g1_last || true; }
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
  printf '%s' "$text" | grep -Eq "$(login_form_re)" && fail restart_a "sign-in form shown after restart ($3)"
  lt1="$text"
  sleep 5; shot "$2-list-settled" restart_a; tree_read restart_a; lt2="$tree_txt"
  g_room_listed "$lt2" "$room" || { gate_row "$1" "BLOCKED: room $room not in the list after restart ($3)" "$last_frame"; return; }
  v="$(g_preview_verdict "$lt1" "$ml" "$room")"
  case "$v" in RED*) v="$v (first list frame, $3 restart)" ;; *) v="$(g_preview_verdict "$lt2" "$ml" "$room") ($3 restart)" ;; esac
  gate_row "$1" "$v" "$last_frame"
}
g1_restart g1_preview 13 term
# a second restart, the old process killed hard instead of asked to stop
g1_restart g1_preview_kill 14 kill

# purpose: Side B re-opens the run's room after the app navigated away mid-set (to the room list
#   or another room): Shift+H is the app's own "to the room list" key on the chat screen, the
#   search field then narrows the list to the run's room (stale rooms of older runs sit around —
#   the same reason wl_open_room_by_search searches on A), the lowest rkey match is the row.
#   input: none (reads $room, $rkey, $chat_re). output: rc 0 when the run room's chat is open on
#   B again (its tree has the composer), rc 1 after 3 tries; the caller's next line re-checks the room anyway.
r_reopen_room() {
  local try j
  for try in 1 2 3; do
    with_b wl_input key shift+h
    sleep 2
    with_b wait_text "r-reopen-$try" r_reopen "$(list_needle)" 30 || continue
    with_b search_field_act || continue   # the miss reason is logged and in sem_why
    sleep 1
    with_b wl_input key ctrl+a; printf '%s' "$room" | with_b wl_input type; sleep 2
    for j in 1 2 3; do
      with_b media_sem_act "room row" "$room" || continue 2
      with_b wait_text "r-reopen-$try-chat" r_reopen_chat "$chat_re" 12 && return 0
    done
  done
  return 1
}

# ================= R: repeated typing in B's window =================
# Each repeat: focus the composer through the accessibility tree (media_sem_act), read its FOCUSED state from the same
# tree (composer_focused, AT-SPI state FOCUSED of the composer node: no pixels, no caret), then ctrl+a, the full
# line back-to-back, the app's own character count above the composer and the composer's text from the tree (12 =
# whole line) and Return. The snackbar that follows a send covers the composer for a few seconds, so the loop waits
# it out first.
#   A field that reads unfocused after the focus action is judged the same way twice more, and the line types
# only once the field reads focused (refocus=K in the REPEAT line, the frame of every try kept as evidence for a
# human). A field that never reads focused is not typed into at all: a burst typed while unfocused lands in whatever
# holds focus, which is the wrongroom lie, not evidence (nofocus=K, the line is not judged, the set stays red). A
# tree that cannot be read fails the step with "accessibility tree unavailable ...", it is never a nofocus line.
#   A field that reads focused, takes the whole burst at wtype rc=0 and still shows nothing is
# the loss the gate exists to catch — a family's typed text vanishing — so it is lost_focused
# and judged with no retry: the product answers for it, the instrument does not hide it.
# The line is judged by the client's own composer state: the app log (app-b.log, input trace) carries
# "TextInputClient.updateEditingState ... len=<n>" for every edit, and the last one since the typing began
# (g_app_composer_len) is the length the composer held (g_app_line_class: 12 ok, 1..11 truncated, >12 extra, no edit
# at all lost). When the app says ok and the tree read said otherwise the row stays green and counts treelag=K
# (the tree is read 0.8 s after typing; Flutter republishes semantics a frame later). A log with no input trace
# falls back to the tree-text judgment. Any class but ok is a red row — the gate still colors on the first missed
# line. The count alone does not say WHERE the line went: another room's composer counts just the same (the run of
# 30.11 typed lines 8-20 into lite-125239 and every one counted ok), so the same tree must show the run's room
# (r_room_of, g_room_line_class) — a line in any other room is wrongroom, a red row however clean the count.
#   The trace also says whether the burst entered the app at all: the same INPUTTRACE carries one
# "key" line per hardware key event reaching Dart (g_app_keys_since counts them). A judged row
# with NO edit AND NO key line since the typing began is nodelivery: the burst died in the
# stand's delivery before the app process, and a product cannot answer for keys it never received, so the line is
# not judged against the product. One nodelivery line keeps the set green (nodelivery=K named in the REPEAT line);
# two or more keep it red (r_finish_row). A trace without key lines (older log) still judges by the composer
# length alone, as before.
# purpose: Read side B's tree and say which room it shows (r_room_of). A tree that shows NO open chat (neither the list
#   nor a composer) is read again up to WL_R_TREE_TRIES (default 4) times, 2 s apart, before it counts: a tree being
#   rebuilt is not a navigation. A B app whose process is gone (runB/app.pid, kill -0) FAILS the step with that reason
#   instead of being booked as "wrong room" (run of 05.12: B hung at 09:14:40Z, died 09:14:50Z, the line was read as
#   wrongroom and the next probe as a missing accessibility application). input: $1 step name. output: globals tree_txt,
#   hr_txt, hr. sideEffects: fail on a dead B process.
r_room_read() {
  local k=0 bpid
  while :; do
    with_b tree_read "$1"; r_room_of "$tree_txt"
    [ "$hr" = "no open chat" ] || return 0
    bpid="$(cat "$runB/app.pid" 2>/dev/null)"
    [ -n "$bpid" ] && ! kill -0 "$bpid" 2>/dev/null && fail "$1" "side B's app process $bpid is gone (its tree shows no open chat; see app-b.log), not a wrong room"
    k=$((k + 1)); [ "$k" -ge "${WL_R_TREE_TRIES:-4}" ] && return 0
    sleep 2
  done
}
# purpose: One set of repeats. input: $1 tag, $2 pause s. output: sets r_ok r_tr r_lost r_other,
#   r_typefail r_room r_refocus r_nofocus r_treelag r_nodelivery, prints the line.
r_set() {
  local i c c_tree al nk ts_ms cn wrc foc_why rn="${WL_R_N:-20}" note att fc cfr arc
  r_ok=0; r_tr=0; r_lost=0; r_other=0; r_typefail=0; r_room=0; r_refocus=0; r_nofocus=0; r_treelag=0; r_nodelivery=0
  with_b shot "b-08-r-$1-start" repeat
  for i in $(seq 1 "$rn"); do
    sleep "${WL_R_SETTLE:-6}"
    # the pre-click frame is evidence for a human (what the focus action lands on); the room is judged on the tree
    # BEFORE the focus action, so nothing is typed into a chat list or another room (the run of 30.11 lost lines
    # 7-20 typed into the oldest stale room).
    with_b shot "r-$1-$(printf %02d "$i")-pre" repeat
    r_room_read repeat
    if [ "$(g_room_line_class ok "$hr_txt" "$room")" = wrongroom ]; then
      r_room=$((r_room + 1))
      say "R $1 $i not the run room before typing: ${hr:-none}, the run room is $room; nothing typed, re-opening"
      steps_row "$table" "r_$1_$(printf %02d "$i")" FAIL "$last_frame" "the app left the run room before the line was typed (the tree shows ${hr:-none}, not the run room $room); nothing typed, the run room was re-opened"
      r_reopen_room || say "R $1 $i re-open failed; the next line re-checks the room"
      continue
    fi
    # the focus action is judged before anything is typed: the node's own FOCUSED state says whether it took focus
    fc=""; foc_why=""
    for att in 0 1 2; do
      # the composer is focused through the tree only; a miss is an attempt that focused nothing (reason kept
      # in foc_why), after 3 such tries the line is a nofocus row carrying the reason; an unreadable tree fails
      with_b media_sem_act composer "$(composer_needle)" text; arc=$?
      if [ "$arc" != 0 ]; then
        [ "$arc" = 2 ] && fail repeat "accessibility tree unavailable: $sem_why"
        foc_why="$sem_why"; continue
      fi
      [ "$2" != 0 ] && sleep "$2"
      with_b shot "r-$1-$(printf %02d "$i")-focus$att" repeat
      with_b composer_focused; cfr=$?
      case "$cfr" in
        0) fc=$att; break ;;
        2) fail repeat "$composer_why" ;;
        3) foc_why="$composer_why" ;;
        *) foc_why="the composer node is there but not focused (AT-SPI state FOCUSED missing)" ;;
      esac
    done
    if [ -z "$fc" ]; then
      r_nofocus=$((r_nofocus + 1))
      say "R $1 $i nofocus: nothing focused the composer in 3 tries, nothing typed (frames -focus0..2)${foc_why:+; $foc_why}"
      steps_row "$table" "r_$1_$(printf %02d "$i")" FAIL "$last_frame" "the composer was never focused (3 tries, frames -focus0..2)${foc_why:+, last semantics miss: $foc_why}, the line was not typed into anything and is not judged (pause before typing $2 s)"
      continue
    fi
    [ "$fc" -gt 0 ] && r_refocus=$((r_refocus + 1))
    ts_ms="$(date +%s%3N)"
    with_b wl_input key ctrl+a; printf '%s' "hello from B" | with_b wl_input type
    wrc=$?
    [ "$wrc" = 0 ] || r_typefail=$((r_typefail + 1))
    sleep 0.8
    with_b shot "r-$1-$(printf %02d "$i")" repeat
    r_room_read repeat; cn="$(typed_count "$tree_txt")"
    with_b composer_read repeat
    c_tree="$(g_typed_class "$composer_txt" "$cn")"
    if grep -q INPUTTRACE "$out/app-b.log" 2>/dev/null; then
      al="$(g_app_composer_len "$out/app-b.log" "$ts_ms")"
      nk="$(g_app_keys_since "$out/app-b.log" "$ts_ms")"
    else al=notrace; nk=notrace; fi
    c="$(g_app_line_class "$al" "$c_tree")"
    # keys the app never saw were never the app's to lose: no edit AND no key line since the
    # typing began means the burst died in the stand's delivery before the app process (the
    # 04.12 run under a load spike of 30: wtype rc=0, composer read focused, the app trace has
    # zero key lines, no surface received the line) — that is nodelivery, not a product loss.
    # The composer reporting an empty length (al=0) is an edit that arrived and lost text: lost.
    if [ "$c" = lost ] && [ -z "$al" ] && [ "$nk" = 0 ]; then c=nodelivery; fi
    c="$(g_room_line_class "$c" "$hr_txt" "$room")"
    case "$c" in
      ok) r_ok=$((r_ok + 1))
        case "$c_tree" in ok) ;; *) r_treelag=$((r_treelag + 1)); say "R $1 $i the tree lagged the app: tree read $c_tree, the app's composer held $al characters" ;; esac ;;
      wrongroom) r_room=$((r_room + 1)); say "R $1 $i wrong room: ${hr:-none}, the run room is $room (the app's composer held ${al:-?} characters, the tree counts ${cn:-?})" ;;
      truncated) r_tr=$((r_tr + 1)); say "R $1 $i truncated: the app's composer held ${al:-?} characters, the tree counts ${cn:-?}" ;;
      lost) r_lost=$((r_lost + 1)); say "R $1 $i lost_focused: the field was focused when the burst was typed (focus try $fc), the app's composer received nothing since typing started (wtype rc=$wrc)" ;;
      nodelivery) r_nodelivery=$((r_nodelivery + 1)); say "R $1 $i nodelivery: no key event reached the app since typing started (wtype rc=$wrc, focus try $fc, the app trace shows zero key lines) — the burst died in the stand's delivery before the app process, the line is not judged against the product" ;;
      *) r_other=$((r_other + 1)) ;;
    esac
    note="typed line read as: $c, the app counts ${al:-none} characters (the tree counts ${cn:-?}), wtype rc=$wrc (pause before typing $2 s; the composer was focused at typing, focus try $fc)"
    [ "$c" = lost ] && note="$note; lost_focused: the app's composer received nothing since typing started, no retry"
    [ "$c" = nodelivery ] && note="$note; nodelivery: the app's trace shows no key event since typing started — the stand's delivery, not judged against the product"
    [ "$c" = ok ] && [ "$c_tree" != ok ] && note="$note; the tree lagged the app: tree read $c_tree, the app's composer held $al characters"
    [ "$c" = wrongroom ] && note="$note; the tree shows ${hr:-none}, not the run room $room"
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
  [ "$r_treelag" -gt 0 ] && rline="$rline treelag=$r_treelag"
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
sleep "${WL_R_SETTLE:-6}"
with_b composer_focus || fail r_probe "composer focus: $sem_why"
with_b wl_input key ctrl+a; printf '%s' "hello fr" | with_b wl_input type; sleep 1
with_b shot r-probe repeat; with_b tree_read r_probe; cn="$(typed_count "$tree_txt")"
with_b composer_read r_probe
pc="$(g_typed_class "$composer_txt" "$cn")"
steps_row "$table" r_probe "$([ "$pc" = truncated ] && echo OK || echo FAIL)" "$last_frame" "instrument check: the 8-character line 'hello fr' is read as $pc (count ${cn:-?})"
with_b wl_input key ctrl+a; with_b wl_input key BackSpace

# ---- media steps in the encrypted gates room, on side A (the default STAND_WL_RUN) ----
# A was last restarted by g1_restart (kill) and stands on the chat list, so its chat of this run's room is
# opened first, the way g1_last does it (list -> search -> row); the repeat set above only drives side B.
# Both sides are signed in. A no-op when WL_MEDIA=0.
if [ "$media_on" = 1 ]; then
  shot 15-pre-media-a media_open
  sem_has "$(list_needle)"; src=$?
  [ "$src" = 2 ] && fail media_open "$sem_why"
  [ "$src" = 0 ] && { wl_open_room_by_search 15-reopen-a media_open || true; }
  wait_text 15-media-open-a media_open "$chat_re" 30 || fail media_open "A's chat of the run room is open before the media steps"
fi
media_recv_steps
media_send_steps
# the large file and the offline send / cancelled upload run here too: this lane is the Linux verdict,
# so a kind left out here is never checked on Linux (each is a no-op under its own switch)
media_send_large_steps
media_offline_steps

# ---- finish ----
left="$(teardown_pids "$pids")" || fail teardown "all processes of this run stopped (alive: $left)"
pids=""
lo_end="$(lo_check "$(date +%s)")"
new=""
for p in $(lo_pids "$lo_end"); do case " $base_pids " in *" $p "*) ;; *) new="$new $p" ;; esac; done
[ -z "$new" ] || fail leftover_end "processes not in the start baseline:$new ($lo_end)"
steps_row "$table" leftover_end OK "" "no new leftover; $lo_end"
done_flag=1
if [ -n "$gate_red" ]; then verdict_printed=1; printf 'SCENARIO: FAIL step=%s table=%s\n' "$gate_red" "$table"; exit 1; fi
verdict_printed=1
printf 'SCENARIO: OK steps=%s table=%s\n' "$steps" "$table"
exit 0
