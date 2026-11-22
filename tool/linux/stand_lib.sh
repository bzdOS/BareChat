#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAND_LIB
# purpose: Pure helpers of the stand scenario that can be called without a stand:
#   find a room row in an OCR table, classify a frame as list/chat/login/splash,
#   check that the X displays are free and that nothing of an earlier run lives,
#   stop only the Xvfb processes this run started, write the steps table, decide
#   whether a step has a frame of its own, probe a loopback port.
# intent: A click goes to where the frame shows the row, never to a fixed point;
#   "chat is open" is decided by the composer and back arrow, which the chat
#   list does not have, not by a room name that the list shows too.
# context: Sourced by stand_scenario.sh and by test_stand_lib.sh. Needs ImageMagick
#   `convert` for pixel probes. STAND_X11_DIR overrides the socket directory.
# END_STAND_LIB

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
# purpose: Tell from lower-cased OCR text of a frame whether the screen says the room is not encrypted.
# input: $1 OCR text. output: none. rc 0 if such a sentence is present.
frame_says_unencrypted() { printf '%s' "$1" | grep -Eq 'не зашифрован|not encrypted|unencrypted'; }
