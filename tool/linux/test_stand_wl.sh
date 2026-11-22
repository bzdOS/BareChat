#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_STAND_WL
# purpose: Offline test of stand_wl.sh with stub sway, app, wtype, grim on PATH.
# intent: Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: STAND_TEST_WL_DIR points at another copy of tool/linux (default: this one).
# END_TEST_STAND_WL
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; dir="${STAND_TEST_WL_DIR:-$here}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"; ev="$tmp/events"; : >"$ev"
# sway stub: makes its socket under XDG_RUNTIME_DIR, records its pid, then sleeps
cat >"$tmp/bin/sway" <<S
#!/bin/sh
echo \$\$ >>"$tmp/sway.pids"
echo "sway parent=\$WAYLAND_DISPLAY backends=\$WLR_BACKENDS \$*" >>"$ev"
: >"\$XDG_RUNTIME_DIR/wayland-1"
exec sleep 40
S
# app stub: prints the first-frame line after a delay
cat >"$tmp/bin/app" <<S
#!/bin/sh
sleep 1
echo "first frame rendered"
echo "FRAME" >>"$ev"
exec sleep 40
S
# wtype stub: argv to the event log; stdin to a separate file
cat >"$tmp/bin/wtype" <<S
#!/bin/sh
echo "wtype \$*" >>"$ev"
for a in "\$@"; do [ "\$a" = - ] && cat >>"$tmp/stdin"; done
exit 0
S
printf '#!/bin/sh\necho "grim $*" >>"%s"\n' "$ev" >"$tmp/bin/grim"
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH"
n=0; bad=""
t() { local name="$1"; shift; n=$((n + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
fin() { if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi; echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; }
. "$dir/stand_wl.sh" 2>/dev/null || { n=1; bad=" stand_wl.sh-missing"; fin; }
export STAND_IO=wayland STAND_WL_RUN="$tmp/run" STAND_WL_PARENT=parent-sock STAND_WL_CONF="$tmp/sway.conf" STAND_WL_SWAY_WAIT=5 STAND_WL_SETTLE=0
SECRET=s3cr3t-value-77
t sway_start wl_nested_start
t sway_env grep -q "^sway parent=parent-sock backends=wayland -c $tmp/sway.conf" "$ev"
swaypid="$(cat "$tmp/run/sway.pid")"
t sway_alive kill -0 "$swaypid"
wl_app_start "$tmp/bin/app" "$tmp/app.log"
apppid="$(cat "$tmp/run/app.pid")"
# input attempted only after the wait; the wait must hold until the line exists
t wait_ok wl_wait_first_frame "$tmp/app.log" 10
wl_input key ctrl+a; wl_input type <<<"$SECRET"; wl_input key Return; wl_frame "$tmp/f.png"
t order_frame_first test "$(sed -n 1,2p "$ev" | tail -1)" = FRAME
t first_input_after_frame bash -c 'awk "/^wtype/{exit f?0:1} /^FRAME/{f=1}" "$0"' "$ev"
t key_mods grep -qx "wtype -M ctrl -k a -m ctrl" "$ev"
t secret_in_stdin grep -q "$SECRET" "$tmp/stdin"
t secret_not_in_argv bash -c '! grep -q "$0" "$1"' "$SECRET" "$ev"
t type_dash grep -qx "wtype -d 25 -" "$ev"
t frame_grim grep -qx "grim $tmp/f.png" "$ev"
# timeout gives a clear error
STAND_WL_RUN2="$STAND_WL_RUN"
t wait_times_out bash -c '! { . "$0"; STAND_WL_RUN="$1"; wl_wait_first_frame /nonexistent 1; } 2>"$2" && grep -q "no .first frame rendered." "$2"' "$dir/stand_wl.sh" "$tmp/run" "$tmp/err"
# stop kills both by pid
wl_stop
t app_gone bash -c '! kill -0 "$0"' "$apppid"
t sway_gone bash -c '! kill -0 "$0"' "$swaypid"
t pidfiles_removed bash -c '! [ -e "$0/sway.pid" ] && ! [ -e "$0/app.pid" ]' "$tmp/run"
# trap: the probe script stops sway on a failing exit (app never prints the line)
printf '#!/bin/sh\nexec sleep 40\n' >"$tmp/bin/app2"; chmod +x "$tmp/bin/app2"
PROBE_BIN="$tmp/bin/app2" PROBE_SHOTS="$tmp/shots" PROBE_WAIT=2 STAND_WL_RUN="$tmp/run2" bash "$dir/wl_probe.sh" >/dev/null 2>&1; rc=$?
t probe_fails_without_frame test "$rc" -eq 1
sleep 0.3
t probe_no_shot_without_frame bash -c '! [ -e "$0/shots/10-start-screen.png" ]' "$tmp"
t probe_swept_sway bash -c '[ "$(wc -l <"$0")" = 2 ] && ! kill -0 "$(tail -1 "$0")"' "$tmp/sway.pids"
fin
