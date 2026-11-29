#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAND_LIB
# purpose: Pure helpers of the stand scenario that can be called without a stand:
#   find a room row in an OCR table, classify a frame as list/chat/login/splash,
#   check that the X displays are free and that nothing of an earlier run lives,
#   stop only the Xvfb processes this run started, write the steps table, decide
#   whether a step has a frame of its own, probe a loopback port, and read a
#   room's state from a homeserver base URL (curl from PATH, any URL: no stand
#   needed to call it, a stub in tests).
# intent: A click goes to where the frame shows the row, never to a fixed point;
#   "chat is open" is decided by the composer and back arrow, which the chat
#   list does not have, not by a room name that the list shows too.
# context: Sourced by stand_scenario.sh and by test_stand_lib.sh. Needs ImageMagick
#   `convert` for pixel probes. STAND_X11_DIR overrides the socket directory.
# END_STAND_LIB

# START_SCENARIO_ROOM_NAME
# purpose: Name of the room one scenario run creates.
# input: $1 optional epoch seconds (default: now).
# output: "scen-<DDHHMMSS>" on stdout, local time, one token (one hyphen).
# sideEffects: none.
# CONTRACT: the day of the month is in the name because the fixed account pair keeps every
#   earlier run's room on the server and rooms are found by name; HHMMSS alone met an older
#   room started at the same second of another day. Same format as the Windows twin.
scenario_room_name() {
  if [ -n "${1:-}" ]; then date -d "@$1" +scen-%d%H%M%S; else date +scen-%d%H%M%S; fi
}
# END_SCENARIO_ROOM_NAME

# purpose: Find the room row in a tesseract tsv table.
# input: $1 tsv file, $2 room name, $3 scale the frame had when OCR ran (default 1),
#   $4 smallest centre y in frame pixels (default 150: skips the search field,
#   which shows the same text).
# output: "<x> <y>" of the centre of the first match, in frame pixels; rc 1 if none.
# sideEffects: none.
find_row() {
  local tsv="$1" name="$2" scale="${3:-1}" miny="${4:-150}" r
  r="$(_tsv_hit "$tsv" "$name" "$scale" "$miny")"
  [ -n "$r" ] || r="$(_tsv_hit "$tsv" "${name%%-*}-" "$scale" "$miny")"
  [ -n "$r" ] || return 1
  printf '%s\n' "$r"
}

# purpose: First word whose text contains the needle, below miny.
# input: tsv file, needle, scale, miny.
# output: "<x> <y>" or nothing.
# sideEffects: none.
_tsv_hit() {
  awk -F'\t' -v n="$(printf '%s' "$2" | tr 'A-Z' 'a-z')" -v s="$3" -v m="$4" '
    $1 == 5 && index(tolower($12), n) {
      x = int(($7 + $9 / 2) / s); y = int(($8 + $10 / 2) / s)
      if (y > m) { print x, y; exit }
    }' "$1"
}

# purpose: Brightness 0-255 of one pixel of a frame.
# input: png, x, y.
# output: integer on stdout.
# sideEffects: none.
pixel_lum() {
  convert "$1" -crop 1x1+"$2"+"$3" +repage -format '%[fx:int(255*luminance)]' info: 2>/dev/null
}

# purpose: Classify a frame.
# input: $1 png, $2 OCR text of it, lower-cased.
# output: chat | splash | login | list. chat = grey composer pill at the bottom and
#   a dark back arrow top-left; neither exists in the chat list, which shows the
#   room name and last message too.
# sideEffects: none.
classify_frame() {
  local pill arrow
  pill="$(pixel_lum "$1" 700 688)"; arrow="$(pixel_lum "$1" 24 36)"
  if [ "${pill:-255}" -lt 235 ] && [ "${arrow:-255}" -lt 140 ]; then echo chat; return 0; fi
  case "$2" in
    *"starting barechat"*) echo splash ;;
    *barechat*) echo login ;;
    *) echo list ;;
  esac
}

# purpose: Is an X display unused?
# input: $1 display like :172.
# output: reason on stdout when taken; rc 1 if taken, 0 if free.
# sideEffects: none.
display_free() {
  local n="${1#:}" dir="${STAND_X11_DIR:-/tmp/.X11-unix}" x
  if [ -e "$dir/X$n" ]; then echo "socket $dir/X$n exists"; return 1; fi
  for x in $(pgrep -x Xvfb); do
    if tr '\0' '\n' <"/proc/$x/cmdline" 2>/dev/null | grep -qx -- ":$n"; then echo "Xvfb pid $x serves :$n"; return 1; fi
  done
  return 0
}

# purpose: Is a client of an earlier run of this out directory still alive?
# input: $1 out directory.
# output: reason on stdout when one is; rc 1 if so, 0 if none.
# sideEffects: reads /proc/*/environ.
no_stale_clients() {
  local p
  for p in /proc/[0-9]*; do
    [ "$(cat "$p/comm" 2>/dev/null)" = barechat ] || continue
    if tr '\0' '\n' <"$p/environ" 2>/dev/null | grep -aq -- "^HOME=$1/"; then
      echo "client pid ${p#/proc/} still runs with HOME under $1"; return 1
    fi
  done
  return 0
}

# purpose: Stop one Xvfb that this run started.
# input: $1 pid recorded by stand_session.sh.
# output: none.
# sideEffects: kill; refuses a pid whose process is not an Xvfb any more.
kill_own_xvfb() {
  [ -n "${1:-}" ] || return 0
  [ "$(cat "/proc/$1/comm" 2>/dev/null)" = Xvfb ] || return 0
  kill "$1" 2>/dev/null
  return 0
}

# purpose: Append one row to the steps table.
# input: $1 table file, $2 step, $3 OK|FAIL, $4 frame file, $5 reason (may be empty).
# output: none.
# sideEffects: appends `step<TAB>status<TAB>frame<TAB>reason`; tabs and newlines in the reason become spaces.
steps_row() {
  printf '%s\t%s\t%s\t%s\n' "$2" "$3" "$4" "$(printf '%s' "${5:-}" | tr '\t\n' '  ')" >>"$1"
}

# purpose: Does a step have a frame of its own?
# input: $1 frame file of the step, $2 frame file of the previous counted step.
# output: none; rc 0 if the file exists, is not empty and is not the previous step's.
# sideEffects: none.
frame_fresh() {
  [ -n "${1:-}" ] && [ -s "$1" ] && [ "$1" != "${2:-}" ]
}

# purpose: Does something accept TCP connections on 127.0.0.1:<port>?
# input: $1 port; $2 optional address (default 127.0.0.1).
# output: none; rc 0 if a connection was accepted.
# sideEffects: one short connection.
port_listens() {
  (exec 3<>"/dev/tcp/${2:-127.0.0.1}/$1") 2>/dev/null
}

# purpose: Are two snapshots of the same screen area the same, up to a blinking caret?
# input: $1 png, $2 png (same size), $3 most pixels that may differ (default 0).
#   Colour differences under 5% are ignored (anti-aliasing noise).
# output: none; rc 0 if at most $3 pixels differ, 1 if more or a file is unreadable.
# sideEffects: none.
region_settled() {
  local n
  n="$(compare -fuzz 5% -metric AE "$1" "$2" null: 2>&1)"; n="${n%% *}"; n="${n%%.*}"
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  [ "$n" -le "${3:-0}" ]
}

# purpose: Is a process alive (not a zombie)?
# input: $1 pid. output: none; rc 0 if alive; pids 0 and 1 and non-numbers are never alive.
# sideEffects: none.
pid_alive() {
  local st
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -gt 1 ] || return 1
  st="$(sed -n 's/^State:[[:space:]]*\(.\).*/\1/p' "/proc/$1/status" 2>/dev/null)"
  [ -n "$st" ] && [ "$st" != Z ]
}

# purpose: Stop exactly the listed pids: TERM, a pause, KILL, then check none is left.
# input: $1 space-separated pids (recorded by this run), $2 pause in tenths of a second
#   (default 15). TEARDOWN_SIGNAL replaces the `kill` command (tests only).
# output: the pids still alive after KILL, space-separated; rc 1 if any, else rc 0.
# sideEffects: signals only the pids given; never selects a process by name.
teardown_pids() {
  local sig="${TEARDOWN_SIGNAL:-kill}" p i alive=""
  for p in $1; do pid_alive "$p" && $sig -s TERM "$p" 2>/dev/null; done
  for i in $(seq 1 "${2:-15}"); do
    alive=""; for p in $1; do pid_alive "$p" && alive="$alive $p"; done
    [ -z "$alive" ] && return 0
    sleep 0.1
  done
  for p in $alive; do $sig -s KILL "$p" 2>/dev/null; done
  for i in $(seq 1 20); do
    alive=""; for p in $1; do pid_alive "$p" && alive="$alive $p"; done
    [ -z "$alive" ] && return 0
    sleep 0.1
  done
  printf '%s\n' "${alive# }"
  return 1
}

# purpose: Tell from the m.room.encryption state reply whether a room is encrypted.
# input: $1 the reply body of GET .../state/m.room.encryption.
# output: none. rc 0 only if the reply names the megolm algorithm (an M_NOT_FOUND reply, empty or other text is rc 1).
room_state_encrypted() { printf '%s' "$1" | grep -q '"algorithm" *: *"m.megolm.v1.aes-sha2"'; }

# START_API_ROOM_STATE
# purpose: The stand's own view of one room: a fresh API login of a scenario side
#   under a separate device id, the room found by name among the side's joined
#   rooms, then the m.room.encryption state body. curl comes from PATH (a stub
#   in tests). Every request carries `--noproxy '*'`: the stand is LAN-local
#   and a proxy in the caller's environment must never see its address.
# input: $1 homeserver base URL, $2 user name, $3 password (goes to curl on
#   stdin inside the login body, never in a process argument), $4 room name,
#   $5 log file the requests' notes are appended to.
# output: on success "<room id>\n<encryption body>" on stdout — the room id is
#   the raw `!local:server` form for the caller's table and logs; every URL
#   carries the percent-encoded copy (`urllib.parse.quote(..., safe="")`, so
#   `!room:server` goes out as `%21room%3Aserver`) — the state endpoints sit
#   under /rooms/<id>/ and a raw id in the URL is the regression this locks.
#   On failure the human reason goes to stdout and the rc is 1 (the caller maps
#   it to FAIL step=chat_encrypted).
# sideEffects: appends request errors to the log file; one login POST and up to
#   1+N state GETs against the homeserver.
api_room_state() {
  local hs="$1" user="$2" pw="$3" room="$4" log="$5" tok rid renc nm rr r
  tok="$(printf '{"type":"m.login.password","identifier":{"type":"m.id.user","user":"%s"},"password":"%s","device_id":"STANDCHECK"}' "$user" "$(printf '%s' "$pw" | tr -d '\n')" |
    curl -sS --noproxy '*' --max-time 20 -X POST -H 'Content-Type: application/json' --data @- "$hs/_matrix/client/v3/login" 2>>"$log" |
    python3 -c 'import sys,json; print(json.load(sys.stdin).get("access_token",""))' 2>>"$log")"
  [ -n "$tok" ] || { printf 'API login of A for the room state\n'; return 1; }
  rid=""; renc=""
  for r in $(curl -sS --noproxy '*' --max-time 20 -H "Authorization: Bearer $tok" "$hs/_matrix/client/v3/joined_rooms" | python3 -c 'import sys,json; print(" ".join(json.load(sys.stdin).get("joined_rooms",[])))'); do
    rr="$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1],safe=""))' "$r")"
    nm="$(curl -sS --noproxy '*' --max-time 20 -H "Authorization: Bearer $tok" "$hs/_matrix/client/v3/rooms/$rr/state/m.room.name")"
    case "$nm" in *"\"$room\""*) rid="$r"; renc="$rr"; break ;; esac
  done
  [ -n "$rid" ] || { printf 'room %s found among A'\''s joined rooms\n' "$room"; return 1; }
  printf '%s\n%s' "$rid" "$(curl -sS --noproxy '*' --max-time 20 -H "Authorization: Bearer $tok" "$hs/_matrix/client/v3/rooms/$renc/state/m.room.encryption")"
}
# END_API_ROOM_STATE

# purpose: Tell from lower-cased OCR text of a frame whether the screen says the room is not encrypted.
# input: $1 OCR text. output: none. rc 0 if such a sentence is present.
frame_says_unencrypted() { printf '%s' "$1" | grep -Eq 'не зашифрован|not encrypted|unencrypted'; }
