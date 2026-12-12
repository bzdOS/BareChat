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
#   check and the chip evidence (the chip regex), the deleted stub and the deleted-by-sender cross growth in a copy;
#   the test must then end red.
#   No frame is read anywhere: every state the gates judge comes from the app's accessibility tree (wl_semantics.py).
#   The cases run the REAL shell wrappers (tree_read, composer_focused, hover_react, login_state, r_set) against a
#   stub of wl_semantics.py (WL_SEMANTICS_CMD) and go red when any OCR/frame helper (ocr, word_at, frame_size, magick,
#   tesseract, identify, g_ocr_text, ...) is called: the guard functions record a call.
# context: Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1. Needs python3.
# END_TEST_WL_GATES
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# the sources the wrappers are cut from; a falsification run points these at a mutated copy
gates_src="${WL_TEST_GATES:-$here/wl_gates.sh}"; scen_src="${WL_TEST_SCENARIO:-$here/wl_scenario.sh}"
tmp="$(mktemp -d)"; trap 'kill $srv 2>/dev/null; rm -rf "$tmp"' EXIT
cp "$here/wl_gates_lib.sh" "$tmp/lib.sh"
. "$here/l10n_re.sh"   # the copy sits in $tmp: l10n_re (arb-built needles) is loaded from the repo
if [ "${WL_TEST_MUTATE:-0}" = 1 ]; then
  sed -i 's/\$(l10n_re noMessagesYet)/zzz-never/; s/реакци\[яий\]|\[0-9\] reactions?|нажмите на реакцию|tap to toggle/zzz-never/; s/\$(l10n_re chatViewMessageRemovedLabel)/zzz-never/; s/\[ "\$grew" -ge 1 \]/[ "$grew" -ge -999 ]/; s/\*"\$5"\*) why="\${why:+\$why; }text still shown on A"/*"zzz-never"*) why="x"/; s/\[ "\$ma" -gt 0 \]/[ "$ma" -gt -9 ]/; s/if g_room_listed "\$2" "\$3"; then printf '\''ok'\''; else printf '\''wrongroom'\''; fi/printf '\''ok'\'';/' "$tmp/lib.sh"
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
# the OCR/frame guard: every helper that read a frame is a function here that records its call; a test that
# ends with a recorded call is red (frame_guard_clean). Defined in every shell that runs the wrappers below.
frames_called="$tmp/frames_called"; : >"$frames_called"
for _g in ocr word_at frame_size magick tesseract identify convert g_ocr_text g_ocr_own_text g_ocr_chat_text g_ocr_marks_text g_text_y g_bar_find g_red_count g_marks_text_best bubble_text caret_pixels header_room_text composer_text screen_of; do
  eval "$_g() { printf '%s\n' '$_g' >>"$frames_called"; return 97; }"
done
frame_guard_clean() { [ ! -s "$frames_called" ]; }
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
stale_list="$(printf 'чаты (2)\nscn-072622 bc_b: last-072622 07:28\nscn-033756 пока нет сообщений\nвсе')"
t g1_stale_room_placeholder_not_this_row test "$(g_preview_verdict "$stale_list" last-072622 scn-072622 | cut -c1-5)" = GREEN
t g1_stale_room_whole_text_still_red test "$(g_preview_verdict "$stale_list" last-072622 | cut -c1-3)" = RED
own_red="$(printf 'scn-072622 пока нет сообщений\nscn-033756 bc_b: last-033756')"
t g1_own_row_placeholder_red test "$(g_preview_verdict "$own_red" last-072622 scn-072622 | cut -c1-3)" = RED
t g1_own_row_missing_blocked test "$(g_preview_verdict "$stale_list" last-072622 scn-099999 | cut -c1-7)" = BLOCKED
t typed_ok test "$(g_typed_class "hello from b")" = ok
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
# the text comes from the accessibility tree, exact: no look-alike mapping any more (that was an OCR repair), so a
# Cyrillic В is not a B, and the placeholder is still lost
t typed_cyrillic_lookalike_not_mapped test "$(g_typed_class "т hello from в")" = truncated
t typed_lost_placeholder test "$(g_typed_class "сообщение..." "")" = lost
t typed_ok_from_tree_text test "$(g_typed_class "hello from b" "")" = ok
sed -n '/^typed_count() {/,/^}/p' "$gates_src" >"$tmp/tc.sh"
# shellcheck source=/dev/null
. "$tmp/tc.sh"
t typed_count_ru test "$(typed_count 'сообщение... 12 символов 3 слова')" = 12
t typed_count_en test "$(typed_count 'message... 7 chars')" = 7
t typed_count_none_empty test -z "$(typed_count 'сообщение... 3 слова')"
t typed_count_body_stats_hint_not_counted test -z "$(typed_count 'в тексте 5 символа')"
# a repeat set is a verdict, not a note: full set GREEN, any missed line RED with the counts
t repeat_green_full test "$(g_repeat_verdict 20 20)" = GREEN
t repeat_green_small test "$(g_repeat_verdict 6 6)" = GREEN
t repeat_red_zero test "$(g_repeat_verdict 0 20)" = "RED: 20/20 lines did not land whole"
t repeat_red_partial test "$(g_repeat_verdict 19 20)" = "RED: 1/20 lines did not land whole"
t repeat_red_unread test "$(g_repeat_verdict "" 20)" = "RED: 20/20 lines did not land whole"
t repeat_red_bad_n test "$(g_repeat_verdict 20 x)" = "RED: 20/x lines did not land whole"
# ---- the real shell wrappers run against a stub of wl_semantics.py (WL_SEMANTICS_CMD) ----
# The stub models the tree as the lines of $SEMTREE: text prints them, has/act/field match by regex, focused answers
# by $SEM_FOCUS (yes/no, anything else is a MISS = rc 4), SEM_NOACTION=1 makes an `act --action` miss, SEM_DOWN=1 is an
# unavailable tree (rc 2). Every call's argv goes to $SEMLOG.
cat >"$tmp/sem.py" <<'PY'
import os, re, sys
a = sys.argv[1:]   # the call is logged by the sem.sh launcher, before python starts: a call killed by the timeout while python is still importing is still a call
if os.environ.get("SEM_SLOW") and a[0] in ("text", "focused") and len(open(os.environ["SEMLOG"]).read().splitlines()) <= int(os.environ["SEM_SLOW"]):
    import time; time.sleep(3)   # SEM_SLOW=n: the first n calls of this run hang past WL_SEMANTICS_TIMEOUT
if os.environ.get("SEM_DOWN"):
    sys.stderr.write("cannot reach the AT-SPI bus (stub)\n"); sys.exit(2)
pos = []; opt = {}; i = 1
while i < len(a):
    if a[i] in ("--pid", "--role", "--app-name", "--action"): opt[a[i]] = a[i + 1]; i += 2
    elif a[i].startswith("--"): opt[a[i]] = True; i += 1
    else: pos.append(a[i]); i += 1
tp = os.environ["SEMTREE"]
tree = [l.rstrip("\n") for l in open(tp)] if os.path.exists(tp) else []
def hit(n): return [l for l in tree if re.search(n, l, re.I)]
v = a[0]
if v == "text":
    print("\n".join(tree)); sys.exit(0)
if v == "has":
    for n in pos:
        if not hit(n): sys.stderr.write("MISS: no node matching %s (stub)\n" % n); sys.exit(1)
    sys.exit(0)
if v == "act":
    if "--action" in opt and os.environ.get("SEM_NOACTION"):
        sys.stderr.write("MISS: the node has no %s action (stub)\n" % opt["--action"]); sys.exit(1)
    if not hit(pos[0]): sys.stderr.write("MISS: no node matching %s (stub)\n" % pos[0]); sys.exit(1)
    if os.environ.get("SEM_ACT_CLOSES_MENU") and "--action" not in opt:   # a pressed menu item closes the menu (its "React" row goes)
        open(tp, "w").write("".join(l + "\n" for l in tree if not re.fullmatch(r"React|Реакция", l)))
    sys.exit(0)
if v == "ancestry":
    print("MATCH 1 of 1\n0\tapplication\t-\t-1,-1,-1,-1\tbarechat\t\n  1\tpush button\tshowing\t-1,-1,-1,-1\tReact\t"); sys.exit(0)
if v == "field":
    h = hit(pos[0])
    if not h: sys.exit(1)
    print("\n".join(h)); sys.exit(0)
if v == "focused":
    f = os.environ.get("SEM_FOCUS", "")
    if f == "yes": sys.exit(0)
    if f == "no": sys.exit(1)
    sys.stderr.write("MISS: no node matching %s (stub)\n" % pos[0]); sys.exit(4)
sys.exit(1)
PY
printf '%s\n' '#!/bin/bash' 'printf "%s\n" "$*" >>"$SEMLOG"' "exec python3 \"$tmp/sem.py\" \"\$@\"" >"$tmp/sem.sh"
export WL_TREE_SETTLE_CAP=0   # the named close_bar_tree_settle wait is 60 s: only the settle cases below set it
export WL_SEMANTICS_CMD="bash $tmp/sem.sh" SEMLOG="$tmp/semlog" SEMTREE="$tmp/semtree" STAND_WL_RUN="$tmp/run"; mkdir -p "$tmp/run"
: >"$SEMLOG"
sed -n '/^has_all() {/,/^}/p;/^chats_syncing() {/,/^}/p;/^list_needle() /p;/^composer_needle() /p;/^sem_has() {/,/^}/p;/^sem_text() {/,/^}/p;/^media_sem_act() {/,/^}/p;/^composer_read() {/,/^}/p' "$scen_src" >"$tmp/scn.sh"
sed -n '/^stall_dump() {/,/^}/p;/^crash_dump() {/,/^}/p' "${WL_TEST_STALL:-$here/wl_stall.sh}" >"$tmp/wrap.sh"
sed -n '/^tree_read() {/,/^}/p;/^composer_focused() {/,/^}/p;/^react_needle() /p;/^menu_needle() /p;/^hover_react() {/,/^}/p;/^close_bar() {/,/^}/p;/^menu_tree_settle() {/,/^}/p;/^close_bar_live_probe() {/,/^}/p;/^login_state() {/,/^}/p;/^ui_login_sync_wait() {/,/^}/p;/^ui_login() {/,/^}/p;/^r_room_of() {/,/^}/p;/^r_room_read() {/,/^}/p;/^chip_wait() {/,/^}/p' "$gates_src" >>"$tmp/wrap.sh"
# shellcheck source=/dev/null
. "$tmp/scn.sh"
# shellcheck source=/dev/null
. "$tmp/wrap.sh"
say() { :; }
mkdir -p "$tmp/ev"
guard_reset() { : >"$frames_called"; : >"$SEMLOG"; rm -f "$tmp/failed"; }
# a failed step: `fail` records the step and the reason and ends the subshell the wrapper ran in
fail() { printf '%s: %s\n' "$1" "$2" >"$tmp/failed"; exit 7; }
failed_with() { grep -Fq -- "$1" "$tmp/failed" 2>/dev/null; }
# ---- r_set burst: the line is typed back-to-back after the composer is focused through the accessibility tree, and
# the app's own count (the tree's character-counter node) judges it. Between the focus action and the burst sits only
# the composer node's own FOCUSED state (composer_focused, AT-SPI): a node that reads unfocused gets up to two more
# focus actions and types only focused; a node that reads focused, takes the burst at wtype rc=0 and still shows
# nothing is lost_focused and judges the product with no retry - that is the loss the gate exists to catch.
# burst_input_shape holds the "no keystroke between the focus and the typing" half; that a live window loses a line
# under load is a stand fact no scripted stub can reproduce, so this section carries no mutation.
runB="$tmp/runb"; mkdir -p "$runB"
sed -n '/^r_set() {/,/^}/p' "$gates_src" >"$tmp/rs.sh"
# shellcheck source=/dev/null
. "$tmp/rs.sh"
run_rs() { # $@ = scripted typed_count readings, consumed in call order; prints the set's rline.
          # FOCUS_Q = scripted composer_focused readings ("yes"/"no", one per click try), default focused
  guard_reset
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
    # scripted composer_focused readings: yes = focused, no = not focused, miss = no composer node, unavail = no tree
    composer_focused() {
      local i v
      i=$(( $(cat "$tmp/fqn") + 1 ))
      printf '%s\n' "$i" >"$tmp/fqn"
      v="$(sed -n "${i}p" "$tmp/fq")"; composer_why=""
      case "$v" in
        yes) return 0 ;;
        miss) composer_why="accessibility tree has no composer text field: MISS stub"; return 3 ;;
        unavail) composer_why="accessibility tree unavailable (rc 2): stub"; return 2 ;;
        *) return 1 ;;
      esac
    }
    composer_read() { composer_txt="${CTEXT:-сообщение...}"; }
    tree_read() { tree_txt="${TREE:-сообщение... scn-042421}"; }
    shot() { last_frame="$1"; }
    sleep() { :; }
    say() { :; }
    steps_row() { printf '%s\n' "$2 $3 $5" >>"$tmp/rrows"; }
    with_b() { "$@"; }
    wl_input() { printf '%s\n' "$*" >>"$tmp/rb"; [ "$1" = type ] && cat >/dev/null; return 0; }
    # a fixed clock: each call to date is the typing moment of one repeat (2 s apart, the first at +1 s), so the app log's INPUTTRACE lines can sit before,
    # between and after the typing moments at known offsets; the counter lives in a file because
    # date runs inside command substitution
    : >"$tmp/dn"
    date() { local i; i=$(( $(cat "$tmp/dn") + 1 )); printf '%s\n' "$i" >"$tmp/dn"
             printf '%s' "$(( ${TRACE_T0:-1700000000000} + 1000 + (i - 1) * 2000 ))"; }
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
    # the composer is focused by media_sem_act only (no frame click exists any more); SEM_RC=1 is a tree miss
    media_sem_act() { printf '%s\n' "sem_act $1" >>"$tmp/rb"; [ "${SEM_RC:-0}" = 0 ] && return 0; sem_why="composer: semantics missed (rc 1): MISS stub"; return "$SEM_RC"; }
    click_at() { printf '%s\n' "click_at $1 $2" >>"$tmp/rb"; }
    r_reopen_room() { printf '%s\n' "reopen" >>"$tmp/rb"; }
    room=scn-042421
    out="$tmp"; table="$tmp/t.tsv"; WL_R_N=2; : >"$tmp/rrows"; : >"$tmp/rb"
    r_set p2 2
    printf '%s\n' "$rline"
  )
}
# green set: two whole lines, both focused at the first click; the input log shows the burst shape —
# one click, one ctrl+a, one type, one Return per repeat
r_out="$(run_rs 12 12)"
t burst_green_no_frame_helper_called frame_guard_clean
t burst_green_set test "$r_out" = "REPEAT: n=2 ok=2 truncated=0"
t burst_rows_ok test "$(grep -c 'r_p2_0[12] OK' "$tmp/rrows")" = 2
t burst_input_shape test "$(cat "$tmp/rb")" = "sem_act composer
key ctrl+a
type
key Return
sem_act composer
key ctrl+a
type
key Return"
# a focused field that takes the burst and still reads nothing is lost_focused: the row is red and
# there is NO retry — exactly one click for that line, the product answers for the loss
r_out="$(run_rs "" 12)"
t burst_lost_focused_red_set test "$r_out" = "REPEAT: n=2 ok=1 truncated=0 lost_focused=1"
t burst_lost_focused_row_red test "$(grep -c 'r_p2_01 FAIL' "$tmp/rrows")" = 1
t burst_lost_focused_row_names_it test -n "$(grep 'lost_focused' "$tmp/rrows")"
t burst_lost_focused_no_retry test "$(grep -c 'sem_act composer' "$tmp/rb")" = 2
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
sed -n '/^r_finish_row() {/,/^}/p' "$gates_src" >"$tmp/rfr.sh"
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
t burst_refocus_input_shape test "$(cat "$tmp/rb")" = "sem_act composer
sem_act composer
key ctrl+a
type
key Return
sem_act composer
key ctrl+a
type
key Return"
t burst_refocus_rows_ok test "$(grep -c 'r_p2_0[12] OK' "$tmp/rrows")" = 2
t burst_refocus_row_notes_try test -n "$(grep 'focus try 1' "$tmp/rrows")"
# a field that never reads focused is not typed into: no ctrl+a, no type for that line, the row
# says the line was not judged, the set carries nofocus=K and stays red
r_out="$(FOCUS_Q="no no no yes" run_rs 12 12)"
t burst_nofocus_red_set test "$r_out" = "REPEAT: n=2 ok=1 truncated=0 nofocus=1"
t burst_nofocus_not_typed test "$(cat "$tmp/rb")" = "sem_act composer
sem_act composer
sem_act composer
sem_act composer
key ctrl+a
type
key Return"
t burst_nofocus_row_red test "$(grep -c 'r_p2_01 FAIL' "$tmp/rrows")" = 1
t burst_nofocus_row_unjudged test -n "$(grep 'not typed into anything' "$tmp/rrows")"
# the tree misses the composer: three tries, nothing typed, no frame click, the row is nofocus and carries the reason
r_out="$(SEM_RC=1 FOCUS_Q="yes yes yes yes" run_rs 12 12)"
t burst_semmiss_red_set test "$r_out" = "REPEAT: n=2 ok=0 truncated=0 nofocus=2"
t burst_semmiss_nothing_typed test "$(grep -c -E '^(type|key ctrl\+a)' "$tmp/rb")" = 0
t burst_semmiss_no_frame_click test "$(grep -c 'click_at' "$tmp/rb")" = 0
t burst_semmiss_three_tries_per_line test "$(grep -c 'sem_act composer' "$tmp/rb")" = 6
t burst_semmiss_row_has_reason test -n "$(grep 'last semantics miss: composer: semantics missed (rc 1): MISS stub' "$tmp/rrows")"
# the tree is unavailable (rc 2) at the focus action: the step FAILS with the phrase, nothing is typed
r_out="$(SEM_RC=2 run_rs 12 12)"
t burst_treedown_fails_step failed_with "accessibility tree unavailable"
t burst_treedown_nothing_typed test "$(grep -cE 'ctrl\+a|^type$' "$tmp/rb")" = 0
# the tree is unavailable at the FOCUSED read
r_out="$(FOCUS_Q="unavail" run_rs 12 12)"
t burst_focused_read_down_fails_step failed_with "accessibility tree unavailable"
# the tree has no composer node at the FOCUSED read: three tries, nofocus rows that carry the tree's reason
r_out="$(FOCUS_Q="miss miss miss miss miss miss" run_rs 12 12)"
t burst_focused_miss_red_set test "$r_out" = "REPEAT: n=2 ok=0 truncated=0 nofocus=2"
t burst_focused_miss_row_has_reason test -n "$(grep 'accessibility tree has no composer text field: MISS stub' "$tmp/rrows")"
t burst_focused_miss_nothing_typed test "$(grep -cE 'ctrl\+a|^type$' "$tmp/rb")" = 0
t burst_focused_states_no_frame_helper_called frame_guard_clean
# a partially landed line is a red row, not a note
r_out="$(run_rs 5 12)"
t burst_truncated_red_set test "$r_out" = "REPEAT: n=2 ok=1 truncated=1"
t burst_truncated_row_red test "$(grep -c 'r_p2_01 FAIL' "$tmp/rrows")" = 1
# ---- composer_focused: the AT-SPI FOCUSED state of the composer node (wl_semantics.py focused), no pixel, no caret ----
# tree hit (focused) -> 0, tree hit (not focused) -> 1, tree miss (no composer node) -> 3 with the reason,
# tree unavailable -> 2 with "accessibility tree unavailable"; the argv shows the node is asked by the composer needle.
printf 'сообщение...\n' >"$SEMTREE"
guard_reset; SEM_FOCUS=yes composer_focused; cfy=$?
t composer_focused_tree_hit_focused test "$cfy" = 0
t composer_focused_asks_focused_verb_by_needle test -n "$(grep -E '^focused --regex .*--role text \^\(message\|сообщение' "$SEMLOG")"
guard_reset; SEM_FOCUS=no composer_focused; cfn=$?
t composer_focused_tree_hit_not_focused test "$cfn" = 1
guard_reset; SEM_FOCUS=miss composer_focused; cfm=$?; cwm="$composer_why"
t composer_focused_tree_miss_rc3 test "$cfm" = 3
t composer_focused_tree_miss_reason test -n "$(printf '%s' "$cwm" | grep -F 'accessibility tree has no composer text field: MISS: no node matching')"
guard_reset; SEM_DOWN=1 composer_focused; cfd=$?; cwd="$composer_why"
t composer_focused_tree_down_rc2 test "$cfd" = 2
t composer_focused_tree_down_phrase test -n "$(printf '%s' "$cwd" | grep -F 'accessibility tree unavailable (rc 2): cannot reach the AT-SPI bus')"
t composer_focused_no_frame_helper_called frame_guard_clean
# ---- tree_read: the whole tree as lower-case text; an unavailable tree fails the step with the reason ----
printf 'Чаты\nПоиск комнат\n' >"$SEMTREE"; guard_reset
trt="$( tree_read probe; printf '%s' "$tree_txt" )"
t tree_read_hit_text test "$trt" = "$(printf 'чаты\nпоиск комнат')"
guard_reset; ( SEM_DOWN=1 tree_read probe ) >/dev/null 2>&1; trc=$?
t tree_read_down_fails_step test "$trc" = 7
t tree_read_down_phrase failed_with "probe: accessibility tree unavailable (rc 2)"
t tree_read_no_frame_helper_called frame_guard_clean
# ---- hover_react: the bubble's LongPress action, then the first quick reaction by its label; no pointer, no frame ----
shot() { :; }; sleep() { :; }; wl_input() { printf 'input %s\n' "$*" >>"$SEMLOG"; [ "$1" != type ] || cat >/dev/null; }
hr_run() { guard_reset; ( SEM_ACT_CLOSES_MENU=1 hover_react hello-from-b-1 g2 ) >/dev/null 2>&1; hrc=$?; }
printf 'hello-from-b-1\nReact\nReact with 👍\nReact with ❤\n' >"$SEMTREE"
hr_run
t hover_react_tree_hit_goes_on test "$hrc" = 0
t hover_react_long_press_by_semantics_action test -n "$(grep -E '^act --regex .*--action LongPress hello-from-b-1$' "$SEMLOG")"
t hover_react_first_emoji_by_label test -n "$(grep -E '^act --regex \^\(react with |реагировать: \)$' "$SEMLOG" )"
t hover_react_first_emoji_after_long_press test "$(grep -n -E -- '--action LongPress|react with' "$SEMLOG" | grep '^[0-9]*:act' | head -1 | grep -c LongPress)" = 1
t hover_react_no_frame_helper_called frame_guard_clean
# the Russian label is the same menu
printf 'hello-from-b-1\nРеакция\nРеагировать: 👍\n' >"$SEMTREE"; hr_run
t hover_react_ru_label_hit test "$hrc" = 0
# tree miss, message node absent: the step returns 1 (the caller reports the miss), no reaction is pressed
printf 'something else\n' >"$SEMTREE"; hr_run
t hover_react_message_miss_rc1 test "$hrc" = 1
t hover_react_message_miss_presses_nothing test -z "$(grep -E 'react with|реагировать' "$SEMLOG" | grep '^act')"
# the node has no LongPress action: a miss, not a pointer fallback
printf 'hello-from-b-1\nReact with 👍\n' >"$SEMTREE"; guard_reset; ( SEM_NOACTION=1 hover_react hello-from-b-1 g2 ) >/dev/null 2>&1; hrc=$?
t hover_react_no_action_rc1 test "$hrc" = 1
t hover_react_no_action_no_frame_helper frame_guard_clean
# long-press ran, the menu never showed: 4 tries, rc 2, never a first-emoji press
printf 'hello-from-b-1\n' >"$SEMTREE"; hr_run
t hover_react_menu_never_shows_rc2 test "$hrc" = 2
t hover_react_menu_never_shows_four_tries test "$(grep -c -- '--action LongPress' "$SEMLOG")" = 4
t hover_react_menu_never_shows_no_press test -z "$(grep -E '^act .*react with' "$SEMLOG")"
# tree unavailable: the step FAILS with the phrase
printf 'hello-from-b-1\n' >"$SEMTREE"; guard_reset; ( SEM_DOWN=1 hover_react hello-from-b-1 g2 ) >/dev/null 2>&1; hrc=$?
t hover_react_down_fails_step test "$hrc" = 7
t hover_react_down_phrase failed_with "g2_react: accessibility tree unavailable"
t hover_react_down_no_frame_helper frame_guard_clean
# the hover bar (React with <emoji>, pointer on a bubble) without a long-press menu is not a menu: hover_react does not take it
# for the opened menu (4 tries, rc 2, no emoji pressed) and close_bar never sends Escape for it (Escape in a chat leaves it)
printf 'hello-from-b-1\nReact with 👍\nReact with ❤\n' >"$SEMTREE"; hr_run
t hover_react_hover_bar_only_is_not_menu_rc2 test "$hrc" = 2
t hover_react_hover_bar_only_presses_nothing test -z "$(grep -E '^act .*react with' "$SEMLOG")"
t hover_react_hover_bar_only_no_escape test "$(grep -c 'input key Escape' "$SEMLOG")" = 0
# close_bar: only the long-press menu (its own "React" item) gets Escape, at most two; a hover bar or nothing none
printf 'hello-from-b-1\nReact\nReact with 👍\n' >"$SEMTREE"; guard_reset; ( out="$tmp/ev"; close_bar ) >/dev/null 2>&1; cbrc=$?
t close_bar_stuck_menu_two_escapes test "$(grep -c 'input key Escape' "$SEMLOG")" = 2
t close_bar_stuck_menu_fails_step test "$cbrc" = 7
t close_bar_stuck_menu_phrase failed_with "close_bar: message menu still open after Escape"
# the failure names a file with the matching node's role, states and ancestors, written only on this failure
t close_bar_stuck_menu_evidence_named failed_with "close_bar-sem.txt"
t close_bar_stuck_menu_evidence_has_ancestry test -n "$(grep -F 'MATCH 1 of 1' "$tmp/ev/close_bar-sem.txt" 2>/dev/null)"
# the liveness probe on the stuck-menu failure: frames hashed, distinct count decides the verdict (both directions)
FRAMEDIR="$tmp/fr"; mkdir -p "$FRAMEDIR"; wl_frame() { fc=$((${fc:-0} + 1)); cp "$FRAMEDIR/$(( (fc - 1) % ${FRAMES_CYCLE:-1} ))" "$1"; }
printf A >"$FRAMEDIR/0"; printf B >"$FRAMEDIR/1"
printf 'hello-from-b-1\nReact\nReact with 👍\n' >"$SEMTREE"
FRAMES_CYCLE=1 fc=0; guard_reset; rm -f "$tmp/ev/close_bar-sem.txt"; ( out="$tmp/ev"; close_bar ) >/dev/null 2>&1
t close_bar_probe_six_frames_taken test "$(grep -c '^frame [1-6] ' "$tmp/ev/close_bar-sem.txt")" = 6
t close_bar_probe_identical_frames_one_distinct grep -Fq 'frames_distinct=1 of 6' "$tmp/ev/close_bar-sem.txt"
t close_bar_probe_identical_frames_verdict_b grep -Fq 'verdict: six identical frames' "$tmp/ev/close_bar-sem.txt"
t close_bar_probe_menu_after_pause_read grep -Fq 'menu_after_pause=present' "$tmp/ev/close_bar-sem.txt"
FRAMES_CYCLE=2; fc=0; guard_reset; rm -f "$tmp/ev/close_bar-sem.txt"; ( out="$tmp/ev"; close_bar ) >/dev/null 2>&1
t close_bar_probe_blinking_frames_two_distinct grep -Fq 'frames_distinct=2 of 6' "$tmp/ev/close_bar-sem.txt"
t close_bar_probe_blinking_frames_verdict_a grep -Fq 'verdict: the app keeps painting' "$tmp/ev/close_bar-sem.txt"
unset -f wl_frame
printf 'hello-from-b-1\nReact with \U0001F44D\n' >"$SEMTREE"; rm -f "$tmp/ev/close_bar-sem.txt"; guard_reset; ( out="$tmp/ev"; close_bar ) >/dev/null 2>&1
t close_bar_ok_writes_no_evidence test ! -e "$tmp/ev/close_bar-sem.txt"
printf 'hello-from-b-1\nReact\nReact with \U0001F44D\n' >"$SEMTREE"; guard_reset; ( out="$tmp/ev"; close_bar ) >/dev/null 2>&1
printf 'hello-from-b-1\nРеакция\n' >"$SEMTREE"; guard_reset; ( out="$tmp/ev"; close_bar ) >/dev/null 2>&1
t close_bar_ru_menu_escapes test "$(grep -c 'input key Escape' "$SEMLOG")" = 2
# a closed menu the tree still holds (the Linux bridge keeps the subtree for a while): no Escape, no failure while it leaves
# within the named wait; it is read again once a second until then. The stub's tree loses the node on the 3rd sleep.
printf 'hello-from-b-1\nReact\nReact with 👍\n' >"$SEMTREE"; guard_reset; : >"$tmp/nsleep"
( WL_TREE_SETTLE_CAP=30; sleep() { echo x >>"$tmp/nsleep"; [ "$(wc -l <"$tmp/nsleep")" -lt 3 ] || printf 'hello-from-b-1\nReact with 👍\n' >"$SEMTREE"; }; out="$tmp/ev"; close_bar ) >/dev/null 2>&1; cbrc=$?
t close_bar_stale_node_leaves_no_escape test "$(grep -c 'input key Escape' "$SEMLOG")" = 0
t close_bar_stale_node_leaves_no_failure test "$cbrc" = 0 -a ! -e "$tmp/failed"
t close_bar_stale_node_read_until_gone test "$(grep -c "^has " "$SEMLOG")" = 4
# a node that never leaves: the wait is bounded by the named cap, then the old path (two Escapes) and a failure that names the cap
printf 'hello-from-b-1\nReact\nReact with 👍\n' >"$SEMTREE"; guard_reset
( WL_TREE_SETTLE_CAP=1; sleep() { command sleep 0.6; }; out="$tmp/ev"; close_bar ) >/dev/null 2>&1; cbrc=$?
t close_bar_stuck_node_fails_after_cap test "$cbrc" = 7
t close_bar_stuck_node_failure_names_cap failed_with "close_bar_tree_settle=1s"
t close_bar_stuck_node_then_two_escapes test "$(grep -c 'input key Escape' "$SEMLOG")" = 2
# a tree that cannot be read during the wait fails the step with the reason, no Escape
printf 'hello-from-b-1\nReact\n' >"$SEMTREE"; guard_reset
( WL_TREE_SETTLE_CAP=30; SEM_DOWN=1; export SEM_DOWN; out="$tmp/ev"; close_bar ) >/dev/null 2>&1; cbrc=$?
t close_bar_unreadable_tree_in_wait_fails test "$cbrc" = 7
t close_bar_unreadable_tree_in_wait_no_escape test "$(grep -c 'input key Escape' "$SEMLOG")" = 0
# the menu closes on the first Escape: one Escape, no failure
printf 'hello-from-b-1\nReact\nReact with 👍\n' >"$SEMTREE"; guard_reset
( wl_input() { printf 'input %s\n' "$*" >>"$SEMLOG"; [ "$1" != type ] || cat >/dev/null; printf 'hello-from-b-1\nReact with 👍\n' >"$SEMTREE"; }; close_bar ) >/dev/null 2>&1; cbrc=$?
t close_bar_menu_closes_after_one_escape test "$(grep -c 'input key Escape' "$SEMLOG")" = 1
t close_bar_menu_closes_no_failure test "$cbrc" = 0 -a ! -e "$tmp/failed"
printf 'hello-from-b-1\nReact with 👍\nReact with ❤\n' >"$SEMTREE"; guard_reset; ( out="$tmp/ev"; close_bar ) >/dev/null 2>&1; cbrc=$?
t close_bar_hover_bar_only_no_escape test "$(grep -c 'input key Escape' "$SEMLOG")" = 0
t close_bar_hover_bar_only_no_failure test "$cbrc" = 0 -a ! -e "$tmp/failed"
printf 'hello-from-b-1\n' >"$SEMTREE"; guard_reset; ( out="$tmp/ev"; close_bar ) >/dev/null 2>&1
t close_bar_closed_menu_no_escape test "$(grep -c 'input key Escape' "$SEMLOG")" = 0
guard_reset; ( out="$tmp/ev"; SEM_DOWN=1 close_bar ) >/dev/null 2>&1
t close_bar_down_fails_step failed_with "close_bar: accessibility tree unavailable"
t close_bar_no_frame_helper_called frame_guard_clean
# ---- the repeat room check: a clean count in another room's composer counted ok in the run of
# 30.11 (lines 8-20 landed in lite-125239, every one read 12), so the counter verdict stands only
# when the same tree names the run's room. Pure classes first, then the harness with a foreign room.
t room_line_green_own_room test "$(g_room_line_class ok scn-041421 scn-041421)" = ok
t room_line_garbled_prefix_ok test "$(g_room_line_class ok '$сп-041421' scn-041421)" = ok
t room_line_red_foreign_room test "$(g_room_line_class ok lite-125239 scn-041421)" = wrongroom
t room_line_red_foreign_digits_close test "$(g_room_line_class ok scn-0414211 scn-041421)" = wrongroom
t room_line_red_empty_header test "$(g_room_line_class ok "" scn-041421)" = wrongroom
t room_line_counter_verdict_untouched test "$(g_room_line_class lost lite-125239 scn-041421)" = lost
t room_line_truncated_untouched test "$(g_room_line_class truncated "" scn-041421)" = truncated
TREE='сообщение... lite-125239'; r_out="$(run_rs 12 12)"; unset TREE
t wrongroom_red_set test "$r_out" = "REPEAT: n=2 ok=0 truncated=0 wrongroom=2"
t wrongroom_rows_red test "$(grep -c 'r_p2_0[12] FAIL' "$tmp/rrows")" = 2
t wrongroom_row_names_rooms test -n "$(grep 'the tree shows another room' "$tmp/rrows")"
t wrongroom_nothing_typed test "$(grep -cE 'ctrl\+a|^type$' "$tmp/rb")" = 0
t wrongroom_set_reopened test "$(grep -c reopen "$tmp/rb")" = 2
r_out="$(run_rs 12 12)"
t rightroom_set_unchanged test "$r_out" = "REPEAT: n=2 ok=2 truncated=0"
# the room read is the tree: the chat list (search field) and a view without a composer are not the run room either
TREE='поиск комнат чаты scn-042421 сообщение'; r_out="$(run_rs 12 12)"; unset TREE
t listview_red_set test "$r_out" = "REPEAT: n=2 ok=0 truncated=0 wrongroom=2"
t listview_row_names_list test -n "$(grep 'the tree shows the chat list' "$tmp/rrows")"
TREE='чаты scn-042421'; r_out="$(run_rs 12 12)"; unset TREE
t nochat_red_set test "$r_out" = "REPEAT: n=2 ok=0 truncated=0 wrongroom=2"
t nochat_row_names_no_open_chat test -n "$(grep 'the tree shows no open chat' "$tmp/rrows")"
t room_of_no_frame_helper_called frame_guard_clean
# ---- the pid comes from the app instance running NOW: app_start rewrites app.pid on every start, every read takes it
# at call time, so after a restart the new pid is passed (never the first instance's)
guard_reset; : >"$tmp/semtree"
printf 111 >"$tmp/run/app.pid"; ( sem_has "x" ) >/dev/null 2>&1
printf 222 >"$tmp/run/app.pid"; ( sem_has "x" ) >/dev/null 2>&1
t pid_first_instance_passed test -n "$(sed -n 1p "$SEMLOG" | grep -- '--pid 111 ')"
t pid_after_restart_is_the_new_one test -n "$(sed -n 2p "$SEMLOG" | grep -- '--pid 222 ')"
# ---- tree_read: ONE walk per read, and every read logs its duration and node count ("tree_read ms=<n> nodes=<n>"), so a
# read that grows with the chat shows in the next scenario log; a failed read logs rc and fails the step
tr_run() { # prints the say lines, then the SEMLOG line count
  guard_reset; : >"$tmp/said"
  ( say() { printf '%s\n' "$*" >>"$tmp/said"; }; tree_read st; echo "txt=$(printf '%s' "$tree_txt" | tr '\n' '|')" >>"$tmp/said" ) >/dev/null 2>&1
}
printf 'Чат One\nhello\nthird\n' >"$SEMTREE"; tr_run
t treeread_logs_ms_and_nodes test -n "$(grep -E '^tree_read ms=[0-9]+ nodes=3$' "$tmp/said")"
t treeread_lowercases_the_text test -n "$(grep -F 'txt=чат one|hello|third' "$tmp/said")"
t treeread_is_one_walk test "$(wc -l <"$SEMLOG")" = 1
guard_reset; : >"$tmp/said"; ( export SEM_DOWN=1; say() { printf '%s\n' "$*" >>"$tmp/said"; }; tree_read st ) >/dev/null 2>&1
t treeread_failure_logged_with_rc test -n "$(grep -E '^tree_read ms=[0-9]+ nodes=0 rc=2$' "$tmp/said")"
t treeread_failure_fails_step failed_with "st: accessibility tree unavailable (rc 2)"
# ---- a timeout (rc 124) of the tree read is read ONE more time; other failures are not retried
tr_slow() { # $1 SEM_SLOW (first n calls hang), $2 SEM_DOWN or empty; says into $tmp/said, calls = lines of SEMLOG
  guard_reset; : >"$tmp/said"
  ( export WL_SEMANTICS_TIMEOUT=1 WL_TREE_RETRY_PAUSE=0 SEM_SLOW="$1" ${2:+SEM_DOWN=1}
    say() { printf '%s\n' "$*" >>"$tmp/said"; }; tree_read st; echo "txt=$(printf '%s' "$tree_txt" | tr '\n' '|')" >>"$tmp/said" ) >/dev/null 2>&1
  trs=$?
}
printf 'Чат One\nhello\n' >"$SEMTREE"; tr_slow 1
t treeretry_timeout_then_ok_continues test "$trs" = 0
t treeretry_timeout_then_ok_two_calls test "$(wc -l <"$SEMLOG")" = 2
t treeretry_timeout_then_ok_tree_kept test -n "$(grep -F 'txt=чат one|hello' "$tmp/said")"
t treeretry_timeout_then_ok_logs_retry test -n "$(grep -E '^tree_read ms=[0-9]+ nodes=0 rc=124 retry$' "$tmp/said")"
t treeretry_timeout_then_ok_logs_nodes_after_retry test "$(grep -n -E 'rc=124 retry|^tree_read ms=[0-9]+ nodes=2$' "$tmp/said" | cut -d: -f1 | tr '\n' ' ')" = "1 2 "
tr_slow 2
t treeretry_two_timeouts_fail test "$trs" = 7
t treeretry_two_timeouts_phrase failed_with "st: accessibility tree unavailable (rc 124): the tree read did not answer within 1s"
t treeretry_two_timeouts_exactly_two_calls test "$(wc -l <"$SEMLOG")" = 2
tr_slow 0 down
t treeretry_rc2_fails_step test "$trs" = 7
t treeretry_rc2_phrase failed_with "st: accessibility tree unavailable (rc 2)"
t treeretry_rc2_one_call test "$(wc -l <"$SEMLOG")" = 1
cf_slow() { guard_reset; SEM_FOCUS=yes WL_SEMANTICS_TIMEOUT=1 WL_TREE_RETRY_PAUSE=0 SEM_SLOW="$1" composer_focused; cfs=$?; }
cf_slow 1
t composer_retry_timeout_then_ok_rc0 test "$cfs" = 0
t composer_retry_timeout_then_ok_two_calls test "$(wc -l <"$SEMLOG")" = 2
cf_slow 2
t composer_retry_two_timeouts_rc2 test "$cfs" = 2
t composer_retry_two_timeouts_phrase test -n "$(printf '%s' "$composer_why" | grep -F 'accessibility tree unavailable (rc 124)')"
t composer_retry_two_timeouts_two_calls test "$(wc -l <"$SEMLOG")" = 2
# ---- stall_dump: at the FIRST rc 124 of a tree read a dump of the app's threads is written (measuring tool only)
sd_tmp="$tmp/sd"; mkdir -p "$sd_tmp/bin" "$sd_tmp/nogdb" "$sd_tmp/run" "$sd_tmp/badbin"
for c in bash cat cut date timeout python3 env sleep basename grep wc tr mkdir rm dirname ls head tail sed seq; do
  p="$(command -v $c)"; [ -n "$p" ] && ln -sf "$p" "$sd_tmp/nogdb/$c"; done
printf '#!/bin/sh\necho "STUBGDB $*"\nexit 0\n' >"$sd_tmp/bin/gdb"
printf '#!/bin/sh\necho "ptrace: Operation not permitted"\nexit 1\n' >"$sd_tmp/badbin/gdb"
chmod +x "$sd_tmp/bin/gdb" "$sd_tmp/badbin/gdb"
command sleep 300 & sd_app=$!
printf '%s' "$sd_app" >"$sd_tmp/run/app.pid"
printf 'Чат One\nhello\n' >"$SEMTREE"
sd_run() { # $1 SEM_SLOW, $2 PATH prefix dir or "-" for the stackless PATH, $3 reads, rest env; says into $tmp/said
  local slow="$1" pdir="$2" reads="${3:-1}"; shift 3
  guard_reset; : >"$tmp/said"; mkdir -p "$sd_tmp/out"; rm -f "$sd_tmp"/out/stall-*
  ( out="$sd_tmp/out"; STAND_WL_RUN="$sd_tmp/run"; stall_dumps=0
    export WL_SEMANTICS_TIMEOUT=1 WL_TREE_RETRY_PAUSE=0 SEM_SLOW="$slow" "$@"
    if [ "$pdir" = - ]; then PATH="$sd_tmp/nogdb"; else PATH="$pdir:$PATH"; fi
    say() { printf '%s\n' "$*" >>"$tmp/said"; }
    for i in $(seq "$reads"); do : >"$SEMLOG"; tree_read st; done ) >/dev/null 2>&1
  sdrc=$?
}
sd_files() { ls "$sd_tmp/out" 2>/dev/null | grep -c '^stall-'; }
sd_run 1 "$sd_tmp/bin" 1 WL_STALL_DUMP=1
t stalldump_slow_rc0 test "$sdrc" = 0
t stalldump_one_file test "$(sd_files)" = 1
t stalldump_file_named_step_1 test -f "$sd_tmp/out/stall-st-1.txt"
t stalldump_file_has_pid grep -Fq "pid=$sd_app" "$sd_tmp/out/stall-st-1.txt"
t stalldump_file_has_thread_wchan grep -Eq "^tid [0-9]+ comm=.* state=[A-Z] wchan=" "$sd_tmp/out/stall-st-1.txt"
t stalldump_file_has_stack_tool_output grep -Fq "STUBGDB -p $sd_app -batch -nx" "$sd_tmp/out/stall-st-1.txt"
t stalldump_file_asks_all_threads grep -Fq "thread apply all bt 40" "$sd_tmp/out/stall-st-1.txt"
t stalldump_log_gdb grep -Eq '^stall_dump step=st file=stall-st-1.txt stack=gdb$' "$tmp/said"
sd_run 1 - 1 WL_STALL_DUMP=1
t stalldump_nogdb_rc0_retry_ok test "$sdrc" = 0
t stalldump_nogdb_file grep -Fq "no stack tool" "$sd_tmp/out/stall-st-1.txt"
t stalldump_nogdb_log grep -Eq 'stall_dump step=st file=stall-st-1.txt stack=none$' "$tmp/said"
t stalldump_nogdb_retry_tree_read grep -Eq '^tree_read ms=[0-9]+ nodes=2$' "$tmp/said"
sd_run 0 "$sd_tmp/bin" 1 WL_STALL_DUMP=1
t stalldump_no_stall_no_file test "$(sd_files)" = 0
sd_run 1 "$sd_tmp/bin" 1 WL_STALL_DUMP=0
t stalldump_switch_off_no_file test "$(sd_files)" = 0
t stalldump_switch_off_rc0 test "$sdrc" = 0
sd_run 1 "$sd_tmp/bin" 5 WL_STALL_DUMP=1
t stalldump_cap_three_files test "$(sd_files)" = 3
sd_run 1 "$sd_tmp/badbin" 1 WL_STALL_DUMP=1
t stalldump_badgdb_text_kept grep -Fq "ptrace: Operation not permitted" "$sd_tmp/out/stall-st-1.txt"
t stalldump_badgdb_result_unchanged test "$sdrc" = 0
t stalldump_badgdb_tree_kept grep -Eq '^tree_read ms=[0-9]+ nodes=2$' "$tmp/said"
# two timeouts: the dump is taken on the first only, and the step still fails as before
sd_run 2 "$sd_tmp/bin" 1 WL_STALL_DUMP=1
t stalldump_two_timeouts_one_file test "$(sd_files)" = 1
t stalldump_two_timeouts_still_fail test "$sdrc" = 7
# composer_focused: first rc 124 dumps too
guard_reset; mkdir -p "$sd_tmp/out"; rm -f "$sd_tmp"/out/stall-*
( out="$sd_tmp/out"; STAND_WL_RUN="$sd_tmp/run"; stall_dumps=0; PATH="$sd_tmp/bin:$PATH"; say() { :; }
  SEM_FOCUS=yes WL_STALL_DUMP=1 WL_SEMANTICS_TIMEOUT=1 WL_TREE_RETRY_PAUSE=0 SEM_SLOW=1 composer_focused ) >/dev/null 2>&1
t stalldump_composer_one_file test -f "$sd_tmp/out/stall-composer-1.txt"
# crash_dump: the app process is gone (the 06.12 repeat crash, main thread in do_coredump): coredumpctl info of that pid
# goes to crash-<pid>.txt, polled until it names a Signal; nothing while the process lives
mkdir -p "$sd_tmp/cdbin" "$sd_tmp/cdnone"
printf '#!/bin/sh\nn=$(cat "%s/cdn" 2>/dev/null || echo 0); n=$((n+1)); echo $n >"%s/cdn"\n[ "$n" -ge 2 ] && { echo "STUBCORE $*"; echo "Signal: 11 (SEGV)"; exit 0; }\necho "No match found."; exit 1\n' "$sd_tmp" "$sd_tmp" >"$sd_tmp/cdbin/coredumpctl"
chmod +x "$sd_tmp/cdbin/coredumpctl"
for c in date cat timeout sleep basename; do ln -sf "$(command -v $c)" "$sd_tmp/cdnone/$c"; done
cd_run() { # $1 PATH prefix (or "-" for no coredumpctl); says into $tmp/said
  : >"$tmp/said"; rm -f "$sd_tmp"/out/crash-* "$sd_tmp/cdn"
  ( out="$sd_tmp/out"; STAND_WL_RUN="$sd_tmp/run"; WL_CRASH_WAIT=3; STAND_WL_PARENT="${cd_parent:-}"
    if [ "$1" = - ]; then PATH="$sd_tmp/cdnone"; else PATH="$1:$PATH"; fi
    say() { printf '%s\n' "$*" >>"$tmp/said"; }; sleep() { :; }
    crash_dump; crash_dump ) >/dev/null 2>&1
  cdrc=$?
}
cd_run "$sd_tmp/cdbin"
t crashdump_alive_no_file test "$(ls "$sd_tmp/out" | grep -c '^crash-')" = 0
t crashdump_alive_no_coredumpctl_call test ! -e "$sd_tmp/cdn"
kill "$sd_app" 2>/dev/null; wait "$sd_app" 2>/dev/null
cd_run "$sd_tmp/cdbin"
t crashdump_dead_rc0 test "$cdrc" = 0
t crashdump_dead_file_named_pid test -f "$sd_tmp/out/crash-$sd_app.txt"
t crashdump_dead_has_info_of_pid grep -Fq "STUBCORE info $sd_app --no-pager" "$sd_tmp/out/crash-$sd_app.txt"
t crashdump_dead_polls_until_signal grep -Fq "Signal: 11 (SEGV)" "$sd_tmp/out/crash-$sd_app.txt"
t crashdump_dead_once_per_pid test "$(cat "$sd_tmp/cdn")" = 2
t crashdump_dead_log_line grep -Eq "^crash_dump pid=$sd_app file=crash-$sd_app.txt$" "$tmp/said"
# the session around the app: parent display socket and nested sway, so a dead session reads as environment
python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$sd_tmp/parent.sock"
command sleep 300 & cd_sway=$!; echo "$cd_sway" >"$sd_tmp/run/sway.pid"
cd_parent="$sd_tmp/parent.sock" cd_run "$sd_tmp/cdbin"
t crashdump_session_parent_present grep -Fxq "parent_socket=present" "$sd_tmp/out/crash-$sd_app.txt"
t crashdump_session_sway_alive grep -Fxq "nested_sway=alive" "$sd_tmp/out/crash-$sd_app.txt"
kill "$cd_sway" 2>/dev/null; wait "$cd_sway" 2>/dev/null; rm -f "$sd_tmp/parent.sock"
cd_parent="$sd_tmp/parent.sock" cd_run "$sd_tmp/cdbin"
t crashdump_session_parent_gone grep -Fxq "parent_socket=gone" "$sd_tmp/out/crash-$sd_app.txt"
t crashdump_session_sway_gone grep -Fxq "nested_sway=gone" "$sd_tmp/out/crash-$sd_app.txt"
rm -f "$sd_tmp/run/sway.pid"
cd_run -
t crashdump_no_tool_says_so grep -Fq "no coredumpctl on this host" "$sd_tmp/out/crash-$sd_app.txt"
t crashdump_no_tool_rc0 test "$cdrc" = 0
# ---- B's chip arrives by sync: chip_wait reads the tree again until the wanted state shows (bounded), a state that
# never shows is rc 1 after exactly WL_CHIP_TRIES reads. The tree is scripted: line N of $tmp/cq is read N.
w=hello-from-b-180737
cw_run() { # $1 side $2 wanted; $@ rest = scripted trees (file lines, \n escaped as |); prints "rc=.. reads=.. state=.."
  local side="$1" want="$2"; shift 2
  ( printf '%s\n' "$@" >"$tmp/cq"; : >"$tmp/cqn"
    tree_read() { local i; i=$(( $(cat "$tmp/cqn") + 1 )); printf '%s\n' "$i" >"$tmp/cqn"
      tree_txt="$(sed -n "${i}p;" "$tmp/cq" | tr '|' '\n')"; [ -n "$tree_txt" ] || tree_txt="$(tail -n1 "$tmp/cq" | tr '|' '\n')"; }
    with_b() { "$@"; }; sleep() { :; }
    chip_wait "$side" "$want" "$w" st; rc=$?
    echo "rc=$rc reads=$(cat "$tmp/cqn") state=$(g_chip_state "$chip_tree" "$w")" )
}
t chipwait_chip_arrives_late_is_read_again test "$(cw_run b chip "$w|14:02" "$w|14:02" "$w|👍 - 1 reaction - tap to toggle")" = "rc=0 reads=3 state=chip"
t chipwait_chip_first_read_one_read test "$(cw_run a chip "$w|👍 - 1 reaction - tap to toggle")" = "rc=0 reads=1 state=chip"
t chipwait_never_arrives_bounded_rc1 test "$(WL_CHIP_TRIES=4 cw_run b chip "$w|14:02")" = "rc=1 reads=4 state=none"
t chipwait_removal_waits_for_none test "$(cw_run b none "$w|👍 - 1 reaction - tap to toggle" "$w|14:02")" = "rc=0 reads=2 state=none"
# the unreadable tree still fails the step through tree_read itself (not swallowed here)
# ---- r_room_read: a tree with no open chat is read again; a dead B process fails the step instead of wrongroom
rr_run() { # $1 pid-file content (empty = none); prints "hr|reads" or the failure
  guard_reset; rm -f "$tmp/rrn"; : >"$tmp/rrn"
  ( runB="$tmp/runb"; mkdir -p "$runB"; rm -f "$runB/app.pid"; [ -n "$1" ] && printf '%s' "$1" >"$runB/app.pid"
    room=scn-042421
    tree_read() { local i; i=$(( $(cat "$tmp/rrn") + 1 )); printf '%s\n' "$i" >"$tmp/rrn"
      if [ "$i" -ge "${CHAT_AT:-99}" ]; then tree_txt='сообщение... scn-042421'; else tree_txt='чаты scn-042421'; fi; }
    with_b() { "$@"; }; sleep() { :; }
    r_room_read repeat; echo "$hr|$(cat "$tmp/rrn")" )
}
t roomread_tree_rebuilding_then_chat_is_not_wrongroom test "$(CHAT_AT=3 rr_run '')" = "scn-042421|3"
t roomread_never_a_chat_gives_up_after_the_bound test "$(WL_R_TREE_TRIES=3 rr_run '')" = "no open chat|3"
dead=2999999; while [ -d "/proc/$dead" ]; do dead=$((dead + 1)); done
rr_run "$dead" >/dev/null 2>&1; rc=$?
t roomread_dead_b_process_fails_step test "$rc" = 7
t roomread_dead_b_process_reason failed_with "side B's app process $dead is gone"
t roomread_live_b_process_does_not_fail test "$(WL_R_TREE_TRIES=2 rr_run "$$")" = "no open chat|2"
t chip_room_no_frame_helper_called frame_guard_clean
# ---- reaction chip, from the tree text (sem_text, lower case): the chip node's label is "<tooltip> - N reactions - tap to
# toggle" (message_bubble.dart:4025-4036; intl_en.arb:1337/1120, intl_ru.arb:966/1120). The quick-reaction entries
# "React with X" / "Реагировать: X" are NOT a chip.
w=hello-from-b-180737
cs() { g_chip_state "$1" "$w"; }
tB0="$(printf 'hello-from-b-180737\n14:02')"; tB1="$(printf 'hello-from-b-180737\n👍 - 1 reaction - tap to toggle · you')"
tR1="$(printf 'hello-from-b-180737\n👍 - 2 реакции - нажмите на реакцию, чтобы переключить')"
tM="$(printf 'hello-from-b-180737\nreact with 👍\nреагировать: ❤')"
t chip_state_none test "$(cs "$tB0")" = none
t chip_state_chip_en test "$(cs "$tB1")" = chip
t chip_state_chip_ru test "$(cs "$tR1")" = chip
t chip_state_menu_entries_are_not_a_chip test "$(cs "$tM")" = none
t chip_state_notext test "$(g_chip_state "$tB1" qqqzzzxx)" = notext
t chip_state_token_case_insensitive test "$(g_chip_state "$tB1" Hello-From-B-180737)" = chip
t g2_both_green_trees test "$(g_both_verdict "$(cs "$tB0")" "$(cs "$tB1")" "$(cs "$tB0")" "$(cs "$tR1")" | cut -c1-5)" = GREEN
t g2_both_red_no_change test "$(g_both_verdict none none none none | cut -c1-3)" = RED
t g2_both_red_one_side test "$(g_both_verdict none chip none none | cut -c1-3)" = RED
t g2_both_blocked_chip_before test "$(g_both_verdict chip chip none chip | cut -c1-7)" = BLOCKED
t g2_both_blocked_chip_before_b_only test "$(g_both_verdict none chip chip chip | cut -c1-7)" = BLOCKED
t g2_both_blocked_chip_before_b_stays test "$(g_both_verdict none none chip none | cut -c1-7)" = BLOCKED
t g2_both_blocked_no_text test "$(g_both_verdict none none none notext | cut -c1-7)" = BLOCKED
# revoke: chip gone, no new stub bubble, count not grown, redaction on the wire
tRv="$(printf 'hello-from-b-180737\nсообщение удалено')"
dl=$(( $(g_deleted_marks "$tRv") - $(g_deleted_marks "$tB0") ))
rv="$(g_revoke_verdict none "$(cs "$tB1")" "$dl" 1 2 1)"
t revoke_red_tree_with_chip_and_stub test "${rv%%:*}" = RED
t revoke_names_deleted_bubble test -n "$(printf '%s' "$rv" | grep 'Сообщение удалено')"
t revoke_names_chip_still_on_b test -n "$(printf '%s' "$rv" | grep 'chip still on B')"
t revoke_green_clean test "$(g_revoke_verdict none none 0 1 1 1 | cut -c1-5)" = GREEN
t revoke_red_new_bubble_only test "$(g_revoke_verdict none none 1 1 1 1 | cut -c1-3)" = RED
t revoke_red_count_grew test "$(g_revoke_verdict none none 0 1 2 1 | cut -c1-3)" = RED
t revoke_red_chip_stays test "$(g_revoke_verdict chip none 0 1 1 1 | cut -c1-3)" = RED
t revoke_red_no_redaction test "$(g_revoke_verdict none none 0 1 1 0 | cut -c1-3)" = RED
# ---- B's chat list, from the tree text: the room's name (its run id digits) among the list rows ----
lt_yes='чаты (1) scn-210504 пока нет сообщений'; lt_no='чаты (0) пока нет чатов'
t b_list_green_tree g_room_listed "$lt_yes" scn-210504
t b_list_red_without_room not g_room_listed "$lt_no" scn-210504
t b_list_red_other_room not g_room_listed "$lt_yes" scn-999999
t b_list_garbled_prefix g_room_listed 'чаты (1) $сп-210504 пока нет сообщений' scn-210504
t b_list_regex_is_digits_bounded test "$(g_room_re scn-210504)" = '(^|[^0-9])210504([^0-9]|$)'
t b_list_foreign_longer_digits_not_matched not g_room_listed 'чаты $сп-2105041 x' scn-210504
t b_list_cyrillic_prefix_own_digits g_room_listed 'чаты $сп-210504' scn-210504
# ---- delete gate verdicts (lower-case tree texts) ----
dA0="чаты del-1 привет"; dB0="del-1 привет"; dA1="чаты сообщение удалено привет"; dB1="сообщение удалено привет"
dv() { case "$(g_delete_verdict "$dA0" "$dB0" "$1" "$2" del-1 "$3" "$4" api)" in "$5"*) return 0 ;; *) return 1 ;; esac; }
t del_green dv "$dA1" "$dB1" 2 1 GREEN
t del_green_row_has_numbers test -n "$(g_delete_verdict "$dA0" "$dB0" "$dA1" "$dB1" del-1 2 1 api | grep -F "count 2 -> 1")"
t del_green_3_to_2 dv "$dA1" "$dB1" 3 2 GREEN
t del_red_count_same dv "$dA1" "$dB1" 2 2 RED
t del_red_count_same_row_has_numbers test -n "$(g_delete_verdict "$dA0" "$dB0" "$dA1" "$dB1" del-1 2 2 api | grep -F "2 -> 2")"
t del_red_count_two_to_zero dv "$dA1" "$dB1" 2 0 RED
t del_green_en dv "чаты message removed" "message removed" 3 2 GREEN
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
# keep (judged on A only, default settings): text must stay on A and the deleted-by-sender cross node count on A must grow
kv() { case "$(g_delete_keep_verdict "$dA0" "$dB0" "$1" "$2" del-1 "$3" "$4" api)" in "$5"*) return 0 ;; *) return 1 ;; esac; }
t keep_green kv "$dA0" "$dB0" 0 1 GREEN
t keep_green_row_names_mode test -n "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 0 1 api | grep -F 'mode keep')"
t keep_green_row_names_cross test -n "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 0 1 api | grep -F 'crosses 0 -> 1')"
t keep_red_text_kept_but_no_cross kv "$dA0" "$dB0" 0 0 RED
t keep_red_no_cross_row_has_numbers test -n "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 5 5 api | grep -F 'crosses 5 -> 5')"
t keep_red_text_erased_on_a kv "$dA1" "$dB0" 0 1 RED
t keep_green_b_erased_not_judged kv "$dA0" "$dB1" 0 1 GREEN   # B has Allow erase on
t keep_red_cross_shrank kv "$dA0" "$dB0" 1 0 RED
t keep_blocked_cross_unread kv "$dA0" "$dB0" "" 1 BLOCKED
t keep_blocked_cross_not_number kv "$dA0" "$dB0" 0 x BLOCKED
t keep_blocked_never_on_a test "$(g_delete_keep_verdict "чаты" "$dB0" "$dA0" "$dB0" del-1 0 1 api | cut -c1-7)" = BLOCKED
t keep_blocked_never_on_b test "$(g_delete_keep_verdict "$dA0" "чаты" "$dA0" "$dB0" del-1 0 1 api | cut -c1-7)" = BLOCKED
t keep_red_stub_with_text_and_cross test "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0 сообщение удалено" "$dB0" del-1 0 1 api | cut -c1-3)" = RED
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
t script_no_allowerase_write_for_b test -z "$(grep -n 'allowErase' "$gates_src" | grep -i 'homeB')"
t script_allowerase_only_in_a_pass test "$(grep -c 'flutter.allowErase' "$gates_src")" = 1
t script_a_pass_writes_to_homeA test -n "$(grep -B3 'flutter.allowErase' "$gates_src" | grep -F 'homeA')"
# the deleted-by-sender cross and the removed stub are counted in the tree text (message_bubble.dart:2612-2620, :3307)
t cross_count_ru test "$(g_deleted_cross_count "$(printf 'привет\nотправитель удалил это у себя\nещё\nотправитель удалил это у себя')")" = 2
t cross_count_en test "$(g_deleted_cross_count "$(printf 'hi\nthe sender deleted this on their side')")" = 1
t cross_count_none_zero test "$(g_deleted_cross_count "$(printf 'привет\nсообщение удалено')")" = 0
t cross_not_a_stub test "$(g_deleted_marks "$(printf 'привет\nотправитель удалил это у себя')")" = 0
t marks_ru_stub_counted test "$(g_deleted_marks "$(printf 'x\nсообщение удалено')")" = 1
t marks_en_removed_counted test "$(g_deleted_marks "$(printf 'x\nmessage removed')")" = 1
t marks_en_deleted_counted test "$(g_deleted_marks "$(printf 'x\nmessage removed')")" = 1
t marks_unrelated_tree_zero test "$(g_deleted_marks "$(printf 'x\nпривет')")" = 0
t marks_counts_lines test "$(g_deleted_marks "$(printf 'x\nсообщение удалено\nсообщение удалено')")" = 2
t keep_into_verdict_cross_green test "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 "$(g_deleted_cross_count "$dA0")" "$(g_deleted_cross_count "$dA0
отправитель удалил это у себя")" api | cut -c1-5)" = GREEN
t keep_into_verdict_red_without_cross test "$(g_delete_keep_verdict "$dA0" "$dB0" "$dA0" "$dB0" del-1 "$(g_deleted_cross_count "$dA0")" "$(g_deleted_cross_count "$dA0")" api | cut -c1-3)" = RED
t tree_checks_no_frame_helper_called frame_guard_clean
# ---- ui_login: never types without a fresh tree showing the form (the real wrappers, the tree from the stub) ----
if [ "${WL_TEST_MUTATE:-0}" = 1 ]; then sed -i "s/\[ \"\$st\" = form \] || return 1/:/" "$tmp/wrap.sh"; . "$tmp/wrap.sh"; fi
FORM='вход в barechat имя пользователя'; LIST='поиск комнат чаты'; CHAT='сообщение отправить'
# the trees come from the queue $@ of login_run (the last one repeats): each shot (the evidence frame) advances the
# tree the stub serves; wl_input records its calls. The run is a subshell: a failed step (`fail`) ends it.
login_run() {
  local r
  r="$(
    frames=("$@"); fi=0; : >"$tmp/calls"; : >"$SEMLOG"; WL_HS_URL=http://x; out="$tmp"
    shot() { printf '%s\n' "${frames[$(( fi < ${#frames[@]} ? fi : ${#frames[@]} - 1 ))]}" >"$SEMTREE"; fi=$((fi + 1)); }
    sleep() { :; }
    pw_of() { echo pw; }
    wl_input() { printf '%s %s\n' "$1" "${2:-}" >>"$tmp/calls"; [ "$1" = type ] && cat >/dev/null; return 0; }
    ui_login u1 st; lrc=$?
    echo "$(grep -c '^type ' "$tmp/calls") $lrc"
  )"
  ntype="${r% *}"; lrc="${r#* }"; calls="$(cat "$tmp/calls")"
}
guard_reset
login_run "$FORM" "$LIST"
t login_form_seen_types test "$ntype" = 3 -a "$lrc" = 0
t login_presses_return test -n "$(printf '%s' "$calls" | grep '^key Return')"
login_run "$FORM" "$CHAT"
t login_chat_after_attempt1_no_second_typing test "$ntype" = 3 -a "$lrc" = 0
needle="$(list_needle)"
t needle_not_in_login_form test -z "$(printf '%s' "$FORM" | grep -E "$needle")"
t needle_not_in_chat_view test -z "$(printf '%s' "$CHAT" | grep -E "$needle")"
t needle_in_list test -n "$(printf '%s' "$LIST" | grep -E "$needle")"
t needle_in_search_rooms_en test -n "$(printf '%s' 'search rooms' | grep -E "$needle")"
login_run "$CHAT"
t login_chat_at_start_types_nothing test "$ntype" = 0 -a "$lrc" = 0
login_run "$LIST"
t login_list_at_start_types_nothing test "$ntype" = 0 -a "$lrc" = 0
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
# a tree that reads syncing (a chat count, no list yet) waits and then goes on
login_run "чаты (3)" "чаты (3)" "$LIST"
t login_syncing_then_ready test "$ntype" = 0 -a "$lrc" = 0
t login_every_step_asked_the_tree test -n "$(grep -c '^text ' "$SEMLOG" | grep -v '^0$')"
t login_no_frame_helper_called frame_guard_clean
# the tree is unavailable: the step FAILS with the phrase, nothing is typed
guard_reset
( export SEM_DOWN=1; frames=(x); shot() { :; }; sleep() { :; }; wl_input() { echo called >>"$tmp/calls"; [ "$1" != type ] || cat >/dev/null; }; : >"$tmp/calls"; ui_login u1 st ) >/dev/null 2>&1; udc=$?
t login_tree_down_fails_step test "$udc" = 7
t login_tree_down_phrase failed_with "st: accessibility tree unavailable (rc 2)"
t login_tree_down_nothing_typed test ! -s "$tmp/calls"
t login_tree_down_no_frame_helper frame_guard_clean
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
eval "$(grep -E "^chat_re=" "$scen_src")"
[ "${WL_TEST_MUTATE:-0}" = 1 ] && chat_re='сообщение'
CHAT_NOHINT='scn-190658 < 1 сообщ. - 2 участника q hello-from-b-190658 только что'
LIST_PREVIEW='поиск комнат все чаты scn-190658 hello-from-b-190658 4 сообщения'
# since the marker is the composer field only, the header count alone is no open chat: a chat-list row without a
# preview shows the member count too (08.12 join_a took the list for an opened chat)
t chat_marker_header_count_alone_fails test -z "$(has_all "$CHAT_NOHINT" "$chat_re && hello-from-b-190658" && echo y)"
t chat_marker_hint_alone_passes has_all "сообщение... hello-from-b-190658" "$chat_re && hello-from-b-190658"
t chat_marker_list_preview_fails test -z "$(has_all "$LIST_PREVIEW" "$chat_re && hello-from-b-190658" && echo y)"
# ---- type_send: Return is verified by the composer (a lost Return left the message unsent in 3 of 15 runs) ----
# CLEAR_AFTER = number of Returns after which the stubbed composer reads empty (0 = never); the Return count and the
# say lines are read back from files.
sed -n '/^type_send() {/,/^}/p' "$gates_src" >"$tmp/ts.sh"
sed -n '/^composer_has() /p' "$scen_src" >>"$tmp/ts.sh"
# shellcheck source=/dev/null
. "$tmp/ts.sh"
run_ts() {
  : >"$tmp/ts_ret"; : >"$tmp/ts_say"; rm -f "$tmp/failed"
  (
    composer_focus() { return 0; }
    shot() { :; }
    sleep() { :; }
    say() { printf '%s\n' "$*" >>"$tmp/ts_say"; }
    wl_input() { [ "$1" = key ] && [ "$2" = Return ] && printf 'R\n' >>"$tmp/ts_ret"; [ "$1" = type ] && cat >/dev/null; return 0; }
    composer_read() {
      local r; r="$(wc -l <"$tmp/ts_ret")"
      if [ "$CLEAR_AFTER" -gt 0 ] && [ "$r" -ge "$CLEAR_AFTER" ]; then composer_txt="сообщение..."; else composer_txt="hello-xyz"; fi
    }
    type_send "hello-xyz" g_ts
  ) </dev/null; echo $?
}
rc_a="$(CLEAR_AFTER=1 run_ts)"
t type_send_cleared_first_rc0 test "$rc_a" = 0
t type_send_cleared_first_one_return test "$(wc -l <"$tmp/ts_ret")" = 1
t type_send_cleared_first_no_say test ! -s "$tmp/ts_say"
rc_b="$(CLEAR_AFTER=2 run_ts)"
t type_send_second_return_rc0 test "$rc_b" = 0
t type_send_second_return_two_returns test "$(wc -l <"$tmp/ts_ret")" = 2
t type_send_second_return_says test "$(cat "$tmp/ts_say")" = "type_send g_ts: composer still holds the text after Return; pressing Return again"
rc_c="$(CLEAR_AFTER=0 run_ts)"
t type_send_never_cleared_fails test "$rc_c" = 7
t type_send_never_cleared_two_returns test "$(wc -l <"$tmp/ts_ret")" = 2
t type_send_never_cleared_reason failed_with "message still in the composer after Return"
# The receiver-pass BLOCKED row (server before/after) lives in the top-level script flow, not in a function, so no
# case here reaches it; it is covered by the stand run only.
# The gates lane is the Linux verdict, so its media part must run every media step the main lane runs: the large file
# and the offline send / cancelled upload too (the 08.12 verdict tables had neither). The block is cut out of
# wl_gates.sh and run with the step functions stubbed; media_on=0 skips only the chat reopening in front of them.
sed -n '/^# ---- media steps in the encrypted gates room/,/^# ---- finish ----/p' "$gates_src" >"$tmp/gm_block.sh"
gm_calls="$(
  media_on=0
  media_recv_steps() { printf 'recv '; }; media_send_steps() { printf 'send '; }
  media_send_large_steps() { printf 'large '; }; media_offline_steps() { printf 'offline '; }
  # shellcheck source=/dev/null
  . "$tmp/gm_block.sh"
)"
t gates_media_runs_every_media_step test "$gm_calls" = "recv send large offline "
kill "$srv" 2>/dev/null
if [ -n "$bad" ]; then echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; fi
echo "TEST: OK $n/$n"; exit 0
