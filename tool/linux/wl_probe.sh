#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WL_PROBE
# purpose: One-command probe of the wayland layer: nested sway, bundle, first frame, one grim frame, stop.
# intent: No login, only the start screen. Everything stops on any outcome (trap).
# context: Env: STAND_WL_RUN, STAND_WL_PARENT, STAND_WL_CONF, PROBE_BIN (app binary),
#   PROBE_SHOTS (frame dir), optional PROBE_WAIT. Run on the monitor workstation.
# END_WL_PROBE
set -u
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/stand_wl.sh"
export STAND_IO=wayland
wl_need PROBE_BIN PROBE_SHOTS || exit 2
trap wl_stop EXIT
mkdir -p "$PROBE_SHOTS"
wl_nested_start || exit 1
log="$STAND_WL_RUN/app.log"
wl_app_start "$PROBE_BIN" "$log"
wl_wait_first_frame "$log" "${PROBE_WAIT:-60}" || exit 1
sleep 3
wl_frame "$PROBE_SHOTS/10-start-screen.png" || exit 1
echo "probe-done: $PROBE_SHOTS/10-start-screen.png"
