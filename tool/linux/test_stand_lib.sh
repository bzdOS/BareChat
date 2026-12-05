#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_STAND_LIB
# purpose: Offline test of stand_lib.sh: display and stale-client preconditions with fake processes, the steps table, and the
#   loopback relay (forwards, refuses and cuts after a drop, forwards again after
#   a restore) against a local echo server. No stand, no display.
# intent: Prints one line, `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: STAND_TEST_LIB_DIR points at another copy of tool/linux (default: this one).
# END_TEST_STAND_LIB
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
libdir="${STAND_TEST_LIB_DIR:-$here}"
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

# ---- steps table and per-step frame
printf x >"$tmp/list.png"; printf x >"$tmp/chat.png"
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
t session_prints_pids grep -q 'drs=%s dbus=%s keyring=%s' "$libdir/stand_session.sh"
# ---- encryption proof: state reply
t enc_state_encrypted room_state_encrypted '{"algorithm":"m.megolm.v1.aes-sha2","rotation_period_ms":604800000}'
t enc_state_notfound bash -c '. "$0"; ! room_state_encrypted "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"Event not found.\"}"' "$libdir/stand_lib.sh"
t enc_state_empty bash -c '. "$0"; ! room_state_encrypted ""' "$libdir/stand_lib.sh"
# ---- room name carries the day: same time of another day must not meet an older room
d1="$(TZ=UTC date -d '2026-03-02 15:08:52' +%s)"; d2="$(TZ=UTC date -d '2026-03-17 15:08:52' +%s)"
n1="$(TZ=UTC scenario_room_name "$d1" 2>/dev/null)"; n2="$(TZ=UTC scenario_room_name "$d2" 2>/dev/null)"
t room_name_format eq "$n1" "scen-02150852"
t room_name_other_day_differs test -n "$n1" -a -n "$n2" -a "$n1" != "$n2"

# ---- wl_media_mode: unset = on, 0 = off, 1 = on, anything else (empty included) refused naming WL_MEDIA
t media_mode_unset_on eq "$(env -u WL_MEDIA bash -c '. "$0"; wl_media_mode' "$libdir/stand_lib.sh")" 1
t media_mode_zero_off eq "$(WL_MEDIA=0 bash -c '. "$0"; wl_media_mode' "$libdir/stand_lib.sh")" 0
t media_mode_one_on eq "$(WL_MEDIA=1 bash -c '. "$0"; wl_media_mode' "$libdir/stand_lib.sh")" 1
t media_mode_yes_refused bash -c '! WL_MEDIA=yes bash -c ". \"\$0\"; wl_media_mode" "$0" 2>"$1"; grep -q WL_MEDIA "$1"' "$libdir/stand_lib.sh" "$tmp/mm.err"
t media_mode_empty_on bash -c '[ "$(WL_MEDIA= bash -c ". \"\$0\"; wl_media_mode" "$0" 2>/dev/null)" = 1 ]' "$libdir/stand_lib.sh"
fin
