# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_GATES_LIB
# purpose: The verdict functions of the gate blocks (wl_gates.sh), with no I/O, so that an offline
#   test can feed them the lines a live run produces.
# intent: Verdicts are GREEN, RED (the product shows the defect) or BLOCKED (the precondition for
#   judging is missing); an unreadable input is BLOCKED, never GREEN.
# context: Sourced by wl_gates.sh and test_wl_gates.sh.
# END_WL_GATES_LIB

# shellcheck source=l10n_re.sh
type l10n_re >/dev/null 2>&1 || . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/l10n_re.sh"   # l10n_re: UI labels come from the arb files

# purpose: One colour of the design theme as #RRGGBB, read from schema/design_tokens.xml by token_hex.py.
# input: $1 colour id, $2 light|dark (default light). output: the hex; unknown id: message on stderr, rc 1.
# context: needs $here (the tool/linux directory; wl_scenario.sh and the tests set it). The spare node gets
#   schema/design_tokens.xml in the same archive as tool/linux (spare_node.sh push).
token_hex() { python3 "${here:?token_hex: here is not set}/token_hex.py" "$@"; }

# ---------- step timing ----------

# purpose: Wall clock in whole milliseconds. input: env WL_NOW_MS_CMD (a command printing ms; tests inject a controlled clock).
wl_now_ms() {
  if [ -n "${WL_NOW_MS_CMD:-}" ]; then $WL_NOW_MS_CMD; else echo $(( $(date +%s%N) / 1000000 )); fi
}

# purpose: Start the clock of the next step (the run's begin marker). input: $1 mark file. sideEffects: writes it.
wl_step_begin() { wl_now_ms >"$1"; }

# purpose: Append one steps.tsv row with the step's wall ms as the 5th column: ms = now - the mark left by the previous
#   row (or wl_step_begin); the mark is a file so rows written from a subshell are timed too.
# input: $1 table, $2 step, $3 OK|FAIL|SKIP, $4 frame, $5 reason, env WL_STEP_MARK (mark file; without it ms is 0).
# output: none. sideEffects: appends `step<TAB>status<TAB>frame<TAB>reason<TAB>ms`, resets the mark.
wl_timed_row() {
  local now prev ms=0
  now="$(wl_now_ms)"
  if [ -n "${WL_STEP_MARK:-}" ]; then
    prev="$(cat "$WL_STEP_MARK" 2>/dev/null)"
    case "$prev" in ''|*[!0-9]*) ;; *) ms=$(( now - prev )); [ "$ms" -ge 0 ] || ms=0 ;; esac
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$(printf '%s' "${5:-}" | tr '\t\n' '  ')" "$ms" >>"$1"
  [ -z "${WL_STEP_MARK:-}" ] || wl_now_ms >"$WL_STEP_MARK"
}

# purpose: The total wall line of a table, in the shared StepMeter format (run_core.py total). input: $1 table, $2 repo root.
wl_total_line() { python3 "$2/tool/scenario/run_core.py" total "$1" 2>/dev/null || true; }

# ---------- pure verdicts (offline-testable, no I/O) ----------

# purpose: Judge the wire evidence of one reaction. input: $1 raw line before, $2 raw line after
#   (as `wl_peer.py raw` prints). output: "GREEN|RED|BLOCKED: reason" on stdout.
g_wire_verdict() {
  local f='s/.*plain_reactions=\([0-9]*\) encrypted_from_sender=\([0-9]*\) redactions_from_sender=\([0-9]*\).*/\1 \2 \3/'
  case "$1$2" in *"raw ok"*"raw ok"*) ;; *) echo "BLOCKED: raw /messages not read ($1 / $2)"; return ;; esac
  local b a; b="$(printf '%s' "$1" | sed "$f")"; a="$(printf '%s' "$2" | sed "$f")"
  set -- $b $a
  local pr=$(( $4 - $1 )) en=$(( $5 - $2 ))
  if [ "$pr" -gt 0 ]; then echo "RED: reaction left the app as cleartext m.reaction ($pr new) in an encrypted room"; return; fi
  if [ "$en" -lt 1 ]; then echo "BLOCKED: no new event from A reached the server (the click did not react)"; return; fi
  echo "GREEN: plain_reactions_new=0 encrypted_new=$en"
}

# purpose: Judge the message counter of the chat header before and after a reaction.
# input: $1 count before, $2 count after (integers or empty). output: verdict line.
g_count_verdict() {
  [ -n "$1" ] && [ -n "$2" ] || { echo "BLOCKED: header message count not read (before='$1' after='$2')"; return; }
  [ "$2" -gt "$1" ] && { echo "RED: message count grew from $1 to $2 after a reaction (an own bubble of the reaction)"; return; }
  [ "$2" -eq "$1" ] && echo "GREEN: message count $1 unchanged" || echo "RED: message count fell from $1 to $2"
}

# purpose: Judge the chat-list row of the encrypted room after a restart.
# input: $1 tree text of the list (lower case, one node per line), $2 last message token, $3 optional run room name.
#   With $3 only the lines of that room's row are judged: a room an older run failed to leave stays in the list
#   (a fresh device cannot read its history, so its row reads "no messages yet") and must not judge this run's row.
# output: verdict line.
g_preview_verdict() {
  local t="$1"
  if [ -n "${3:-}" ]; then
    t="$(printf '%s\n' "$1" | grep -E -- "$(g_room_re "$3")")"
    [ -n "$t" ] || { echo "BLOCKED: no row of room $3 in the list text"; return; }
  fi
  if printf '%s' "$t" | grep -Eiq "$(l10n_re noMessagesYet)"; then echo "RED: row shows the no-messages placeholder instead of the last message"; return; fi
  case "$t" in *"$2"*) echo "GREEN: row shows the last message $2" ;; *) echo "BLOCKED: neither the last message nor the placeholder found in the row text" ;; esac
}

# purpose: Classify the line typed into a composer. input: $1 the composer's text field value read from the app's
#   accessibility tree (lower case), $2 optional: the character count the app itself shows above the composer
#   ("12 символов" / "12 chars", chatViewCharsCount, chat_view.dart:8537, intl_ru.arb:633, intl_en.arb:779).
# output: ok | truncated | lost (placeholder, nothing typed) | extra | unread. The app's own count wins over the text;
#   the expected line is "hello from B", 12 characters.
g_typed_class() {
  case "${2:-}" in
    ''|*[!0-9]*) ;;
    0) echo unread; return ;;
    12) echo ok; return ;;
    *) [ "$2" -lt 12 ] && echo truncated || echo extra; return ;;
  esac
  case "$1" in *"hello from b"*) echo ok; return ;; esac
  # no count line: the composer shows its placeholder when nothing at all was typed
  printf '%s' "$1" | grep -Eiq "$(l10n_re chatInputMessageHint)" && { echo lost; return; }
  [ -n "$(printf '%s' "$1" | tr -d ' ')" ] && echo truncated || echo unread
}

# purpose: The length of the composer text as the client itself reported it after typing began.
#   input: $1 app log, $2 epoch ms the typing began. output: the len of the LAST
#   "INPUTTRACE <ms> in TextInputClient.updateEditingState ... len=<n>" line with ms >= $2; nothing
#   when there is no such line or the log has no INPUTTRACE line at all (no trace, nothing to ask).
g_app_composer_len() {
  [ -r "${1:-}" ] || return 0
  awk -v since="${2:-0}" '$1 == "INPUTTRACE" && $3 == "in" && $4 == "TextInputClient.updateEditingState" && $2 + 0 >= since + 0 {
    for (i = 5; i <= NF; i++) if ($i ~ /^len=[0-9]+$/) v = substr($i, 5)
  } END { if (v != "") print v }' "$1"
}

# purpose: How many hardware key events REACHED the app's Dart side since a moment (the INPUTTRACE
#   "key" lines, see lib/barechat/devtools/input_trace.dart). input: $1 app log, $2 epoch ms the
#   typing began. output: the count; 0 when the log is unreadable or no key line followed. This is
#   the delivery probe: keys counted here entered the app process, keys not counted here never did,
#   whatever wtype's exit code said.
g_app_keys_since() {
  [ -r "${1:-}" ] || { echo 0; return; }
  awk -v since="${2:-0}" '$1 == "INPUTTRACE" && $3 == "key" && $2 + 0 >= since + 0 { n++ }
    END { print n + 0 }' "$1"
}

# purpose: The class of a typed line judged by the client's own composer length; the tree text is only
#   the fallback. input: $1 app length (empty: no edit since typing began; "notrace": the log has no
#   input trace), $2 the class the tree text gave (g_typed_class). output: ok (12) | truncated (1..11) |
#   extra (>12) | lost (empty or 0); with notrace the tree-text class unchanged.
g_app_line_class() {
  case "${1:-}" in
    notrace) echo "${2:-unread}"; return ;;
    '') echo lost; return ;;
    *[!0-9]*) echo "${2:-unread}"; return ;;
    0) echo lost; return ;;
    12) echo ok ;;
    *) [ "$1" -lt 12 ] && echo truncated || echo extra ;;
  esac
}

# purpose: Verdict for one set of the R repeats: GREEN when every repeat typed the whole line, RED
#   naming the missed count otherwise (the set must color the scenario, see r_finish_row).
#   input: $1 ok count, $2 n (configured repeats). output: "GREEN" | "RED: k/n lines did not land whole".
g_repeat_verdict() {
  if [ -n "${1:-}" ] && [ "$1" -eq "$2" ] 2>/dev/null; then echo GREEN
  elif [ "${1:-0}" -eq "${1:-0}" ] 2>/dev/null && [ "${2:-}" -eq "${2:-}" ] 2>/dev/null; then
    echo "RED: $(( ${2:-0} - ${1:-0} ))/$2 lines did not land whole"
  else echo "RED: ${1:-0}/$2 lines did not land whole"; fi
}

# ---------- reaction chip: judged on the app's accessibility tree (no frame, no OCR, no pixels) ----------

# purpose: The ERE of a reaction chip's name in the tree: the chip is a Semantics label
#   "<tooltip> - <N reactions> - <tap to toggle> ..." (message_bubble.dart:4025-4036): l10n chatViewReactionsCount
#   (intl_en.arb:1337 "1 reaction"/"N reactions", intl_ru.arb:966 "N реакция|реакции|реакций") and
#   chatViewTapReactionToToggleHint (intl_ru.arb:1120). The hover bar and the message menu name their emoji
#   "React with ..." / "Реагировать: ..." (chatViewReactWithLabel, intl_en.arb:1327, intl_ru.arb:956), which none of
#   these words match.
g_chip_re() { printf '%s' 'реакци[яий]|[0-9] reactions?|нажмите на реакцию|tap to toggle'; }
# purpose: Is a reaction chip in the tree? input: $1 the tree text (names/descriptions, one node per line, lower
#   case: sem_text), $2 the message token. output: chip | none | notext (the token is not in the tree).
#   The verdicts compare the state before and after, so a chip that was there already shows as BLOCKED.
g_chip_state() {
  printf '%s\n' "$1" | grep -Fq -- "$(printf '%s' "$2" | tr 'A-Z' 'a-z')" || { echo notext; return; }
  if printf '%s\n' "$1" | grep -Eiq -- "$(g_chip_re)"; then echo chip; else echo none; fi
}
# purpose: Verdict of "a chip appeared on both sides". input: $1 $2 chip state before/after on A, $3 $4 on B.
g_both_verdict() {
  [ "$1" = none ] && [ "$3" = none ] || { echo "BLOCKED: a chip (or no message text) already in the tree before the reaction (A before=$1, B before=$3)"; return; }
  [ "$2" != notext ] && [ "$4" != notext ] || { echo "BLOCKED: message text not found in an after tree (A=$2 B=$4)"; return; }
  [ "$2" = chip ] && [ "$4" = chip ] && { echo "GREEN: a reaction chip is in the message bubble on both sides"; return; }
  echo "RED: no reaction chip in the message bubble on both sides (A after=$2, B after=$4)"
}
# purpose: Verdict of the revoke. input: $1 $2 chip state after on A and B, $3 "deleted bubble" text seen on
#   A or B (1/0), $4 count before, $5 count after on the header of the revoking side, $6 wire part (0/1).
g_revoke_verdict() {
  [ "$1" != notext ] && [ "$2" != notext ] || { echo "BLOCKED: message text not found after the revoke (A=$1 B=$2)"; return; }
  local why=""
  [ "$3" = 1 ] && why="a new bubble 'Сообщение удалено' appeared in the timeline"
  [ -n "$4" ] && [ -n "$5" ] && [ "$5" -gt "$4" ] && why="${why:+$why; }message count grew from $4 to $5"
  [ "$1" = chip ] && why="${why:+$why; }chip still on A"
  [ "$2" = chip ] && why="${why:+$why; }chip still on B"
  [ "$6" = 1 ] || why="${why:+$why; }no redaction from A reached the server"
  [ -z "$why" ] && echo "GREEN: chip gone on both sides, no new bubble, redaction reached the server" || echo "RED: reaction not cleanly revoked: $why"
}

# ---------- B's chat list and the deletion of a message ----------

# purpose: Regex that finds a room's name in tree text of a chat list. The prefix of a name like
#   "scn-210504": only the part after the first dash is looked for (the run id). input: $1 room name. output: extended regex.
g_room_re() { local t="${1//[!0-9]/}"; [ -n "$t" ] || t="$1"; printf '(^|[^0-9])%s([^0-9]|$)' "$t"; }
# purpose: Is the room listed in the tree text of the list? input: $1 lower-case text, $2 room. rc 0 = yes.
g_room_listed() { printf '%s' "$1" | grep -Eq -- "$(g_room_re "$2")"; }
# purpose: Final class of one repeat line: the counter verdict stands only when the header shows the
#   run's room — a line typed into another room reads a clean "12 символов" there too (run of 30.11:
#   lines 8-20 landed in lite-125239 and every one counted ok, because the gate read only the count).
#   input: $1 counter/text class, $2 tree text of the room view, $3 run room name. output: class.
#   The header is required: an unread header is not proof of the run's room, so it is wrongroom.
g_room_line_class() {
  [ "$1" = ok ] || { printf '%s' "$1"; return; }
  if g_room_listed "$2" "$3"; then printf 'ok'; else printf 'wrongroom'; fi
}
# purpose: How many times the "message deleted" stub is in the tree text: the Text node of the removed bubble, l10n
#   chatViewMessageRemovedLabel "Сообщение удалено" / "Message removed" (message_bubble.dart:3307, intl_ru.arb:888,
#   intl_en.arb:1196). input: $1 lower-case tree text (sem_text: one node per line). output: integer.
g_deleted_marks() { printf '%s\n' "$1" | grep -Eic "$(l10n_re chatViewMessageRemovedLabel)" || true; }
# purpose: How many deleted-by-sender crosses the tree holds: the Icon(semanticLabel: chatViewDeletedBySenderLabel) on
#   an incoming bubble whose sender deleted it (message_bubble.dart:2612-2620, :9467), "Отправитель удалил это у
#   себя" (intl_ru.arb:2868) / "The sender deleted this on their side" (intl_en.arb:4421). input: $1 lower-case tree
#   text. output: integer. Verdicts look at growth, never at an exact number.
g_deleted_cross_count() { printf '%s\n' "$1" | grep -Eic "$(l10n_re chatViewDeletedBySenderLabel)" || true; }
# purpose: Verdict of deleting one message with Allow erase OFF (default): the text is kept and the incoming
#   bubble gets the red deleted-by-sender cross. input: $1 A text before, $2 B text before, $3 A text after,
#   $4 B text after (lower case tree text), $5 the message token, $6 deleted-by-sender crosses on A before, $7 after,
#   $8 path (ui|api). Mark is looked for on A only: the cross is drawn on incoming bubbles, B sent the message.
#   Needs: token on both before reads; token still on both after reads; the cross count on A grew by at least 1;
#   no "message deleted" stub on A that was not there before (that would be the erased case).
g_delete_keep_verdict() {
  case "$1" in *"$5"*) ;; *) echo "BLOCKED: message $5 not shown on A before the deletion (mode keep)"; return ;; esac
  case "$2" in *"$5"*) ;; *) echo "BLOCKED: message $5 not shown on B before the deletion (mode keep)"; return ;; esac
  case "$6$7" in ""|*[!0-9]*) echo "BLOCKED: deleted-cross count not read (before='$6' after='$7', mode keep)"; return ;; esac
  [ -n "$6" ] && [ -n "$7" ] || { echo "BLOCKED: deleted-cross count not read (before='$6' after='$7', mode keep)"; return; }
  local why="" grew="$(( $7 - $6 ))"
  case "$3" in *"$5"*) ;; *) why="text gone on A although Allow erase is off" ;; esac
  # B runs with Allow erase on (the erase case), so B's after-frame ($4) is not judged here
  [ "$(( $(g_deleted_marks "$3") - $(g_deleted_marks "$1") ))" -le 0 ] || why="${why:+$why; }'Сообщение удалено' stub appeared on A (erased)"
  [ "$grew" -ge 1 ] || why="${why:+$why; }no deleted-by-sender cross on A (crosses $6 -> $7)"
  if [ -n "$why" ]; then echo "RED: message not kept and marked (Allow erase off): $why (path $8)"; return; fi
  echo "GREEN: text kept on A, deleted-by-sender cross appeared on A (crosses $6 -> $7) (mode keep, path $8)"
}
# purpose: Verdict of deleting one message. input: $1 A text before, $2 B text before, $3 A text after, $4 B text
#   after (lower case tree text), $5 the message token, $6 A's header count before, $7 after, $8 path used (ui|api).
#   The marker must have appeared on BOTH sides (more marks than before: an earlier deleted bubble must not count),
#   the token must be gone from both, and the count must fall by exactly one: the header counts only live
#   messages, while the deleted one stays in the feed as a stub. The token must have been on both before reads.
g_delete_verdict() {
  case "$1" in *"$5"*) ;; *) echo "BLOCKED: message $5 not shown on A before the deletion"; return ;; esac
  case "$2" in *"$5"*) ;; *) echo "BLOCKED: message $5 not shown on B before the deletion"; return ;; esac
  local why="" ma mb
  ma="$(( $(g_deleted_marks "$3") - $(g_deleted_marks "$1") ))"; mb="$(( $(g_deleted_marks "$4") - $(g_deleted_marks "$2") ))"
  [ "$ma" -gt 0 ] || why="no 'Сообщение удалено' appeared on A"
  [ "$mb" -gt 0 ] || why="${why:+$why; }no 'Сообщение удалено' appeared on B"
  case "$3" in *"$5"*) why="${why:+$why; }text still shown on A" ;; esac
  case "$4" in *"$5"*) why="${why:+$why; }text still shown on B" ;; esac
  if [ -n "$why" ]; then echo "RED: message not deleted on both sides: $why (path $8)"; return; fi
  [ -n "$6" ] && [ -n "$7" ] || { echo "BLOCKED: header message count not read (before='$6' after='$7'), deleted on both sides"; return; }
  case "$6$7" in *[!0-9]*) echo "BLOCKED: header message count is not a number (before='$6' after='$7')"; return ;; esac
  [ "$7" -eq "$(( $6 - 1 ))" ] || { echo "RED: message count $6 -> $7, expected $6 -> $(( $6 - 1 )) (the header counts live messages, a deletion lowers it by exactly one) (path $8)"; return; }
  echo "GREEN: deleted on both sides (path $8), text gone, count $6 -> $7"
}

# purpose: Verdict of a deletion judged on ONE client: the message of whoever deleted it is gone from the
#   text replaced by the "Сообщение удалено" stub (the app turns an erased target into redacted with an empty
#   body) and the header count fell by one. input: $1 text before, $2 text after (lower case tree text), $3 the
#   message token, $4 header count before, $5 after, $6 path. output: GREEN/RED/BLOCKED line.
g_erased_verdict() {
  case "$1" in *"$3"*) ;; *) echo "BLOCKED: message $3 not shown before the deletion"; return ;; esac
  case "$2" in *"$3"*) echo "RED: text still shown after the deletion (path $6)"; return ;; esac
  [ "$(( $(g_deleted_marks "$2") - $(g_deleted_marks "$1") ))" -gt 0 ] || { echo "RED: no 'Сообщение удалено' stub appeared where the text was erased (path $6)"; return; }
  [ -n "$4" ] && [ -n "$5" ] || { echo "BLOCKED: header message count not read (before='$4' after='$5')"; return; }
  case "$4$5" in *[!0-9]*) echo "BLOCKED: header message count is not a number (before='$4' after='$5')"; return ;; esac
  [ "$5" -eq "$(( $4 - 1 ))" ] || { echo "RED: message count $4 -> $5, expected $4 -> $(( $4 - 1 )) (path $6)"; return; }
  echo "GREEN: erased, stub shown (path $6), text gone, count $4 -> $5"
}
# purpose: Own deletion on the sender's own client: always erased, whatever Allow erase says (owner's rule).
g_delete_erase_verdict() { printf '%s (mode erase, own deletion, default settings)\n' "$(g_erased_verdict "$@")"; }
# purpose: Other sender's deletion on a receiver with Allow erase ON: erased, stub shown.
g_delete_erase_receiver_verdict() { printf '%s (mode erase receiver, Allow erase on)\n' "$(g_erased_verdict "$@")"; }
# purpose: Merge "$2": true into the shared_preferences.json at $1, keeping every other key.
# A missing or empty file is created; a file that is not a JSON object is replaced (nothing else to keep).
g_prefs_set_true() {
  python3 -I -c '
import json, sys
p = sys.argv[1]
try:
    d = json.load(open(p))
except (OSError, ValueError):
    d = {}
if not isinstance(d, dict):
    d = {}
d[sys.argv[2]] = True
json.dump(d, open(p, "w"))
' "$1" "$2"
}
