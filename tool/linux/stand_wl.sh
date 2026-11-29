#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAND_WL
# purpose: Input and frame layer for a nested sway: sway runs inside a restricted parent
#   compositor socket, the app runs on the nested socket, input is wtype, frames are grim.
# intent: Backend is chosen by STAND_IO (x or wayland); x keeps xdotool and import.
#   Input is allowed only after the app log shows the first-frame line (wl_wait_first_frame).
#   The secret goes to wtype through stdin, never through argv.
# context: Sourced by wl_probe.sh and test_stand_wl.sh. Env: STAND_IO, STAND_WL_RUN
#   (run dir), STAND_WL_PARENT (parent socket), STAND_WL_CONF (sway config), STAND_WL_RENDERER.
# END_STAND_WL

# purpose: Is the wayland backend selected. output: rc 0 if yes.
wl_on() { [ "${STAND_IO:-x}" = wayland ]; }

# purpose: Fail with a clear message when a required variable is empty.
# input: variable names. output: rc 1 and message on stderr.
wl_need() { local v; for v in "$@"; do [ -n "${!v:-}" ] || { echo "stand_wl: $v is not set" >&2; return 1; }; done; }

# purpose: Stop a process recorded in a pid file (TERM, then KILL), remove the file.
# input: $1 pid file. output: none. sideEffects: signals one pid.
wl_kill_pidfile() {
  local f="$1" p i
  [ -s "$f" ] || { rm -f "$f"; return 0; }
  p="$(cat "$f")"
  kill "$p" 2>/dev/null
  for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$p" 2>/dev/null || break; sleep 0.3; done
  kill -0 "$p" 2>/dev/null && kill -9 "$p" 2>/dev/null
  rm -f "$f"
}

# purpose: Start the nested sway over the parent socket and wait for its own socket.
# input: STAND_WL_RUN, STAND_WL_PARENT, STAND_WL_CONF, optional STAND_WL_SWAY_WAIT (s, default 20),
#   STAND_WL_SETTLE (s after the socket appears, default 4: the output needs time before the app starts).
# output: rc 0 when the socket exists. sideEffects: sway process, pid in $STAND_WL_RUN/sway.pid.
wl_nested_start() {
  wl_need STAND_WL_RUN STAND_WL_PARENT STAND_WL_CONF || return 1
  mkdir -p "$STAND_WL_RUN/xdg"; chmod 700 "$STAND_WL_RUN/xdg"
  XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY="$STAND_WL_PARENT" WLR_BACKENDS=wayland \
    WLR_RENDERER="${STAND_WL_RENDERER:-pixman}" setsid sway -c "$STAND_WL_CONF" \
    >"$STAND_WL_RUN/sway.log" 2>&1 </dev/null &
  echo $! >"$STAND_WL_RUN/sway.pid"
  local i
  for i in $(seq "$(( ${STAND_WL_SWAY_WAIT:-20} * 5 ))"); do
    [ -e "$STAND_WL_RUN/xdg/wayland-1" ] && { sleep "${STAND_WL_SETTLE:-4}"; return 0; }
    kill -0 "$(cat "$STAND_WL_RUN/sway.pid")" 2>/dev/null || { echo "stand_wl: nested sway exited early, see its log" >&2; return 1; }
    sleep 0.2
  done
  echo "stand_wl: nested sway socket did not appear in ${STAND_WL_SWAY_WAIT:-20}s" >&2; return 1
}

# purpose: Start the app on the nested socket.
# input: $1 binary, $2 log file, STAND_WL_RUN. output: none. sideEffects: app process, pid in app.pid.
wl_app_start() {
  local bin="$1" log="$2"
  rm -rf "$STAND_WL_RUN/app-home"; mkdir -p "$STAND_WL_RUN/app-home"
  XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY=wayland-1 HOME="$STAND_WL_RUN/app-home" \
    GDK_BACKEND=wayland NO_AT_BRIDGE=1 setsid env -u DISPLAY -u DBUS_SESSION_BUS_ADDRESS "$bin" >"$log" 2>&1 </dev/null &
  echo $! >"$STAND_WL_RUN/app.pid"
}

# purpose: Wait until the app log has the first-frame line; no input may precede this.
# input: $1 log file, $2 timeout s (default 60). output: rc 0, or rc 1 with the reason on stderr.
wl_wait_first_frame() {
  local log="$1" t="${2:-60}" i pid
  for i in $(seq "$(( t * 5 ))"); do
    grep -q "first frame rendered" "$log" 2>/dev/null && return 0
    pid="$(cat "$STAND_WL_RUN/app.pid" 2>/dev/null)"
    [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null && { echo "stand_wl: app exited before the first frame, see $log" >&2; return 1; }
    sleep 0.2
  done
  echo "stand_wl: no 'first frame rendered' in $log within ${t}s" >&2; return 1
}

# purpose: Send keys (xdotool syntax: ctrl+a, Return) or text on the nested display.
# input: $1 key|type, rest the spec; type reads the text from stdin. output: none.
wl_input() {
  local kind="$1"; shift
  wl_on || { if [ "$kind" = key ]; then DISPLAY="${STAND_IO_DISPLAY:-}" xdotool key "$@"; else DISPLAY="${STAND_IO_DISPLAY:-}" xdotool type --delay 25 --file -; fi; return; }
  export XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY=wayland-1
  if [ "$kind" = type ]; then wtype -d 25 -; return; fi
  local spec key mods=() a=() m
  for spec in "$@"; do
    key="${spec##*+}"; mods=(); a=()
    [ "$key" != "$spec" ] && IFS=+ read -r -a mods <<<"${spec%+*}"
    for m in "${mods[@]}"; do a+=(-M "$m"); done
    a+=(-k "$key")
    for m in "${mods[@]}"; do a+=(-m "$m"); done
    wtype "${a[@]}"
  done
}

# purpose: Client-area geometry "X,Y WxH" of the app view in the nested sway, read live.
# input: STAND_WL_RUN. output: the geometry on stdout, rc 0; rc 1 when it cannot be read.
# context: window_rect is the client area relative to rect; without it, rect minus the deco_rect height.
wl_client_geom() {
  local tree
  tree="$(XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$(ls "$STAND_WL_RUN"/xdg/sway-ipc.*.sock 2>/dev/null | head -1)" swaymsg -t get_tree 2>/dev/null)" || return 1
  printf '%s' "$tree" | jq -er '
    [.. | objects | select((.nodes // []) == [] and (.floating_nodes // []) == [] and (.pid // 0) > 0 and (.rect.width // 0) > 0)]
    | (map(select(.focused)) + .) | .[0]
    | if (.window_rect.width // 0) > 0 then
        "\(.rect.x + .window_rect.x),\(.rect.y + .window_rect.y) \(.window_rect.width)x\(.window_rect.height)"
      else (.deco_rect.height // 0) as $d
        | "\(.rect.x),\(.rect.y + $d) \(.rect.width)x\(.rect.height - $d)" end' 2>/dev/null
}

# purpose: One frame of the nested display, cropped to the app client area (no sway border or title).
# input: $1 png path. output: none. sideEffects: $STAND_WL_RUN/frame.origin holds the crop's "X Y" (pointer
# coordinates found in a frame need it added). context: geometry is read at every call; on failure one warning and a full frame.
wl_frame() {
  if wl_on; then
    local g
    if g="$(wl_client_geom)" && [ -n "$g" ]; then
      XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY=wayland-1 grim -g "$g" "$1" &&
        { echo "${g%% *}" | tr , ' ' >"$STAND_WL_RUN/frame.origin"; return 0; }
    fi
    echo "0 0" >"$STAND_WL_RUN/frame.origin"
    echo "stand_wl: client geometry unavailable, full frame" >&2
    XDG_RUNTIME_DIR="$STAND_WL_RUN/xdg" WAYLAND_DISPLAY=wayland-1 grim "$1"
  else DISPLAY="${STAND_IO_DISPLAY:-}" import -window root "$1"; fi
}

# purpose: Offset of the last cropped frame in the nested output. input: STAND_WL_RUN. output: "X Y" (0 0 when none).
wl_frame_origin() { local ox=0 oy=0; read -r ox oy <"$STAND_WL_RUN/frame.origin" 2>/dev/null || true; echo "${ox:-0} ${oy:-0}"; }

# purpose: Stop app and nested sway by their recorded pids. Safe to call twice.
wl_stop() { wl_kill_pidfile "$STAND_WL_RUN/app.pid"; wl_kill_pidfile "$STAND_WL_RUN/sway.pid"; }
