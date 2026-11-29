#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_STAND_LIB
# purpose: Offline test of stand_lib.sh and of how stand_scenario.sh uses it: row
#   search in a real OCR table, frame classification on synthetic frames, display
#   and stale-client preconditions with fake processes, the steps table, and the
#   loopback relay (forwards, refuses and cuts after a drop, forwards again after
#   a restore) against a local echo server. No stand, no display.
# intent: Prints one line, `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: STAND_TEST_LIB_DIR points at another copy of tool/linux (default: this one),
#   STAND_TEST_SCENARIO at another stand_scenario.sh, to run the same checks on an old tree.
# END_TEST_STAND_LIB
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
libdir="${STAND_TEST_LIB_DIR:-$here}"
scen="${STAND_TEST_SCENARIO:-$here/stand_scenario.sh}"
tmp="$(mktemp -d)"; kids=""
trap 'for k in $kids; do kill "$k" 2>/dev/null; done; rm -rf "$tmp"' EXIT
n=0; bad=""
# t <name> <command...>: the command must succeed
t() { local name="$1"; shift; n=$((n + 1)); if ! "$@" >/dev/null 2>&1; then bad="$bad $name"; fi; }
fin() {
  if [ -z "$bad" ]; then printf 'TEST: OK %s/%s\n' "$n" "$n"; exit 0; fi
  printf 'TEST: FAIL %s of %s:%s\n' "$(echo $bad | wc -w)" "$n" "$bad"; exit 1
}
if ! . "$libdir/stand_lib.sh" 2>/dev/null; then n=1; bad=" stand_lib.sh-missing"; fin; fi

eq() { [ "$1" = "$2" ]; }
# ---- row search on a real tesseract table of a chat-list frame (room row at y 183-231)
tsv="$here/testdata/list_frame.tsv"
r="$(find_row "$tsv" scen-160852 2 150)"
t row_found eq "$r" "365 195"
y="${r#* }"
t row_y_in_row_band test "${y:-0}" -ge 183 -a "${y:-0}" -le 231
t old_fixed_click_misses_row test "$(( 250 - ${y:-0} ))" -gt 24
t search_field_is_first_hit_unfiltered eq "$(find_row "$tsv" scen-160852 2 0)" "353 103"
t absent_name_rc1 bash -c '! find_row "$0" nosuchroom 2 150' "$tsv"
t prefix_fallback eq "$(find_row "$tsv" scen-999999 2 150)" "365 195"

# ---- frame classification on synthetic frames
convert -size 1280x800 xc:'#fafafa' "$tmp/list.png"
convert "$tmp/list.png" -fill '#404040' -draw 'rectangle 18,30 32,42' \
  -fill '#e0e0e0' -draw 'roundrectangle 405,664 970,712 20,20' "$tmp/chat.png"
t list_is_list eq "$(classify_frame "$tmp/list.png" "scen-160852 hello from a")" list
t chat_is_chat eq "$(classify_frame "$tmp/chat.png" "")" chat
t chat_with_ocr_text eq "$(classify_frame "$tmp/chat.png" "scen-160852")" chat
t splash eq "$(classify_frame "$tmp/list.png" "starting barechat")" splash
t login eq "$(classify_frame "$tmp/list.png" "barechat homeserver")" login

# ---- preconditions
mkdir "$tmp/x11"; : >"$tmp/x11/X199"
export STAND_X11_DIR="$tmp/x11"
t display_socket_taken bash -c '. "$0"; ! display_free :199' "$libdir/stand_lib.sh"
t display_free_ok display_free :198
printf '#!/bin/sh\nsleep 60\n' >"$tmp/Xvfb"; chmod +x "$tmp/Xvfb"
"$tmp/Xvfb" :197 & fx=$!; kids="$kids $fx"
cp "$(command -v sleep)" "$tmp/barechat"
mkdir "$tmp/out"; HOME="$tmp/out/homeA-1" "$tmp/barechat" 60 & fc=$!; kids="$kids $fc"
sleep 0.5
t display_xvfb_taken bash -c '. "$0"; ! display_free :197' "$libdir/stand_lib.sh"
t stale_client_found bash -c '. "$0"; ! no_stale_clients "$1"' "$libdir/stand_lib.sh" "$tmp/out"
t stale_client_other_out no_stale_clients "$tmp/elsewhere"
# ---- stop only own
sleep 60 & fo=$!; kids="$kids $fo"
kill_own_xvfb "$fo"; sleep 0.3
t kill_skips_non_xvfb kill -0 "$fo"
kill_own_xvfb "$fx"; sleep 0.3
t kill_stops_xvfb bash -c '! kill -0 "$0"' "$fx"

# ---- the scenario uses them
t scen_sources_lib grep -q 'stand_lib.sh' "$scen"
t scen_no_fixed_click_after_accept bash -c '! grep -q "click \"\$dB\" 400 250" "$0"' "$scen"
t scen_no_kill_by_display bash -c '! grep -q "pgrep -x Xvfb" "$0"' "$scen"
t scen_has_precondition grep -q 'fail precondition' "$scen"
t scen_fail_line grep -q 'FAIL step=%s reason=%s state=%s' "$scen"

# ---- steps table and per-step frame
tab="$tmp/steps.tsv"; : >"$tab"
steps_row "$tab" login_a OK "$tmp/list.png" "" 2>/dev/null
steps_row "$tab" send_ab FAIL "$tmp/chat.png" "no  message" 2>/dev/null
t table_ok_row eq "$(sed -n 1p "$tab" | tr '\t' '|')" "login_a|OK|$tmp/list.png|"
t table_fail_row eq "$(sed -n 2p "$tab" | tr '\t' '|')" "send_ab|FAIL|$tmp/chat.png|no  message"
t table_two_rows eq "$(wc -l <"$tab")" 2
t frame_fresh_new frame_fresh "$tmp/chat.png" "$tmp/list.png"
t frame_fresh_same bash -c '. "$0"; ! frame_fresh "$1" "$1"' "$libdir/stand_lib.sh" "$tmp/chat.png"
t frame_fresh_missing bash -c '. "$0"; ! frame_fresh "$1/none.png" ""' "$libdir/stand_lib.sh" "$tmp"
t frame_fresh_empty bash -c '. "$0"; ! frame_fresh ""' "$libdir/stand_lib.sh"

# ---- relay: echo upstream, relay in front, drop = USR1, restore = USR2
relay="$libdir/stand_relay.py"
cat >"$tmp/echo.py" <<'PY'
import socket, sys, threading
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", 0)); s.listen(8)
open(sys.argv[1], "w").write("%d\n" % s.getsockname()[1])
def h(c):
    while True:
        d = c.recv(4096)
        if not d: return
        c.sendall(d)
while True:
    c, _ = s.accept(); threading.Thread(target=h, args=(c,), daemon=True).start()
PY
python3 "$tmp/echo.py" "$tmp/echo.port" & kids="$kids $!"
python3 "$relay" "http://127.0.0.1:$(cat "$tmp/echo.port" 2>/dev/null || { sleep 1; cat "$tmp/echo.port"; })" "$tmp/relay.port" 2>/dev/null & rp=$!; kids="$kids $rp"
for _ in $(seq 1 50); do [ -s "$tmp/relay.port" ] && break; sleep 0.1; done
rport="$(cat "$tmp/relay.port" 2>/dev/null)"
# rt <port> <text>: one connection, one echoed line
rt() { local r; exec 4<>"/dev/tcp/127.0.0.1/$1" || return 1; printf '%s\n' "$2" >&4; read -r -t 3 -u 4 r; exec 4>&-; [ "$r" = "$2" ]; }
t relay_forwards rt "$rport" ping1
t relay_loopback_only bash -c '! (exec 3<>/dev/tcp/127.0.0.2/$0) 2>/dev/null' "${rport:-1}"
exec 5<>"/dev/tcp/127.0.0.1/${rport:-1}" 2>/dev/null; printf 'live\n' >&5; read -r -t 3 -u 5 _l
kill -USR1 "$rp" 2>/dev/null; sleep 0.6
t relay_drop_refuses bash -c '! (exec 3<>/dev/tcp/127.0.0.1/$0) 2>/dev/null' "${rport:-1}"
rc=0; read -r -t 3 -u 5 _l || rc=$?
t relay_drop_cuts_open_conn test "$rc" -eq 1
exec 5>&- 2>/dev/null
kill -USR2 "$rp" 2>/dev/null; sleep 0.6
t relay_restore_listens port_listens "${rport:-1}"
t relay_restore_forwards rt "$rport" ping2
t relay_same_port eq "$(cat "$tmp/relay.port" 2>/dev/null)" "$rport"
t scen_uses_relay grep -q 'stand_relay.py' "$scen"
t scen_net_steps bash -c 'for s in net_drop net_recv_after net_send_after net_restore; do grep -q "$s" "$0" || exit 1; done' "$scen"
t scen_steps_table grep -q 'steps_row' "$scen"
t scen_cleanup_restores grep -q 'kill -USR2 "\$relpid"' "$scen"
t scen_no_host_net_tools bash -c '! grep -Eq "iptables|nft |netns|tc qdisc|ip link" "$0"' "$scen"

# ---- an area that stopped changing
convert -size 240x100 xc:'#ffffff' "$tmp/p1.png"
convert -size 240x100 xc:'#ffffff' "$tmp/p2.png"
convert "$tmp/p1.png" -fill '#808080' -draw 'rectangle 10,10 60,40' "$tmp/p3.png"
t settled_same region_settled "$tmp/p1.png" "$tmp/p2.png"
t settled_changing bash -c '. "$0"; ! region_settled "$1" "$2"' "$libdir/stand_lib.sh" "$tmp/p1.png" "$tmp/p3.png"
t settled_missing bash -c '. "$0"; ! region_settled "$1" "$2"' "$libdir/stand_lib.sh" "$tmp/p1.png" "$tmp/none.png"
# caret-sized difference (3x10 px) is within the tolerance, typed text is not
convert "$tmp/p1.png" -fill '#202020' -draw 'rectangle 100,20 102,29' "$tmp/caret.png"
convert "$tmp/p1.png" -fill '#202020' -draw 'rectangle 10,20 200,40' "$tmp/text.png"
t composer_caret_settled region_settled "$tmp/p1.png" "$tmp/caret.png" 50
t composer_caret_strict_differs bash -c '. "$0"; ! region_settled "$1" "$2"' "$libdir/stand_lib.sh" "$tmp/p1.png" "$tmp/caret.png"
t composer_text_not_empty bash -c '. "$0"; ! region_settled "$1" "$2" 50' "$libdir/stand_lib.sh" "$tmp/p1.png" "$tmp/text.png"
t scen_commit_waits grep -q 'commit_input' "$scen"
t scen_composer_not_empty grep -q 'composer not empty after Return' "$scen"
t scen_no_bare_return bash -c '! grep -Eq "key Return; sleep|typeline .*; xdo .* key Return" "$0"' "$scen"
t scen_hover_waits grep -q 'region_settled' "$scen"
t scen_no_bare_hover_click bash -c '! grep -Eq "^hover \"" "$0"' "$scen"

# ---- teardown: own pids die (TERM, then KILL), a foreign one lives, a survivor is reported
sleep 60 & o1=$!; sleep 60 & o2=$!; sleep 60 & foreign=$!
bash -c 'trap "" TERM; sleep 60' & o3=$!
kids="$kids $o1 $o2 $o3 $foreign"
sleep 0.3
left="$(teardown_pids "$o1 $o2 $o3 0 1 x" 5)"; rc=$?
t teardown_rc0 test "$rc" -eq 0
t teardown_own_dead bash -c '! kill -0 "$0" 2>/dev/null && ! kill -0 "$1" 2>/dev/null' "$o1" "$o2"
t teardown_term_ignorer_killed bash -c 'sleep 0.3; ! kill -0 "$0" 2>/dev/null' "$o3"
t teardown_foreign_alive kill -0 "$foreign"
t teardown_empty_list bash -c '. "$0"; teardown_pids ""' "$libdir/stand_lib.sh"
sleep 60 & o4=$!; kids="$kids $o4"
left="$(TEARDOWN_SIGNAL=true teardown_pids "$o4" 3)"; rc=$?
t teardown_survivor_caught test "$rc" -eq 1 -a "$left" = "$o4"
t scen_teardown_line grep -q 'step=teardown reason=alive pid=' "$scen"
t scen_teardown_before_ok bash -c 'grep -q "^finish_ok()" "$0" && ! grep -q "^printf .SCENARIO: OK" "$0"' "$scen"
t scen_signal_traps grep -q "trap 'exit 143' TERM" "$scen"
t session_prints_pids grep -q 'drs=%s dbus=%s keyring=%s' "$libdir/stand_session.sh"
# ---- encryption proof: state reply and settings-screen text
t enc_state_encrypted room_state_encrypted '{"algorithm":"m.megolm.v1.aes-sha2","rotation_period_ms":604800000}'
t enc_state_notfound bash -c '. "$0"; ! room_state_encrypted "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"Event not found.\"}"' "$libdir/stand_lib.sh"
t enc_state_empty bash -c '. "$0"; ! room_state_encrypted ""' "$libdir/stand_lib.sh"
t enc_frame_unencrypted_ru frame_says_unencrypted "настройки комнаты эта комната не зашифрована"
# ---- room name carries the day: same time of another day must not meet an older room
d1="$(TZ=UTC date -d '2026-03-02 15:08:52' +%s)"; d2="$(TZ=UTC date -d '2026-03-17 15:08:52' +%s)"
n1="$(TZ=UTC scenario_room_name "$d1" 2>/dev/null)"; n2="$(TZ=UTC scenario_room_name "$d2" 2>/dev/null)"
t room_name_format eq "$n1" "scen-02150852"
t room_name_other_day_differs test -n "$n1" -a -n "$n2" -a "$n1" != "$n2"
{ printf 'level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext\n'
  printf '5\t1\t1\t1\t1\t1\t10\t300\t100\t20\t90\t%s\n' "$n2"
  printf '5\t1\t1\t1\t2\t1\t10\t500\t100\t20\t90\t%s\n' "$n1"; } >"$tmp/days.tsv"
t find_row_new_name_hits_own_row eq "$(find_row "$tmp/days.tsv" "$n1" 1 150)" "60 510"
t find_row_other_day_hits_other_row eq "$(find_row "$tmp/days.tsv" "$n2" 1 150)" "60 310"
t scen_uses_room_name_fn grep -q 'room="$(scenario_room_name)"' "$scen"

t enc_frame_clean bash -c '. "$0"; ! frame_says_unencrypted "настройки комнаты шифрование включено"' "$libdir/stand_lib.sh"
t scen_checks_encryption_state grep -q 'room_state_encrypted' "$scen"
t scen_checks_encryption_ocr grep -q 'frame_says_unencrypted' "$scen"
t scen_returns_to_chat grep -q 'composer shown after leaving the room settings' "$scen"
fin
