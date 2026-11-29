#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_SCENARIO
# purpose: One-command live-use scenario on a workstation monitor: sign in, a conversation in
#   both directions with a second side, restart with the saved session, and a server outage
#   with recovery. One frame per step, a TSV table, one result line.
# intent: Side A is the app in a nested sway (stand_wl.sh); side B is a console client
#   (wl_peer.py) in a separate process: it needs no second window and no key exchange, so
#   a failure points at A's app, not at B's driving. The room is therefore created UNENCRYPTED
#   by B and the table says so; encrypted two-party exchange is covered by stand_scenario.sh.
#   Input goes in only after the app logged its first frame; passwords go through stdin.
#   Everything this run started is stopped by recorded pid on any outcome, and the server is
#   started again if the run stopped it.
# context: WL_GATES=1 makes the room encrypted and, after the join, hands over to wl_gates.sh: a second
#   app instance (side B, its own nested sway and profile) sends from the composer, and the blocks
#   G1 (chat-list preview after a restart), G2 (a reaction leaves A only as m.room.encrypted, adds no
#   bubble, shows on both sides, revoke removes it) and R (WL_R_N repeats of one typed line,
#   WL_R_PAUSE seconds before typing) run there; see that file.
#   Env (all required unless marked): WL_USER_A and WL_USER_B (suffixes of two EXISTING accounts, users bc_lin_<suffix>;
#   no account is ever registered and there is no default pair), WL_BUNDLE (bundle dir), WL_HS_DIR (dir with start.sh
#   and stop.sh; an in-repo copy that takes its binary, data and address from the environment
#   is tool/linux/tesths), WL_HS_URL, WL_ACCOUNTS (credentials file, user=password lines), WL_OUT (frames
#   root), WL_SERVER_NAME (the homeserver's name in user ids), STAND_WL_PARENT, STAND_WL_CONF (see stand_wl.sh). Optional: WL_EXPECT_BUILD (commit
#   prefix BASE.txt must carry), WL_OFFLINE_RE (words the app shows without a network), WL_SYNC_WAIT
#   (s), WL_NET_WAIT (s), WL_UP_SETTLE (s the app gets after it reports itself synchronized),
#   WL_HS_TOKEN_SECRET_FILE (file with the server token secret; WL_HS_USER, default agent),
#   WL_RUN_ID (names this run's room), WL_PEER_CMD, WL_ACCOUNTS_CMD, WL_LEFTOVER_CHECK (test hooks), WL_WAIT_PCT (test only).
#   Output: `SCENARIO: OK steps=N table=<file>` or `SCENARIO: FAIL step=<name> table=<file>`.
# END_WL_SCENARIO
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
# shellcheck source=stand_wl.sh
. "$here/stand_wl.sh"
# shellcheck source=stand_lib.sh
. "$here/stand_lib.sh"
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
export STAND_IO=wayland
# --list-stale: dry mode. Signs both accounts of the pair in over the API and prints the scen-/scn- rooms
# each one is joined to, with the time of the last event. Reads only: no leave, forget or redact.
# Passwords come from WL_PASS_A / WL_PASS_B when set, else from the accounts helper; never printed or logged.
if [ "${1:-}" = "--list-stale" ]; then
  : "${WL_HS_URL:?WL_HS_URL is not set}" "${WL_USER_A:?WL_USER_A is not set}" "${WL_USER_B:?WL_USER_B is not set}"
  export WL_HS_URL STAND_ACCOUNTS_FILE="${WL_ACCOUNTS:-}" STAND_HOMESERVER="$WL_HS_URL"
  ls_peer() { ${WL_PEER_CMD:-python3 "$here/wl_peer.py"} "$@"; }
  ls_tok="$(mktemp -d)"; ls_rc=0
  for ls_side in A B; do
    if [ "$ls_side" = A ]; then ls_u="$WL_USER_A"; ls_pw="${WL_PASS_A:-}"; else ls_u="$WL_USER_B"; ls_pw="${WL_PASS_B:-}"; fi
    [ -n "$ls_pw" ] || ls_pw="$("${WL_ACCOUNTS_CMD:-$repo/scripts/stand_accounts.sh}" get "$ls_u" --password)"
    printf '%s' "$ls_pw" | ls_peer login "bc_lin_$ls_u" "$ls_tok/$ls_side" >/dev/null 2>&1 || { echo "$ls_side sign-in failed"; ls_rc=1; continue; }
    ls_peer list-stale "$ls_tok/$ls_side" "$ls_side" 2>&1 | sed -E 's/b[ce]_[a-z]+_[a-z0-9]+/<L>/g' || ls_rc=1
    ls_peer logout "$ls_tok/$ls_side" >/dev/null 2>&1 || true
  done
  rm -rf "$ls_tok"; exit "$ls_rc"
fi

: "${WL_BUNDLE:?WL_BUNDLE is not set}" "${WL_HS_DIR:?WL_HS_DIR is not set}" "${WL_HS_URL:?WL_HS_URL is not set}"
: "${WL_SERVER_NAME:?WL_SERVER_NAME is not set}" "${WL_ACCOUNTS:?WL_ACCOUNTS is not set}" "${WL_OUT:?WL_OUT is not set}"
: "${STAND_WL_PARENT:?STAND_WL_PARENT is not set}" "${STAND_WL_CONF:?STAND_WL_CONF is not set}"
sync_wait="${WL_SYNC_WAIT:-40}"; net_wait="${WL_NET_WAIT:-90}"; wait_pct="${WL_WAIT_PCT:-100}"
offline_re="${WL_OFFLINE_RE:-нет (сети|соединения|подключения)|без сети|не удалось|ошибка сети|офлайн|offline|no connection|переподключ|reconnect}"
run="${WL_RUN_ID:-$(date +%H%M%S)}"
out="$WL_OUT/scn-$(date +%Y%m%d-%H%M%S)"
umask 077
mkdir -p "$out"; chmod 700 "$out"
export STAND_WL_RUN="$out/run"; mkdir -p "$STAND_WL_RUN"
table="$out/steps.tsv"; log="$out/scenario.log"; : >"$table"; : >"$log"
export WL_HS_URL STAND_ACCOUNTS_FILE="$WL_ACCOUNTS" STAND_HOMESERVER="$WL_HS_URL"
peer() { ${WL_PEER_CMD:-python3 "$here/wl_peer.py"} "$@"; }
accounts() { "${WL_ACCOUNTS_CMD:-$repo/scripts/stand_accounts.sh}" "$@"; }
t0="$(date +%s)"
steps=0; last_frame=""; prev_frame=""; pids=""; hs_stopped=0; done_flag=0
: "${WL_USER_A:?WL_USER_A is not set: the existing account suffix of side A (user bc_lin_<suffix> in the accounts file); this scenario never registers accounts}"
: "${WL_USER_B:?WL_USER_B is not set: the existing account suffix of side B (user bc_lin_<suffix> in the accounts file); this scenario never registers accounts}"
ua="$WL_USER_A"; ub="$WL_USER_B"; room="scn-$run"; homeA="$out/profile-a"
# API tokens live outside $out (run directories are copied off the node); cleanup logs out and removes them
tokdir="$(mktemp -d)"; tokB="$tokdir/b"
mxid_a="@bc_lin_$ua:$WL_SERVER_NAME"; tokA="$tokdir/a"
# OCR reads the Latin prefix of the room name unreliably (scn- comes out as Cyrillic letters) but the
# digits of the run id reliably: every match on the room keys on the digits, as a whole number.
rkey="${room//[!0-9]/}"; [ -n "$rkey" ] || rkey="$room"
room_re="(^|[^0-9])$rkey([^0-9]|\$)"
say() { printf '%s\n' "$*" >>"$log"; }
pw_of() { accounts get "$1" --password; }

# purpose: Stop everything this run recorded, restart the server if it was stopped.
# input: globals pids, hs_stopped. output: none; sets left. sideEffects: TERM/KILL on recorded pids.
cleanup() {
  local tf lres lbad=""
  # the server must answer before the room is left: a run that died while it was down restarts it first
  if [ "$hs_stopped" = 1 ]; then
    if hs_up || hs_start >>"$log" 2>&1; then hs_stopped=0; else say "cleanup: server restart failed (start.sh rc=$?), the shared server is down"; fi
  fi
  # each side leaves and forgets ITS OWN room, by the id this run recorded (rid, set when B created it);
  # no id, no call. The result is a row in cleanup.tsv and one log line, never the verdict.
  case "${rid:-}" in
    '!'*)
      for tf in "$tokA" "$tokB"; do
        [ -f "$tf" ] || { lbad="$lbad no-session"; continue; }
        lres="$(peer leave "$tf" "$rid" 2>&1 | sed -E 's/b[ce]_[a-z]+_[a-z0-9]+/<L>/g')" || true
        case "$lres" in "left and forgot") ;; *) lbad="$lbad [$lres]" ;; esac
      done
      if [ -z "$lbad" ]; then steps_row "$out/cleanup.tsv" room_cleanup OK "" "A and B left and forgot the run's own room"
      else steps_row "$out/cleanup.tsv" room_cleanup FAIL "" "room not fully left:$lbad"; say "cleanup: room not fully left:$lbad"; fi ;;
  esac
  for tf in "$tokA" "$tokB"; do
    if [ -f "$tf" ]; then peer logout "$tf" >>"$log" 2>&1 || say "cleanup: logout of an API session failed"; fi
  done
  rm -rf "$tokdir" "$out/.toka" "$out/.tokb"
  left="$(teardown_pids "$pids")" || say "teardown: still alive: $left"
}
trap 'exit 130' INT
trap 'exit 143' TERM
trap cleanup EXIT

# purpose: End the run with the one failure line. input: $1 step, $2 reason. sideEffects: exits 1.
fail() {
  steps_row "$table" "$1" FAIL "$last_frame" "${2:-step did not complete}"
  say "FAIL $1 ${2:-}"
  printf 'SCENARIO: FAIL step=%s table=%s\n' "$1" "$table"; exit 1
}
# purpose: Count a step that has a frame of its own. input: $1 name, $2 evidence text.
step() {
  frame_fresh "$last_frame" "$prev_frame" || fail "$1" "no frame of its own for the step"
  steps=$((steps + 1)); say "OK $1: ${2:-}"
  steps_row "$table" "$1" OK "$last_frame" "${2:-}"; prev_frame="$last_frame"
}
# purpose: One frame into $out/<name>.png; fails the step if grim gave none.
shot() { last_frame=""; wl_frame "$out/$1.png" 2>>"$log" && [ -s "$out/$1.png" ] || fail "$2" "no frame could be taken"; last_frame="$out/$1.png"; }
# purpose: Lower-cased text of a frame (Russian and English). input: $1 png.
# Sparse-text OCR of the whole frame skips list rows under the filter chips, so the lower
# 65% is read a second time with the sparse mode that reads list rows. The page mode (psm 3)
# is read too, and the header strip (4-14% of the height) with the block mode: on some
# tesseract builds full-frame segmentation returns next to nothing for a short header on an
# almost empty frame (the first-sync chat list), the strip read is stable there.
ocr() {
  local h; h="$(identify -format '%h' "$1")"
  { magick "$1" -colorspace Gray -resize 200% "$out/.ocr.png" && tesseract "$out/.ocr.png" - -l rus+eng --psm 11 2>/dev/null
    magick "$1" -colorspace Gray -resize 200% "$out/.ocr.png" && tesseract "$out/.ocr.png" - -l rus+eng --psm 3 2>/dev/null
    magick "$1" -crop "x$((h * 10 / 100))+0+$((h * 4 / 100))" +repage -colorspace Gray -resize 300% "$out/.ocr.png" &&
      tesseract "$out/.ocr.png" - -l rus+eng --psm 6 2>/dev/null
    magick "$1" -crop "x$((h * 65 / 100))+0+$((h * 35 / 100))" +repage -colorspace Gray -resize 200% "$out/.ocr.png" &&
      tesseract "$out/.ocr.png" - -l rus+eng --psm 12 2>/dev/null; } |
    python3 -c 'import sys; print(" ".join(sys.stdin.read().split()).lower())'
}
# purpose: The first-sync state of the chat list: the header «Чаты (N)» / "Chats (N)" is on screen and
#   no list is (no search field), i.e. signed in and syncing, not a failure. input: $1 OCR text
#   (lower case, as ocr prints it). output: none; rc 0 if syncing, 1 if not. The "(N)" is required,
#   a bare "чаты" is not enough.
chats_syncing() {
  printf '%s' "$1" | grep -Eq '(чаты|chats) ?[(\[{]? ?[0-9]+' || return 1
  printf '%s' "$1" | grep -Eq 'поиск комнат|вход в barechat|имя пользователя' && return 1
  return 0
}
# purpose: Position of a word in a frame. input: $1 png, $2 word. output: "x y" of its centre, rc 1 if absent.
# Several OCR modes and scales are tried in turn (a single one misses a word now and then);
# for a word with a dash the part after the dash is tried too (the prefix is the unreliable part).
word_at() {
  local t="$out/.w" h r y0 mode scale needle tail
  # from 18%: below the search field (y~161 of 1051) and above the chips row (y~217); the first
  # chat-list row title (y~268, text 260-276) was cut by 25% (=262), at 35% it was cut even earlier
  h="$(identify -format '%h' "$1")"; y0=$((h * ${WORD_AT_TOP:-18} / 100))
  for mode in "12 200" "11 200" "12 300" "6 300"; do
    set -- "$1" "$2" $mode
    magick "$1" -crop "x$((h - y0))+0+$y0" +repage -colorspace Gray -resize "$4%" "$t.png" &&
      tesseract "$t.png" "$t" -l rus+eng --psm "$3" tsv >/dev/null 2>&1
    for needle in "$2" "${2#*-}"; do
      if [ "${WORD_AT_PICK:-first}" = last ]; then
        # the LOWEST match: under a narrowed room list the digits also stand in the search field
        # and in the '1 комната соответствует' line above the row
        r="$(awk -F'\t' -v n="$(printf '%s' "$needle" | tr 'A-Z' 'a-z')" -v s="$(( $4 / 100 ))" '
          $1 == 5 && index(tolower($12), n) { x = int(($7 + $9 / 2) / s); y = int(($8 + $10 / 2) / s) }
          END { if (x != "") print x, y }' "$t.tsv")"
      else
        r="$(_tsv_hit "$t.tsv" "$needle" "$(( $4 / 100 ))" 0)"
      fi
      [ -n "$r" ] && { rm -f "$t.tsv" "$t.png"; printf '%s %s\n' "${r% *}" "$(( ${r#* } + y0 ))"; return 0; }
    done
  done
  rm -f "$t.tsv" "$t.png"; return 1
}
# purpose: Which screen a frame shows. input: $1 OCR text. output: login|list|chat|other.
screen_of() {
  case "$1" in
    *"вход в barechat"*|*"имя пользователя"*) echo login ;;
    *"поиск комнат"*) echo list ;;
    *) echo other ;;
  esac
}
# purpose: Re-shoot every 3 s until the frame's text matches. input: name, step, extended regex, [seconds].
# output: none; rc 1 at the limit. sideEffects: sets last_frame, text.
text=""
# purpose: Does the text match every pattern of a list separated by ' && ' (extended regexes)?
# input: $1 text, $2 the list. output: none; rc 0 if all match.
has_all() {
  local rest="$2" one
  while :; do
    one="${rest%% && *}"
    printf '%s' "$1" | grep -Eq -- "$one" || return 1
    [ "$one" = "$rest" ] && return 0
    rest="${rest#* && }"
  done
}
wait_text() {
  local t=$SECONDS lim=$(( ${4:-$sync_wait} * wait_pct / 100 ))
  while :; do
    shot "$1" "$2"; text="$(ocr "$last_frame")"
    # the erased stub is light italic on the own blue bubble: plain OCR is blind to it (green runs
    # burned the whole window waiting), so a stub wait also reads the own-bubble line
    case "$3" in *удалено*|*deleted*) text="$text $(g_ocr_own_text "$last_frame")" ;; esac
    has_all "$text" "$3" && return 0
    [ $((SECONDS - t)) -ge "$lim" ] && return 1
    sleep 3
  done
}
# purpose: Left click at frame coordinates through the nested sway's own IPC (wtype has no pointer).
# input: x y. output: none; rc 1 if the IPC refused. sideEffects: cursor move, press, release.
click_at() {
  local sock; sock="$(ls "$STAND_WL_RUN"/xdg/sway-ipc.*.sock 2>/dev/null | head -1)"
  [ -n "$sock" ] || return 1
  local ox oy   # frames are cropped to the client area; pointer coordinates are of the whole output
  read -r ox oy <<<"$(wl_frame_origin)"
  swaymsg -s "$sock" seat seat0 cursor set "$(( $1 + ox ))" "$(( $2 + oy ))" >/dev/null || return 1
  sleep 0.6   # the app must see the pointer enter before the button goes down
  swaymsg -s "$sock" seat seat0 cursor press button1 >/dev/null || return 1
  sleep 0.15
  swaymsg -s "$sock" seat seat0 cursor release button1 >/dev/null
}
# the composer's hint; the chat list has no such word. It is faint and OCR often misses it, so a step
# that waits for a unique message text (it carries the run id) must not also require it.
chat_re='сообщение'
frame_size() { identify -format '%w %h' "$1"; }

# purpose: Start the app in the profile with an unlocked, empty-password keyring on its own session
#   bus (the saved session lives in the keyring), and record every pid of it.
# input: $1 profile dir, $2 log file. output: none; appends pids to the global list.
# sideEffects: dbus-run-session, keyring daemon, app; app.pid = the app itself.
app_start() {
  local home="$1" lg="$2" drs i d
  mkdir -p "$home"; chmod 700 "$home"
  rm -f "$STAND_WL_RUN/app.pid" "$home/.keyring.pid"
  XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY=wayland-1 HOME="$home" \
    XDG_DATA_HOME="$home/.local/share" XDG_CONFIG_HOME="$home/.config" GDK_BACKEND=wayland NO_AT_BRIDGE=1 \
    setsid env -u DISPLAY dbus-run-session -- bash -c '
      printf "\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null
      for d in /proc/[0-9]*; do
        [ "$(cat "$d/comm" 2>/dev/null)" = gnome-keyring-d ] &&
          tr "\0" "\n" <"$d/environ" 2>/dev/null | grep -qxF "DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" && echo "${d#/proc/}"
      done >"$3"
      echo $$ >"$1"
      exec "$2/barechat"
    ' _ "$STAND_WL_RUN/app.pid" "$WL_BUNDLE" "$home/.keyring.pid" >"$lg" 2>&1 </dev/null &
  drs=$!
  for i in $(seq 1 40); do [ -s "$STAND_WL_RUN/app.pid" ] && break; sleep 0.5; done
  app_pids="$drs $(cat "$STAND_WL_RUN/app.pid" 2>/dev/null) $(pgrep -P "$drs" -x dbus-daemon | head -1) $(grep -E '^[0-9]+$' "$home/.keyring.pid" 2>/dev/null | head -1)"
  pids="$pids $app_pids"
}
# purpose: Stop the app of app_pids and drop them from the list. output: none.
app_stop() {
  teardown_pids "$app_pids" >/dev/null
  local p; for p in $app_pids; do pids="${pids/ $p/}"; done
  app_pids=""
}

# ---- leftover check before anything starts: a baseline, not a verdict ----
# A shared workstation may carry processes of other people's runs; they are recorded, never
# stopped. The end check must show no pid that the baseline did not have.
lo_cmd="${WL_LEFTOVER_CHECK:-$repo/scripts/leftover_check.py}"
lo_check() { python3 "$lo_cmd" "$1" 2>&1 | head -1; }
lo_pids() { printf '%s' "$1" | sed -n 's/^LEFTOVER: n=[0-9]* pid=\([0-9,]*\) .*/\1/p' | tr ',' ' '; }
lo_start="$(lo_check "$t0")"
base_pids="$(lo_pids "$lo_start")"
steps_row "$table" leftover_start OK "" "baseline: $lo_start"
say "leftover baseline: $lo_start"

# ---- provenance and preconditions ----
[ -x "$WL_BUNDLE/barechat" ] || fail provenance "no executable barechat in the bundle"
if [ -n "${WL_EXPECT_BUILD:-}" ]; then
  grep -q "^commit:[[:space:]]*$WL_EXPECT_BUILD" "$WL_BUNDLE/BASE.txt" 2>/dev/null || fail provenance "BASE.txt does not carry $WL_EXPECT_BUILD"
fi
hs_up() { curl -sf --noproxy '*' --max-time 5 "$WL_HS_URL/_matrix/client/versions" >/dev/null; }
# purpose: Start the server through its start.sh. With WL_HS_TOKEN_SECRET_FILE the token secret
#   is read from that file inside a shell of the server's user (WL_HS_USER, default agent) and
#   exported to start.sh, so access tokens survive a restart; without it the server signs tokens
#   with a key that dies with the process and every session ends at the first restart.
# output: start.sh's own rc. sideEffects: server process.
hs_start() {
  if [ -n "${WL_HS_TOKEN_SECRET_FILE:-}" ]; then
    if [ "$(id -un)" = "${WL_HS_USER:-agent}" ]; then
      # already the server's user: it need not be in sudoers, so no sudo
      bash -c 'export MATRIX_HS_TOKEN_SECRET="$(cat "$1")"; exec "$2"' _ "$WL_HS_TOKEN_SECRET_FILE" "$WL_HS_DIR/start.sh"
    else
      sudo -u "${WL_HS_USER:-agent}" -H bash -c 'export MATRIX_HS_TOKEN_SECRET="$(cat "$1")"; exec "$2"' _ "$WL_HS_TOKEN_SECRET_FILE" "$WL_HS_DIR/start.sh"
    fi
  else
    "$WL_HS_DIR/start.sh"
  fi
}
# purpose: The state of the server for a failure message: pid (WL_HS_PID_FILE, optional) alive?, port bound?
hs_state() {
  local port="${WL_HS_URL##*:}" pid="" alive=no bound=no
  port="${port%%/*}"
  [ -n "${WL_HS_PID_FILE:-}" ] && pid="$(cat "$WL_HS_PID_FILE" 2>/dev/null)"
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && alive=yes
  ss -ltn "sport = :$port" 2>/dev/null | grep -q LISTEN && bound=yes
  echo "pid=${pid:-none} alive=$alive port=$port bound=$bound answers=$(hs_up && echo yes || echo no)"
}
# purpose: Wait (WL_HS_STOP_WAIT s, default 30) until the stopped server is really gone: its pid dead
#   (when WL_HS_PID_FILE is set) and its port free. No signal is sent here. rc 1 with the real state on timeout.
hs_wait_gone() {
  local t=$SECONDS pid="" port="${WL_HS_URL##*:}"
  port="${port%%/*}"
  [ -n "${WL_HS_PID_FILE:-}" ] && pid="$(cat "$WL_HS_PID_FILE" 2>/dev/null)"
  while :; do
    if { [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; } && ! ss -ltn "sport = :$port" 2>/dev/null | grep -q LISTEN; then return 0; fi
    [ $((SECONDS - t)) -ge "${WL_HS_STOP_WAIT:-30}" ] && { echo "old server still there after ${WL_HS_STOP_WAIT:-30}s: $(hs_state)"; return 1; }
    sleep 0.2
  done
}
# purpose: Stop, wait until it is gone, start ONCE with the fixed secret, wait for the answer.
#   start.sh has its own short wait (15 s in the failing runs: it reported "no answer" while the server was
#   still coming up); when it fails the server gets WL_HS_WAIT s (default 60) more to answer. Never a second start.
# output: rc 0 when the server answers; rc 1 with the real state otherwise.
hs_restart() {
  local t src
  "$WL_HS_DIR/stop.sh" || { echo "stop.sh failed: $(hs_state)"; return 1; }
  hs_wait_gone || return 1
  if hs_start; then src=0; else src=$?; fi
  t=$SECONDS
  until hs_up; do
    if [ $((SECONDS - t)) -ge "${WL_HS_WAIT:-60}" ]; then echo "no answer: start.sh rc=$src, ${WL_HS_WAIT:-60}s after it returned: $(hs_state)"; return 1; fi
    sleep 0.5
  done
}
# a server left down by an earlier run is started here; it is shared, so it stays up at the end (hs_stopped stays 0)
if ! hs_up; then
  say "server down before the run: starting it"
  # start.sh may give up on its own short wait while the server is still starting; its rc is
  # reported in the failure, not fatal: the run fails only when the server is still not
  # answering 30 s after start.sh returned (slow bind under load is not a failed run).
  if hs_start >>"$log" 2>&1; then src=0; else src=$?; fi
  t=$SECONDS
  until hs_up; do [ $((SECONDS - t)) -ge 30 ] && fail server "homeserver does not answer before the run: start.sh rc=$src, $(hs_state)"; sleep 1; done
fi
if [ -n "${WL_HS_TOKEN_SECRET_FILE:-}" ]; then
  # sessions must survive the outage later, so the server runs with a fixed token secret from the start
  hs_stopped=1
  hs_restart >>"$log" 2>&1 || fail server "server restarted with the fixed token secret: $(tail -n 1 "$log")"
  hs_stopped=0
  steps_row "$table" server_secret OK "" "server restarted with a fixed token secret"
fi
# the pair already exists and is reused: nothing is registered, ever; each run makes its own room (scn-<run id>)
accounts get "$ua" >/dev/null 2>&1 || fail accounts_a "account of side A is in the accounts file (nothing is registered)"
accounts get "$ub" >/dev/null 2>&1 || fail accounts_b "account of side B is in the accounts file (nothing is registered)"

# ---- 1 start, first frame, login form ----
wl_nested_start >>"$log" 2>&1 || fail start_sway "nested sway started"
pids="$pids $(cat "$STAND_WL_RUN/sway.pid")"
app_start "$homeA" "$out/app-a1.log"
wl_wait_first_frame "$out/app-a1.log" 90 2>>"$log" || fail start_a "first frame of the app"
wait_text 01-start-a start_a 'вход в barechat|имя пользователя' 30 || fail start_a "login form shown after start"
step start_a "login form"

# ---- 2 sign in ----
# A typed line may lose its last key; a wrong address shows as "could not reach the server"
# in the app. That is a failure of the driving, so the whole form is typed again (3 tries).
signed=0; lnote="chat list after sign-in"; lt=$SECONDS
for try in 1 2 3; do
  if [ "$try" -gt 1 ]; then
    # nothing is typed unless the login form is proven to be on screen: a password must never reach the chat composer
    if ! wait_text "02-login-a-retry$try" login_a 'вход в barechat|имя пользователя' 5; then
      # a slow first sync paints the list after the wait of the earlier attempt: that is signed in, nothing is typed
      if printf '%s' "$text" | grep -Eq 'поиск комнат'; then
        lnote="chat list after sign-in; shown after $((SECONDS - lt))s, only on the check before retry $try, nothing retyped"
        signed=1; break
      fi
      if chats_syncing "$text"; then
        # signed in, the first sync is still running (header, spinner, no rows): wait, bounded by the sync wait
        if wait_text "02-login-a-sync" login_a 'поиск комнат' "$sync_wait"; then
          lnote="chat list after sign-in; first-sync spinner for $((SECONDS - lt))s at retry $try, list shown, nothing retyped"
          signed=1; break
        fi
        fail login_a "signed in but still first-sync spinner after $((SECONDS - lt))s (header «Чаты (N)», no list rows; sync wait $((sync_wait * wait_pct / 100))s over)"
      fi
      fail login_a "sign-in left the login form but the chat list is not shown: neither the login form nor the chat list is on screen at retry $try, seen: $(printf '%s' "$text" | tr '\n' ' ' | cut -c1-120)"
    fi
    wl_input key shift+Tab; wl_input key shift+Tab
  fi
  wl_input key ctrl+a; printf '%s' "$WL_HS_URL" | wl_input type; sleep 0.5
  wl_input key Tab; wl_input key ctrl+a; printf '%s' "bc_lin_$ua" | wl_input type; sleep 0.5
  wl_input key Tab; wl_input key ctrl+a; pw_of "$ua" | tr -d '\n' | wl_input type; sleep 0.5
  wl_input key Return
  say "login attempt $try"
  wait_text 02-login-a login_a "поиск комнат" 40 && { signed=1; break; }
done
[ "$signed" = 1 ] || fail login_a "chat list shown after sign-in"
step login_a "$lnote"

# ---- 3 B creates the room and invites A; A sees and joins it ----
pw_of "$ub" | tr -d '\n' | peer login "bc_lin_$ub" "$tokB" >>"$log" 2>&1 || fail b_login "side B signed in over the API"
# A's own pending invites of earlier scn-/lite- rooms are declined first, so that only this run's invite is listed
pw_of "$ua" | tr -d '\n' | peer login "bc_lin_$ua" "$tokA" >>"$log" 2>&1 || fail a_cleanup "side A signed in over the API"
dec="$(peer decline-old "$tokA" "$room")" || fail a_cleanup "leftover invites of A declined: $dec"
say "leftover invites: $dec"
rid="$(peer create "$tokB" "$room" "$mxid_a" ${WL_GATES:+enc})" || fail b_room "side B created the room"
case "$rid" in '!'*) ;; *) fail b_room "room id returned: $rid" ;; esac
enc="$(peer enc "$tokB" "$rid")"
say "room encryption: $enc"
# A's account keeps the rooms of every earlier run, so this run's row is not reliably in the first
# viewport: the room search field is narrowed to the run's own room name first (the field sits in
# the app bar, above the rows word_at reads by default). The app may still hold an earlier
# run's invites until its next sync; the filter hides them.
shot 03-search-a invite_a
xy="$(WORD_AT_TOP=0 word_at "$last_frame" "комнат")" || fail invite_a "room search field found in the frame"
# shellcheck disable=SC2086
set -- $xy
click_at "$1" "$2"; sleep 1
wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
# Only this run's own room name proves the invite: the generic banner also matches an invite
# left over from an earlier run.
wait_text 03-invite-a invite_a "$room_re" || {
  case "$text" in
    *"требуют вашего внимания"*|*lite-*) fail invite_a "invite to $room not listed on A; saw foreign invites only" ;;
    *) fail invite_a "invite to $room not listed on A" ;;
  esac
}
step invite_a "invite row of $room; room state: $enc; leftover invites of A: $dec"

# ---- 4 A accepts the invite and opens the room ----
# The Accept button sits under the room's name in the row; its own small text is not
# reliably read, so the click is anchored on the name found in the frame. The proof that
# it worked is on the server: A is among the room's joined members.
xy="$(WORD_AT_TOP=20 word_at "$last_frame" "принять")" || fail join_a "Accept button found in the frame"
# shellcheck disable=SC2086
set -- $xy
click_at "$1" "$2" || fail join_a "click through the nested sway IPC"
jr="$(peer joined "$tokB" "$rid" "$mxid_a" 30)" || fail join_a "A among the joined members of the room: $jr"
# Opening the room is the oracle that the join reached the app: a chat screen has the composer.
# Observed on this build in most runs: the list keeps the invite row after the app's own Accept
# (the server has A joined and sends the join in sync); tapping the stale row opens the invite
# dialog, not the chat. Then Accept is pressed in that dialog and the room is tapped again.
# How many dialog Accepts were needed goes into the evidence, so the defect stays in the table.
dlg=0; opened=0
for i in 1 2 3 4; do
  shot 04-list-a join_a
  # the chat may have opened after an earlier tap, later than the wait: do not look for a list row then
  if ocr "$last_frame" | grep -Eq -- "$chat_re"; then opened=1; break; fi
  xy="$(WORD_AT_TOP=20 WORD_AT_PICK=last word_at "$last_frame" "$rkey")" || { sleep 5; continue; }
  # shellcheck disable=SC2086
  set -- $xy; click_at "$1" "$2"; sleep 3
  shot 05-chat-a open_a; text="$(ocr "$last_frame")"
  if printf '%s' "$text" | grep -Eq -- "$chat_re"; then opened=1; break; fi
  if printf '%s' "$text" | grep -q "room id"; then
    # the dialog is centred; its white-on-blue Accept is not read by OCR, so it is placed by fraction
    read -r w h <<<"$(frame_size "$last_frame")"
    click_at "$(( w * 65 / 100 ))" "$(( h * 58 / 100 ))"; dlg=$((dlg + 1)); sleep 6
  fi
done
[ "$opened" = 1 ] || fail open_a "chat screen (composer) shown after tapping the room (invite dialogs accepted: $dlg)"
step join_a "A joined on the server ($jr); room opened into a chat; invite-dialog Accepts needed: $dlg"
# the frame must say what the server says about encryption: this room is plain
sleep 1; shot 06-chat-room-state room_state; text="$(ocr "$last_frame")"
case "$enc" in
  plain) printf '%s' "$text" | grep -q "не защищена сквозным шифрованием" || fail room_state "frame says the room is not end-to-end encrypted (server: plain)" ;;
  encrypted*) [ "${WL_GATES:-0}" = 1 ] || fail room_state "room expected plain, server says: $enc"
    printf '%s' "$text" | grep -q "не защищена сквозным шифрованием" && fail room_state "server says $enc but the frame says the room is not encrypted" ;;
  *) fail room_state "room expected plain, server says: $enc" ;;
esac
step room_state "server ($enc) and the chat frame agree on the room's encryption"
if [ "${WL_GATES:-0}" = 1 ]; then
  # shellcheck source=wl_gates.sh
  . "$here/wl_gates.sh"
fi

# purpose: Type a line into the open chat's composer and send it with Return.
# input: $1 text, $2 step. The text is read back from a frame before Return (a key may be lost).
# output: none. sideEffects: click, typing, Return; fails the step if the text never showed.
send_a() {
  local ok=0 w h i
  read -r w h <<<"$(frame_size "$last_frame")"
  click_at "$(( w / 2 ))" "$(( h - 35 ))" || fail "$2" "click on the composer"
  sleep 0.5
  for i in 1 2 3; do
    wl_input key ctrl+a
    printf '%s' "$1" | wl_input type; sleep 1
    shot "typed-$2" "$2"; text="$(ocr "$last_frame")"
    case "$text" in *"$1"*) ok=1; break ;; esac
  done
  [ "$ok" = 1 ] || fail "$2" "typed text visible in the composer before Return"
  wl_input key Return; sleep 2
}

# ---- 5 B writes, A shows it ----
mb="hello-from-b-$run"
peer send "$tokB" "$rid" "$mb" >>"$log" 2>&1 || fail b_to_a "side B sent a message"
wait_text 07-b-to-a b_to_a "$mb" || fail b_to_a "B's message shown in A's chat"
step b_to_a "B sent $mb through the server; A's chat shows it"

# ---- 6 A writes, B receives ----
ma="hello-from-a-$run"
send_a "$ma" a_to_b
shot 08-a-to-b a_to_b
fw="$(peer wait "$tokB" "$rid" "$ma" 40 "bc_lin_$ua")" || fail a_to_b "B received A's message on the server: $fw"
step a_to_b "B read A's message on the server ($fw); frame is A's chat after sending"

# ---- 7 restart A with its saved session ----
app_stop
app_start "$homeA" "$out/app-a2.log"
wl_wait_first_frame "$out/app-a2.log" 90 2>>"$log" || fail restart_a "first frame of the restarted app"
wait_text 09-restart-a restart_a "поиск комнат" 60 || fail restart_a "chat list shown after restart"
printf '%s' "$text" | grep -Eq 'вход в barechat|имя пользователя' && fail restart_a "sign-in form shown after restart"
# The room is waited for, not looked up once: the list can paint before the room does. A room that
# shows only after waiting is a finding of its own (a room joined just before quitting is missing
# from the restored cache), so the delay goes into the step note and is never hidden.
# A's fixed account keeps old rooms with unread messages, and the list puts unread rooms above this
# (already read) room by design, so the room is looked up through the list's search field.
xy="$(WORD_AT_TOP=0 word_at "$last_frame" "комнат")" || fail restart_a "room search field found in the frame after restart"
# shellcheck disable=SC2086
set -- $xy
rt=$SECONDS; rlim=$(( sync_wait * wait_pct / 100 ))
click_at "$1" "$2"; sleep 1
wl_input key ctrl+a; printf '%s' "$room" | wl_input type; sleep 2
shot 09-restart-a restart_a
until xy="$(word_at "$last_frame" "$rkey")"; do
  [ $((SECONDS - rt)) -ge "$rlim" ] && fail restart_a "room $room in the list after restart, not shown within $((SECONDS - rt))s"
  sleep 3; shot 09-restart-a restart_a
done
rdelay=$((SECONDS - rt))
if [ "$rdelay" -gt 0 ]; then rnote="room shown after ${rdelay}s, found through search"; else rnote="room shown on the first frame, found through search"; fi
step restart_a "list with $room shown after restart, no sign-in form; $rnote"
# the row is tapped until the chat screen is up (a list row shows the last message too, so the
# text alone would prove nothing); the first tap after a restart is sometimes not taken
for i in 1 2 3; do
  # shellcheck disable=SC2086
  set -- $xy; click_at "$1" "$2"
  wait_text 10-restart-chat restart_chat "$ma && $mb" 12 && break
  shot 09b-restart-list restart_chat; xy="$(word_at "$last_frame" "$rkey")" || true
done
printf '%s' "$text" | grep -q "$ma" || fail restart_chat "A's own message shown in the chat after restart"
printf '%s' "$text" | grep -q "$mb" || fail restart_chat "B's message shown in the chat after restart"
step restart_chat "both messages shown after restart"

# ---- 8 server outage and recovery ----
hs_stopped=1
"$WL_HS_DIR/stop.sh" >>"$log" 2>&1 || fail net_down "server stopped by stop.sh"
hs_up && fail net_down "server no longer answers after stop.sh"
t=$SECONDS
while :; do
  shot 11-net-down net_down; text="$(ocr "$last_frame")"
  say "offline poll: ${text:0:300}"
  printf '%s' "$text" | grep -Eq -- "$offline_re" && break
  [ $((SECONDS - t)) -ge "$net_wait" ] && fail net_down "app shows a no-network state (regex: $offline_re)"
  sleep 4
done
step net_down "server stopped; app shows: $(printf '%s' "$text" | grep -Eo -- "$offline_re" | head -1)"
# same rule as the pre-run gate: a nonzero rc from start.sh (its own short wait expired) is not
# fatal while the server may still bind; the run fails only if it is not answering after 30 s
if hs_start >>"$log" 2>&1; then src=0; else src=$?; fi
hs_stopped=0
t=$SECONDS
until hs_up; do [ $((SECONDS - t)) -ge 30 ] && fail net_up "server answers after start.sh: start.sh rc=$src, $(hs_state)"; sleep 1; done
t=$SECONDS
while :; do
  shot 12-net-up net_up; text="$(ocr "$last_frame")"
  # A stays in the chat here, where there is no "synchronized" label (that is the list footer):
  # the no-network marker net_down saw must be gone from a frame that is still the chat (composer)
  # or the list (synchronized); send_after/recv_after then prove sync through the server.
  if ! printf '%s' "$text" | grep -Eq -- "$offline_re" && printf '%s' "$text" | grep -Eq "синхронизировано|сообщение"; then break; fi
  [ $((SECONDS - t)) -ge "$net_wait" ] && fail net_up "app back to the synchronized state after the server returned"
  sleep 4
done
be="$(peer enc "$tokB" "$rid")" || fail net_up "side B's session survived the server restart (a restart without a fixed token secret ends every session): $be"
step net_up "server back; app no longer shows the no-network state; B's session survived the restart"
sleep "${WL_UP_SETTLE:-0}"   # seconds the app is given after it reports itself synchronized
mr="after-outage-a-$run"
send_a "$mr" send_after
shot 13-send-after send_after
fw="$(peer wait "$tokB" "$rid" "$mr" 60 "bc_lin_$ua")" || fail send_after "B received A's message sent after the outage: $fw"
step send_after "B read A's message after the outage ($fw)"
mn="after-outage-b-$run"
peer send "$tokB" "$rid" "$mn" >>"$log" 2>&1 || fail recv_after "side B sent a message after the outage"
wait_text 14-recv-after recv_after "$mn" 60 || fail recv_after "B's message after the outage shown in A's chat"
step recv_after "A's chat shows B's message sent after the outage"

# ---- finish: stop what this run started, then the shared leftover check ----
left="$(teardown_pids "$pids")" || fail teardown "all processes of this run stopped (alive: $left)"
pids=""
lo_end="$(lo_check "$(date +%s)")"
new=""
for p in $(lo_pids "$lo_end"); do case " $base_pids " in *" $p "*) ;; *) new="$new $p" ;; esac; done
[ -z "$new" ] || fail leftover_end "processes not in the start baseline:$new ($lo_end)"
steps_row "$table" leftover_end OK "" "no new leftover; $lo_end"
done_flag=1
printf 'SCENARIO: OK steps=%s table=%s\n' "$steps" "$table"
