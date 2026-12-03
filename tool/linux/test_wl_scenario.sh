#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_SCENARIO
# purpose: Offline test of wl_scenario.sh with stubs for sway, swaymsg, wtype, grim, ImageMagick,
#   tesseract, curl, the keyring and session bus, the app, the server scripts, the peer and the
#   accounts script. Frames are text files named after the step; the OCR stub prints them.
# intent: Checks the order of the blocks, that the server is stopped and started, that every
#   recorded process is gone after a failure in the middle, that the server is brought back when
#   the run dies while it is down, that the last line names the failing step, and that a password
#   is never in any argv. Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: STAND_TEST_WL_DIR points at another copy of tool/linux (default: this one); the test
#   builds a mutated copy itself when WL_TEST_MUTATE=1 (a deliberately broken scenario: the
#   stop.sh call removed), which must turn the test red. A sleep stub scales the scenario's
#   scripted pauses 100x down so the whole suite fits a 165 s command cap; wait bounds stay
#   wall-clock, so failure notes may report shorter delays than a live run.
# END_TEST_WL_SCENARIO
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; dir="${STAND_TEST_WL_DIR:-$here}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
SECRET=pw-Sekret-9f3k
RUN=123456; ROOM="scn-$RUN"
# the scenario under test lives in a copy so that it finds its own repo layout
mkdir -p "$tmp/repo/tool" "$tmp/repo/scripts"; cp -r "$dir" "$tmp/repo/tool/linux"
if [ "${WL_TEST_MUTATE:-0}" = 1 ]; then sed -i '/WL_HS_DIR\/stop.sh/d' "$tmp/repo/tool/linux/wl_scenario.sh"; fi
scn="$tmp/repo/tool/linux/wl_scenario.sh"
mkdir -p "$tmp/bin" "$tmp/hs" "$tmp/fix" "$tmp/out"; ev="$tmp/events"; : >"$ev"
# --- stubs ---
w() { cat >"$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
w sway <<S
#!/bin/sh
echo \$\$ >>"$tmp/sway.pids"
: >"\$XDG_RUNTIME_DIR/wayland-1"; : >"\$XDG_RUNTIME_DIR/sway-ipc.1.sock"
exec sleep 60
S
w swaymsg <<S
#!/bin/sh
echo "swaymsg \$*" >>"$ev"
S
w wtype <<S
#!/bin/sh
echo "wtype \$*" >>"$ev"
for a in "\$@"; do [ "\$a" = - ] && cat >>"$tmp/stdin"; done
exit 0
S
w grim <<S
#!/bin/sh
f="$tmp/fix/\$(basename "\$1" .png)"
if [ -f "\$f.late" ] && [ -f "\$f.seen" ]; then f="\$f.late"; fi
[ -f "\$f.late" ] && : >"\$f.seen"
if [ -f "\$f.search" ] && [ "\$(grep -o -F "$ROOM" "$tmp/stdin" 2>/dev/null | wc -l)" -ge "\$(cat "$tmp/search_min")" ]; then f="\$f.search"; fi
if [ -f "\$f" ]; then sed "s/@ROOM@/$ROOM/g; s/@RUN@/$RUN/g" "\$f" >"\$1"; else echo unknown-screen >"\$1"; fi
S
w magick <<'S'
#!/bin/sh
for a in "$@"; do last="$a"; done
cp "$1" "$last"
S
w identify <<'S'
#!/bin/sh
case "$*" in *'%w %h'*) echo "956 1000" ;; *) echo 1000 ;; esac
S
w tesseract <<'S'
#!/bin/sh
img="$1"; base="$2"
case "$*" in
  *tsv) i=0; : >"$base.tsv"
        for word in $(cat "$img"); do i=$((i+1)); printf '5\t1\t1\t1\t1\t1\t%s\t%s\t60\t20\t90\t%s\n' $((i*70)) $((i*30)) "$word" >>"$base.tsv"; done ;;
  *) cat "$img" ;;
esac
S
w curl <<S
#!/bin/sh
[ -e "$tmp/hs/up" ]
S
w dbus-run-session <<'S'
#!/bin/sh
shift
export DBUS_SESSION_BUS_ADDRESS=unix:path=none
exec "$@"
S
w gnome-keyring-daemon <<'S'
#!/bin/sh
cat >/dev/null
S
w app <<S
#!/bin/sh
echo \$\$ >>"$tmp/app.pids"
echo "first frame rendered"
exec sleep 60
S
w sudo <<S
#!/bin/sh
echo "sudo \$*" >>"$ev"
shift 3
exec "\$@"
S
w sleep <<S
#!/bin/sh
# offline pace: this suite runs the whole scenario dozens of times under a 165 s command cap,
# so the scripted pauses run 100x faster; wait bounds stay wall-clock and the step order is unchanged
exec /bin/sleep "\$(awk -v s="\$1" 'BEGIN{printf "%.3f", s * 0.01}')"
S
mkdir -p "$tmp/bundle"; cp "$tmp/bin/app" "$tmp/bundle/barechat"
cat >"$tmp/hs/start.sh" <<S
#!/bin/sh
echo "start.sh" >>"$ev"; [ -n "\$MATRIX_HS_TOKEN_SECRET" ] && echo "start-env secret-set" >>"$ev"
[ -f "$tmp/hs/start_delay" ] && sleep "\$(cat "$tmp/hs/start_delay")"
[ -f "$tmp/hs/start_noanswer" ] || : >"$tmp/hs/up"
[ -f "$tmp/hs/start_rc" ] && exit "\$(cat "$tmp/hs/start_rc")"
exit 0
S
cat >"$tmp/hs/stop.sh" <<S
#!/bin/sh
echo "stop.sh" >>"$ev"; rm -f "$tmp/hs/up"
S
chmod +x "$tmp/hs/"*.sh; : >"$tmp/hs/up"
cat >"$tmp/peer" <<S
#!/bin/sh
echo "peer \$*" >>"$ev"
case "\$1" in
  login) cat >>"$tmp/peer.stdin"; echo "tok-\$2-SECRETTOKEN" >"\$3"; echo "logged in" ;;
  logout) echo "logged out" ;;
  create) if [ -e "$tmp/create_fail" ]; then echo "create failed http=500"; exit 1; fi; echo '!room_x:stub.invalid' ;;
  leave) if [ -e "$tmp/leave_fail" ]; then echo "leave failed bc_lin_fixa http=500"; exit 1; fi; echo "left and forgot" ;;
  enc) echo plain ;;
  joined) echo joined ;;
  decline-old) echo "declined 5" ;;
  wait) echo "found sender=@bc_lin_fixa:stub.invalid" ;;
  ids) if [ -e "$tmp/ids_same" ] || [ \$(( \$(grep -c '^peer ids' "$ev") % 2 )) = 1 ]; then echo "ids=e1,e2"; else echo "ids=e1,e2,e3"; fi ;;
  newmsg) if [ -e "$tmp/next_replaces" ]; then echo "replaces an earlier message (edit event, no event of its own)"; exit 1; fi; echo "new event=e4" ;;
  *) echo sent ;;
esac
S
cat >"$tmp/accounts" <<S
#!/bin/sh
echo "accounts \$1 \$2" >>"$ev"
[ "\$1" = get ] && echo "$SECRET"
exit 0
S
cat >"$tmp/leftover.py" <<S
import os
open("$tmp/tags", "a").write(os.environ.get("LEFTOVER_RUN_TAG", "") + "\n")
print("LEFTOVER: none")
S
chmod +x "$tmp/peer" "$tmp/accounts"
echo 999999 >"$tmp/search_min"
# --- frame fixtures: what each frame of a good run shows ---
f() { printf '%s\n' "$2" >"$tmp/fix/$1"; }
good_fixtures() {
  f 01-start-a "вход в barechat имя пользователя"
  f 02-login-a "чаты поиск комнат"
  f 03-search-a "чаты поиск комнат"
  # the filtered list as on the real stand: the room digits are in the search field, in the
  # '1 комната соответствует' line and in the row title; the Accept button is under the row
  f 03-invite-a "чаты поиск комнат приглашения @ROOM@ 1 комната соответствует @ROOM@ принять отклонить"
  f 04-list-a "чаты поиск комнат @ROOM@ 1 комната соответствует @ROOM@ принять"
  f 05-chat-a "@ROOM@ не защищена сквозным шифрованием сообщение..."
  f 06-chat-room-state "@ROOM@ не защищена сквозным шифрованием сообщение..."
  f typed-a_to_b "сообщение hello-from-a-@RUN@"
  f 07-b-to-a "hello-from-b-@RUN@ сообщение"
  f 08-a-to-b "hello-from-a-@RUN@ сообщение"
  f typed-edit_send "сообщение to-edit-@RUN@"
  f 08c-edit-typed "сообщение to-edit-@RUN@ v1"
  f 08d-edit-a "to-edit-@RUN@ v1 сообщение"
  f typed-next_after_edit "сообщение after-edit-@RUN@"
  f 08e-next-a "to-edit-@RUN@ v1 after-edit-@RUN@ сообщение"
  f 09-restart-a "чаты поиск комнат @ROOM@"
  f 10-restart-chat "hello-from-a-@RUN@ hello-from-b-@RUN@ сообщение"
  f 11-net-down "нет сети поиск комнат"
  f 12-net-up "@ROOM@ hello-from-b-@RUN@ hello-from-a-@RUN@ сообщение..."
  f typed-send_after "сообщение after-outage-a-@RUN@"
  f 13-send-after "after-outage-a-@RUN@ сообщение"
  f 14-recv-after "after-outage-b-@RUN@ сообщение"
}
run_scn() { # run_scn <outdir>: the scenario with all stubs on PATH; prints its last line
  PATH="$tmp/bin:$PATH" WL_BUNDLE="$tmp/bundle" WL_HS_DIR="$tmp/hs" WL_HS_URL=http://stub.invalid:1 WL_SERVER_NAME=stub.invalid \
    WL_ACCOUNTS="$tmp/acc" WL_OUT="$1" STAND_WL_PARENT=parent STAND_WL_CONF="$tmp/conf" \
    WL_RUN_ID=$RUN WL_USER_A=fixa WL_USER_B=fixb WL_PEER_CMD="$tmp/peer" WL_ACCOUNTS_CMD="$tmp/accounts" WL_LEFTOVER_CHECK="$tmp/leftover.py" \
    WL_WAIT_PCT=4 WL_NET_WAIT=3 STAND_WL_SWAY_WAIT=5 STAND_WL_SETTLE=0 bash "$scn" 2>>"$tmp/stderr" | tail -1
}
n=0; bad=""
t() { local name="$1"; shift; n=$((n + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
fin() { if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi; echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; }
alive() { local p; for p in $(cat "$1" 2>/dev/null); do kill -0 "$p" 2>/dev/null && return 0; done; return 1; }
none_alive() { [ -s "$1" ] && ! alive "$1"; }

# ---- 1: a good run ----
good_fixtures
last1="$(run_scn "$tmp/out1")"
table1="$(ls -d "$tmp"/out1/scn-*/steps.tsv 2>/dev/null | head -1)"
[ -n "${WL_TEST_DEBUG:-}" ] && { echo "last1=$last1" >&2; cat "$table1" >&2; tail -5 "$tmp/stderr" >&2; }
t ok_line test "${last1%% table=*}" = "SCENARIO: OK steps=15"
t table_exists test -s "${table1:-none}"
# no login in a published table or log: the a_to_b / send_after notes carry the sender the server reported
t a_to_b_note_has_no_login bash -c '! grep -q "bc_lin_fixa" "$0" && grep -P "^a_to_b\t" "$0" | grep -q "<login>"' "$table1"
t no_login_in_table_or_log bash -c '! grep -rqE "bc_lin_fix|fixa|fixb" "$0" "$(dirname "$0")/scenario.log"' "$table1"
t checker_got_run_tag bash -c 'test "$(grep -c "^wl-" "$0")" = 2 && test "$(sort -u "$0" | wc -l)" = 1' "$tmp/tags"
order="$(cut -f1 "$table1" | tr '\n' ' ')"
t block_order test "$order" = "leftover_start start_a login_a invite_a join_a room_state b_to_a a_to_b edit next_after_edit restart_a restart_chat net_down net_up send_after recv_after leftover_end "
t every_row_ok bash -c '! cut -f2 "$0" | grep -qv OK' "$table1"
t frames_distinct bash -c 'test "$(cut -f3 "$0" | grep . | sort | uniq | wc -l)" = "$(cut -f3 "$0" | grep -c .)"' "$table1"
t stop_then_start bash -c 'grep -n "^stop.sh\|^start.sh" "$0" | cut -d: -f2 | tr "\n" " " | grep -q "^stop.sh start.sh $"' "$ev"
t server_up_after test -e "$tmp/hs/up"
t sway_gone none_alive "$tmp/sway.pids"
t app_gone none_alive "$tmp/app.pids"
t restarted_app_twice test "$(wc -l <"$tmp/app.pids")" = 2
# secrets: never in an argv (stubs log every argv), only on stdin
t secret_not_in_argv bash -c '! grep -q "$0" "$1"' "$SECRET" "$ev"
t secret_on_stdin grep -q "$SECRET" "$tmp/stdin"
# the pair is fixed and pre-existing: no register verb may ever reach the accounts script, and the named pair is the one used
t no_register_verb bash -c '! grep -q "^accounts register" "$0"' "$ev"
t fixed_pair_used bash -c 'grep -q "^accounts get fixa" "$0" && grep -q "^accounts get fixb" "$0"' "$ev"
t room_per_run grep -q "^peer create .* scn-$RUN " "$ev"
t peer_password_stdin grep -q "$SECRET" "$tmp/peer.stdin"
t no_secret_in_table bash -c '! grep -rq "$0" "$1"' "$SECRET" "$tmp/out1"
# clicks on the filtered list: the stub OCR puts word number i at x=(i*70+30)/2
click_xs="$(grep -o 'cursor set [0-9]* ' "$ev" | cut -d' ' -f3 | tr '\n' ' ')"
# join_a presses the Accept button (word 10 of 03-invite-a: x=365), not a row found by digits
t join_clicks_accept_button test "$(echo $click_xs | cut -d' ' -f2)" = 365
# opening the joined room takes the LOWEST digit match (row title, word 8 of 04-list-a: x=295), not the search field
t open_clicks_lowest_room_match test "$(echo $click_xs | cut -d' ' -f3)" = 295
t typed_a_message grep -q "hello-from-a-$RUN" "$tmp/stdin"
# tokens: none left in the run dir, each logged-in session logged out, no token text in the run dir
tok_clean() { # tok_clean <outdir> <ev>: no .tok* file, no token text, a logout per login on a token path that is gone
  local o="$1" e="$2" f
  [ -z "$(find "$o" -name '.tok*' 2>/dev/null)" ] || return 1
  ! grep -rq SECRETTOKEN "$o" || return 1
  [ "$(grep -c '^peer login ' "$e")" -ge 1 ] && [ "$(grep -c '^peer logout ' "$e")" = "$(grep -c '^peer login ' "$e")" ] || return 1
  for f in $(grep '^peer logout ' "$e" | cut -d' ' -f3); do [ ! -e "$f" ] || return 1; done
}
t tokens_cleaned_after_pass tok_clean "$tmp/out1" "$ev"
t logout_for_both_tokens test "$(grep -c '^peer logout ' "$ev")" = 2
# ---- 2: dies in the middle (the restarted app never shows the list) ----
: >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
f 09-restart-a "вход в barechat имя пользователя"
last2="$(run_scn "$tmp/out2")"
t fail_line_names_step test "${last2%% table=*}" = "SCENARIO: FAIL step=restart_a"
t fail_row_in_table bash -c 'tail -1 "$0" | cut -f1,2 | grep -qx "restart_a	FAIL"' "$(ls -d "$tmp"/out2/scn-*/steps.tsv | head -1)"
t trap_swept_sway none_alive "$tmp/sway.pids"
t trap_swept_app none_alive "$tmp/app.pids"
t no_stop_before_failure bash -c '! grep -q "^stop.sh" "$0"' "$ev"
t tokens_cleaned_after_fail tok_clean "$tmp/out2" "$ev"
t logout_for_both_tokens_on_fail test "$(grep -c '^peer logout ' "$ev")" = 2
# ---- 2b: the room is missing from the first frame after the restart and shows in a later one ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late; : >"$ev"
f 09-restart-a "чаты поиск комнат"; f 09-restart-a.late "чаты поиск комнат @ROOM@"
last2b="$(run_scn "$tmp/out2b")"; tbl2b="$(ls -d "$tmp"/out2b/scn-*/steps.tsv | head -1)"
t late_room_passes test "${last2b%% *}" = "SCENARIO:" -a "$(printf '%s' "$last2b" | grep -c 'FAIL')" = 0
t late_room_delay_in_note bash -c 'grep -Eq "^restart_a	OK.*(room shown after [0-9][0-9]*s|room shown on the first frame), found through search" "$0"' "$tbl2b"
# ---- 2c: the room never shows: fail only after the wait, naming the step ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late; : >"$ev"
f 09-restart-a "чаты поиск комнат"
last2c="$(run_scn "$tmp/out2c")"
t absent_room_fails test "${last2c%% table=*}" = "SCENARIO: FAIL step=restart_a"
t absent_room_reason bash -c 'grep -q "^restart_a	FAIL.*not shown within [1-9][0-9]*s" "$0"' "$(ls -d "$tmp"/out2c/scn-*/steps.tsv | head -1)"
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late
# ---- 2d: the room is below unread rooms and shows only after typing into the search field ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late "$tmp"/fix/*.search; : >"$ev"; base2d="$(grep -o -F "$ROOM" "$tmp/stdin" 2>/dev/null | wc -l)"; echo $((base2d + 2)) >"$tmp/search_min"
f 09-restart-a "чаты поиск комнат scn-0001 scn-0002"; f 09-restart-a.search "чаты поиск комнат @ROOM@"
last2d="$(run_scn "$tmp/out2d")"; tbl2d="$(ls -d "$tmp"/out2d/scn-*/steps.tsv | head -1)"
t search_only_room_passes test "${last2d%% table=*}" = "SCENARIO: OK steps=15"
t search_only_room_note bash -c 'grep -q "^restart_a	OK.*found through search" "$0"' "$tbl2d"
t search_types_room_after_restart test "$(grep -o -F "$ROOM" "$tmp/stdin" | wc -l)" -ge $((base2d + 2))
rm -f "$tmp"/fix/*.search; echo 999999 >"$tmp/search_min"
good_fixtures
# ---- 3: dies while the server is down: it must be started again ----
good_fixtures; f 11-net-down "ничего не показано"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last3="$(run_scn "$tmp/out3")"
t fail3_line test "${last3%% table=*}" = "SCENARIO: FAIL step=net_down"
t server_restored_by_trap test -e "$tmp/hs/up"
t start_called_after_stop bash -c 'grep -n "^stop.sh\|^start.sh" "$0" | cut -d: -f2 | tr "\n" " " | grep -q "^stop.sh start.sh $"' "$ev"
# ---- 4: a frame that does not show the state is not a pass ----
good_fixtures; f 12-net-up "нет сети поиск комнат"; : >"$ev"
last4="$(run_scn "$tmp/out4")"
t fail4_net_up test "${last4%% table=*}" = "SCENARIO: FAIL step=net_up"
# a frame that is neither the chat nor the list (blank, no marker) is not a pass either
good_fixtures; f 12-net-up "ничего не показано"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last4b="$(run_scn "$tmp/out4b")"
t fail4b_net_up_blank test "${last4b%% table=*}" = "SCENARIO: FAIL step=net_up"
# ---- 5: with a token secret file the server is restarted with it, secret only inside the shell ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
printf 'TokSecretValue77' >"$tmp/tokfile"
last5="$(WL_HS_TOKEN_SECRET_FILE="$tmp/tokfile" WL_HS_USER=nobodyx run_scn "$tmp/out5")"
t secret_run_ok test "${last5%% table=*}" = "SCENARIO: OK steps=15"
t secret_restart_first bash -c 'grep -n "^stop.sh\|^start.sh" "$0" | cut -d: -f2 | tr "\n" " " | grep -q "^stop.sh start.sh stop.sh start.sh $"' "$ev"
t secret_exported_to_start test "$(grep -c "^start-env secret-set" "$ev")" = 2
t secret_value_not_in_argv bash -c '! grep -q "$0" "$1"' TokSecretValue77 "$ev"
t secret_row_in_table grep -q "^server_secret	OK" "$(ls -d "$tmp"/out5/scn-*/steps.tsv | head -1)"
# ---- 6: the server is down before the run: the scenario starts it itself and passes ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/hs/up"
last6="$(run_scn "$tmp/out6")"
t selfstart_run_ok test "${last6%% table=*}" = "SCENARIO: OK steps=15"
t selfstart_first_event bash -c 'grep "^stop.sh\|^start.sh" "$0" | head -1 | grep -qx "start.sh"' "$ev"
t selfstart_server_left_up test -e "$tmp/hs/up"
# ---- 6b: start.sh gave up (nonzero rc) while the server was still starting: not a failed run ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/hs/up" "$tmp/hs/start_noanswer"; echo 2 >"$tmp/hs/start_delay"; echo 1 >"$tmp/hs/start_rc"
last6b="$(run_scn "$tmp/out6b")"; tbl6b="$(ls -d "$tmp"/out6b/scn-*/steps.tsv 2>/dev/null | head -1)"
t slowstart_run_ok test "${last6b%% table=*}" = "SCENARIO: OK steps=15"
t slowstart_no_server_fail bash -c '! grep -q "^server	FAIL" "$0"' "${tbl6b:-none}"
rm -f "$tmp/hs/start_delay" "$tmp/hs/start_rc"
# ---- 6c: start.sh rc nonzero and the server never answers: the failure names rc and state ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/hs/up" "$tmp/hs/start_delay"; echo 1 >"$tmp/hs/start_rc"; : >"$tmp/hs/start_noanswer"
last6c="$(run_scn "$tmp/out6c")"; tbl6c="$(ls -d "$tmp"/out6c/scn-*/steps.tsv 2>/dev/null | head -1)"
t neverup_fails_server test "${last6c%% table=*}" = "SCENARIO: FAIL step=server"
t neverup_reason_has_rc bash -c 'grep -q "^server	FAIL.*start.sh rc=1" "$0"' "${tbl6c:-none}"
t neverup_reason_has_state bash -c 'grep -q "^server	FAIL.*answers=no" "$0"' "${tbl6c:-none}"
rm -f "$tmp/hs/start_rc" "$tmp/hs/start_noanswer"

# ---- 7: a leftover invite from an earlier run is not this run's invite ----
good_fixtures; f 03-invite-a "чаты поиск комнат приглашения требуют вашего внимания lite-654321 принять"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last7="$(run_scn "$tmp/out7")"
t foreign_invite_fails_invite_a test "${last7%% table=*}" = "SCENARIO: FAIL step=invite_a"
t foreign_invite_reason_named bash -c 'grep -q "^invite_a	FAIL.*foreign invites" "$0"' "$(ls -d "$tmp"/out7/scn-*/steps.tsv | head -1)"
good_fixtures; f 03-invite-a "чаты поиск комнат приглашения требуют вашего внимания lite-654321 @ROOM@ принять"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last7b="$(run_scn "$tmp/out7b")"
t own_invite_among_foreign_passes test "${last7b%% table=*}" = "SCENARIO: OK steps=15"

# ---- 8: OCR reads the Latin prefix as Cyrillic; the run's digits decide ----
cyr_row() { printf 'чаты поиск комнат приглашения требуют вашего внимания $сп-%s принять' "$1"; }
good_fixtures; f 03-invite-a "$(cyr_row $RUN)"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last8="$(run_scn "$tmp/out8")"
t cyrillic_prefix_own_digits_pass test "${last8%% table=*}" = "SCENARIO: OK steps=15"
good_fixtures; f 03-invite-a "$(cyr_row 654321)"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last8b="$(run_scn "$tmp/out8b")"
t cyrillic_prefix_foreign_digits_fail test "${last8b%% table=*}" = "SCENARIO: FAIL step=invite_a"
good_fixtures; f 03-invite-a "$(cyr_row 1${RUN}7)"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last8c="$(run_scn "$tmp/out8c")"
t digits_inside_longer_number_fail test "${last8c%% table=*}" = "SCENARIO: FAIL step=invite_a"
# ---- 9: A's leftover scn-/lite- invites are declined before B creates the room ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last9="$(run_scn "$tmp/out9")"
t decline_called_with_own_room bash -c 'grep -q "^peer decline-old .*/a scn-'"$RUN"'$" "$0"' "$ev"
t decline_before_create bash -c 'grep -n "^peer decline-old\|^peer create" "$0" | cut -d: -f2 | cut -d" " -f2 | tr "\n" " " | grep -q "^decline-old create $"' "$ev"
t decline_count_in_note bash -c 'grep -q "^invite_a	OK.*leftover invites of A: declined 5" "$0"' "$(ls -d "$tmp"/out9/scn-*/steps.tsv | head -1)"

# ---- 10: the run's room is found through the app's search field, not the first viewport ----
t search_types_run_room bash -c 'grep -q "scn-'"$RUN"'" "$0"' "$tmp/stdin"
t search_clicks_field_before_invite_wait bash -c 'grep -c "^swaymsg .*cursor press" "$0" | grep -qv "^0$"' "$ev"
# ---- 11: decline-old against a stub homeserver: the reported count is real and a survivor is a failure ----
cat >"$tmp/hs11.py" <<'S'
import http.server, json, sys
mode = sys.argv[2]
left = set()
inv = {"!o1:x": "scn-111", "!o2:x": "lite-222", "!k:x": "scn-keep", "!f:x": "other-room"}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, js):
        b = json.dumps(js).encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        out = {}
        for r, n in inv.items():
            if r in left: continue
            out[r] = {"invite_state": {"events": [{"type": "m.room.name", "content": {"name": n}}]}}
        self._send({"rooms": {"invite": out}})
    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0)); self.rfile.read(n)
        if mode == "ok":
            left.add(self.path.split("/rooms/")[1].split("/")[0].replace("%21", "!").replace("%3A", ":"))
        self._send({})
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
S
echo tok >"$tmp/tok11"
for m in ok stuck; do
  p11=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  python3 "$tmp/hs11.py" "$p11" $m & srv11=$!; sleep 1
  eval "r11_$m=\"\$(WL_HS_URL=http://127.0.0.1:$p11 python3 "$dir/wl_peer.py" decline-old "$tmp/tok11" scn-keep 2>&1)\"; rc11_$m=\$?"
  kill $srv11; wait $srv11 2>/dev/null
done
t decline_real_count_ok bash -c 'echo "$0" | grep -q "^declined 2"' "$r11_ok"
t decline_ok_reports_none_remaining bash -c 'echo "$0" | grep -q "remaining 0"' "$r11_ok"
t decline_survivor_fails bash -c '[ "$0" != 0 ]' "$rc11_stuck"
t decline_survivor_named bash -c 'echo "$0" | grep -q "still pending"' "$r11_stuck"

# ---- 12: the composer hint is faint and OCR misses it; the unique message text is the proof ----
good_fixtures
f 07-b-to-a "hello-from-b-@RUN@ 1 сообщ."
f 10-restart-chat "hello-from-a-@RUN@ hello-from-b-@RUN@ 2 сообщ."
f 14-recv-after "after-outage-b-@RUN@ 3 сообщ."
: >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last12="$(run_scn "$tmp/out12")"
t no_hint_ocr_still_passes test "${last12%% table=*}" = "SCENARIO: OK steps=15"
# and a frame without the message is still not a pass, hint or no hint
good_fixtures; f 07-b-to-a "сообщение"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last12b="$(run_scn "$tmp/out12b")"
t no_message_fails_b_to_a test "${last12b%% table=*}" = "SCENARIO: FAIL step=b_to_a"

# ---- 13: a retry of the sign-in types the password only while the login form is proven on screen ----
good_fixtures; f 02-login-a "чаты сообщение"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last13="$(run_scn "$tmp/out13")"
t retry_gone_form_fails_login_a test "${last13%% table=*}" = "SCENARIO: FAIL step=login_a"
t retry_gone_form_message bash -c 'grep -q "^login_a	FAIL.*sign-in left the login form but the chat list is not shown" "$0"' "$(ls -d "$tmp"/out13/scn-*/steps.tsv | head -1)"
t retry_gone_form_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; f 02-login-a "вход в barechat имя пользователя"; f 02-login-a-retry2 "вход в barechat имя пользователя"; f 02-login-a-retry3 "вход в barechat имя пользователя"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last13b="$(run_scn "$tmp/out13b")"
t retry_form_shown_retypes test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 3
t retry_form_shown_old_message bash -c 'grep -q "^login_a	FAIL.*chat list shown after sign-in" "$0"' "$(ls -d "$tmp"/out13b/scn-*/steps.tsv | head -1)"
good_fixtures; rm -f "$tmp/stdin"

# ---- 14: the chat opens later than the wait after the tap: the next list frame already shows it ----
good_fixtures; f 04-list-a "@ROOM@ не защищена сквозным шифрованием сообщение..."; f 05-chat-a "чаты поиск комнат @ROOM@ 1 комната соответствует @ROOM@"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last14="$(run_scn "$tmp/out14")"
t late_chat_not_failed_at_open_a test "$(printf '%s' "$last14" | grep -c 'step=open_a')" = 0
t late_chat_row_ok bash -c '! grep -q "^open_a	FAIL" "$0"' "$(ls -d "$tmp"/out14/scn-*/steps.tsv | head -1)"
good_fixtures

# ---- 15: each side leaves and forgets the run's own room, on a pass, on a failure, and a cleanup error never changes the verdict ----
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids" "$tmp/leave_fail" "$tmp/create_fail"
last15="$(run_scn "$tmp/out15")"; dir15="$(ls -d "$tmp"/out15/scn-* | head -1)"
t leave_pass_verdict test "${last15%% table=*}" = "SCENARIO: OK steps=15"
t leave_pass_both_sides test "$(grep -c '^peer leave ' "$ev")" = 2
t leave_only_the_run_room bash -c '! grep "^peer leave " "$0" | grep -qv " !room_x:stub.invalid$"' "$ev"
t leave_before_logout bash -c 'grep -n "^peer leave\|^peer logout" "$0" | cut -d: -f2 | cut -d" " -f2 | tr "\n" " " | grep -q "^leave leave logout logout $"' "$ev"
t leave_row_recorded grep -q "^room_cleanup	OK" "$dir15/cleanup.tsv"
t leave_row_not_in_steps_table bash -c '! grep -q room_cleanup "$0"' "$dir15/steps.tsv"
: >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"; f 09-restart-a "вход в barechat имя пользователя"
last15b="$(run_scn "$tmp/out15b")"
t leave_fail_run_verdict test "${last15b%% table=*}" = "SCENARIO: FAIL step=restart_a"
t leave_fail_run_both_sides test "$(grep -c '^peer leave ' "$ev")" = 2
good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"; : >"$tmp/leave_fail"
last15c="$(run_scn "$tmp/out15c")"; dir15c="$(ls -d "$tmp"/out15c/scn-* | head -1)"
t leave_error_keeps_verdict test "${last15c%% table=*}" = "SCENARIO: OK steps=15"
t leave_error_row_fail grep -q "^room_cleanup	FAIL" "$dir15c/cleanup.tsv"
t leave_error_logged_in_log grep -q "cleanup: room not fully left" "$dir15c/scenario.log"
t leave_error_masks_logins bash -c '! grep -rq "bc_lin_fixa" "$0" && grep -q "<L>" "$0/cleanup.tsv"' "$dir15c"
t leave_error_no_token_text bash -c '! grep -rq SECRETTOKEN "$0"' "$dir15c"
rm -f "$tmp/leave_fail"; good_fixtures; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"; : >"$tmp/create_fail"
last15d="$(run_scn "$tmp/out15d")"; rm -f "$tmp/create_fail"
t no_room_recorded_no_leave bash -c '[ "$(grep -c "^peer leave " "$0")" = 0 ]' "$ev"
t no_room_recorded_verdict test "${last15d%% table=*}" = "SCENARIO: FAIL step=b_room"

# ---- 16: --list-stale is read only: only GETs plus the sign-in and sign-out, names masked, no password in the output ----
cat >"$tmp/hs16.py" <<'S'
import http.server, json, sys
log = sys.argv[2]
rooms = {"!a:x": "scn-111111", "!b:x": "scen-222222", "!c:x": "family chat"}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, js):
        b = json.dumps(js).encode(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def _note(self):
        open(log, "a").write("%s %s\n" % (self.command, self.path))
    def do_GET(self):
        self._note()
        if self.path.endswith("/joined_rooms"): return self._send({"joined_rooms": list(rooms)})
        rid = self.path.split("/rooms/")[1].split("/")[0].replace("%21", "!").replace("%3A", ":") if "/rooms/" in self.path else ""
        if self.path.endswith("/state"): return self._send([{"type": "m.room.name", "content": {"name": rooms[rid]}}])
        return self._send({"chunk": [{"origin_server_ts": 1790000000000}]})
    def do_POST(self):
        self._note(); n = int(self.headers.get("Content-Length", 0)); self.rfile.read(n)
        self._send({"access_token": "tok-SECRETTOKEN"} if self.path.endswith("/login") else {})
    do_PUT = do_DELETE = do_POST
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
S
p16=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
: >"$tmp/hs16.log"; python3 "$tmp/hs16.py" "$p16" "$tmp/hs16.log" & srv16=$!; sleep 1
out16="$(PATH="$tmp/bin:$PATH" WL_HS_URL=http://127.0.0.1:$p16 WL_USER_A=fixa WL_USER_B=fixb WL_PASS_A=pwA-Sekret16 WL_PASS_B=pwB-Sekret16 bash "$scn" --list-stale 2>&1)"; rc16=$?
kill $srv16; wait $srv16 2>/dev/null
t list_stale_rc0 test "$rc16" = 0
t list_stale_names_scn_and_scen bash -c 'echo "$0" | grep -q "A scn-111111 last_event=20" && echo "$0" | grep -q "B scen-222222 last_event=20"' "$out16"
t list_stale_skips_other_names bash -c '! echo "$0" | grep -q "family"' "$out16"
t list_stale_no_mutation bash -c '! grep -qE "^(PUT|DELETE|POST .*/(leave|forget|redact|send|createRoom|join|invite))" "$0"' "$tmp/hs16.log"
t list_stale_only_gets_and_session bash -c 'grep -q "^GET " "$0" && ! grep "^POST " "$0" | grep -qvE "/(login|logout)$"' "$tmp/hs16.log"
t list_stale_no_secret_or_login bash -c '! echo "$0" | grep -qE "Sekret16|SECRETTOKEN|bc_lin_"' "$out16"

# ---- 17: the list appears only after the first attempt's wait: the retry check sees the list, not the form ----
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry*; f 02-login-a "чаты сообщение"; f 02-login-a-retry2 "чаты поиск комнат"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last17="$(run_scn "$tmp/out17")"
t retry_sees_list_not_failed_at_login_a test "$(printf '%s' "$last17" | grep -c 'step=login_a')" = 0
t retry_sees_list_step_ok_with_delay bash -c 'grep -q "^login_a	OK.*chat list after sign-in; shown after [0-9]*s" "$0"' "$(ls -d "$tmp"/out17/scn-*/steps.tsv | head -1)"
t retry_sees_list_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry*; f 02-login-a "чаты сообщение"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last17b="$(run_scn "$tmp/out17b")"
t retry_sees_neither_fails_login_a test "${last17b%% table=*}" = "SCENARIO: FAIL step=login_a"
t retry_sees_neither_new_message bash -c 'grep -q "^login_a	FAIL.*neither the login form nor the chat list is on screen at retry 2, seen: .*unknown-screen" "$0"' "$(ls -d "$tmp"/out17b/scn-*/steps.tsv | head -1)"
t retry_sees_neither_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; f 02-login-a "вход в barechat имя пользователя"; f 02-login-a-retry2 "вход в barechat имя пользователя"; f 02-login-a-retry3 "чаты поиск комнат"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last17c="$(run_scn "$tmp/out17c")"
t retry_form_then_list_types_twice test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 2
t retry_form_then_list_ok test "$(printf '%s' "$last17c" | grep -c 'step=login_a')" = 0
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry* "$tmp/stdin"

# ---- 18: sign-in done, the first sync still paints only «Чаты (N)» and a spinner: wait, bounded, then name the state ----
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry* "$tmp"/fix/*.seen "$tmp"/fix/*.late; f 02-login-a "чаты сообщение"; f 02-login-a-retry2 "чаты (0)"; f 02-login-a-sync "чаты (0)"; f 02-login-a-sync.late "чаты поиск комнат"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last18="$(run_scn "$tmp/out18")"
t syncing_waits_then_list_not_failed test "$(printf '%s' "$last18" | grep -c 'step=login_a')" = 0
t syncing_waits_note bash -c 'grep -q "^login_a	OK.*first-sync spinner for [0-9]*s at retry 2, list shown, nothing retyped" "$0"' "$(ls -d "$tmp"/out18/scn-*/steps.tsv | head -1)"
t syncing_waits_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry* "$tmp"/fix/*.seen "$tmp"/fix/*.late; f 02-login-a "чаты сообщение"; f 02-login-a-retry2 "чаты (0)"; f 02-login-a-sync "чаты (0)"; : >"$ev"; rm -f "$tmp/stdin" "$tmp/sway.pids" "$tmp/app.pids"
last18b="$(run_scn "$tmp/out18b")"
t syncing_forever_fails_login_a test "${last18b%% table=*}" = "SCENARIO: FAIL step=login_a"
t syncing_forever_names_state bash -c 'grep -q "^login_a	FAIL.*still first-sync spinner after [0-9]*s" "$0"' "$(ls -d "$tmp"/out18b/scn-*/steps.tsv | head -1)"
t syncing_forever_password_once test "$(grep -o -F "$SECRET" "$tmp/stdin" | wc -l)" = 1
good_fixtures; rm -f "$tmp"/fix/02-login-a-retry* "$tmp"/fix/02-login-a-sync* "$tmp"/fix/*.seen "$tmp/stdin"

# ---- 19: the edit step: green, red when the edit replaces the next message, red when the edited text is not shown ----
good_fixtures; rm -f "$tmp"/fix/*.seen "$tmp"/fix/*.late "$tmp/ids_same" "$tmp/next_replaces"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19="$(run_scn "$tmp/out19")"; tbl19="$(ls -d "$tmp"/out19/scn-*/steps.tsv | head -1)"
t edit_green test "${last19%% table=*}" = "SCENARIO: OK steps=15"
t edit_rows_ok bash -c 'grep -q "^edit	OK" "$0" && grep -q "^next_after_edit	OK" "$0"' "$tbl19"
t edit_opened_by_key_not_click bash -c 'awk "/^wtype/ && /Up/ {u=NR} /cursor set/ {c=NR} END {exit !(u > 0)}" "$0"' "$ev"
t edit_peer_asked_for_ids test "$(grep -c '^peer ids ' "$ev")" = 2
# red 1: the next message is sent as another edit (the app stayed in edit mode)
: >"$ev"; touch "$tmp/next_replaces"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19b="$(run_scn "$tmp/out19b")"
t edit_replaces_next_red test "${last19b%% table=*}" = "SCENARIO: FAIL step=next_after_edit"
t edit_replaces_next_reason bash -c 'grep -q "^next_after_edit	FAIL.*replaces an earlier message" "$0"' "$(ls -d "$tmp"/out19b/scn-*/steps.tsv | head -1)"
rm -f "$tmp/next_replaces"
# red 2: the edited text is not shown in A's chat
f 08d-edit-a "to-edit-@RUN@ сообщение"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19c="$(run_scn "$tmp/out19c")"
t edit_text_missing_red test "${last19c%% table=*}" = "SCENARIO: FAIL step=edit"
t edit_text_missing_reason bash -c 'grep -q "^edit	FAIL.*edited text is not shown" "$0"' "$(ls -d "$tmp"/out19c/scn-*/steps.tsv | head -1)"
good_fixtures
# red 3: the edit box does not hold the old text (only the appended text is in it)
f 08c-edit-typed "сообщение v1"; : >"$ev"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19d="$(run_scn "$tmp/out19d")"
t edit_box_lacks_old_text_red test "${last19d%% table=*}" = "SCENARIO: FAIL step=edit"
good_fixtures
# red 4: the edit sent no new event
: >"$ev"; touch "$tmp/ids_same"; rm -f "$tmp/sway.pids" "$tmp/app.pids"
last19e="$(run_scn "$tmp/out19e")"
t edit_no_new_event_red test "${last19e%% table=*}" = "SCENARIO: FAIL step=edit"
rm -f "$tmp/ids_same"

fin
