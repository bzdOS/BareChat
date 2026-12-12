#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_A11Y_BUS
# purpose: Run a command so that every D-Bus session it starts gets an accessibility bus of its own that works inside
#   a systemd user unit: org.a11y.Bus of those sessions is served by a11y_session_bus.py (a dbus-daemon with the AT-SPI
#   configuration per session) instead of at-spi-bus-launcher.
# intent: A scenario step runs as a service of the caller's systemd user manager (run_unit.sh). Inside a user unit
#   at-spi-bus-launcher starts the accessibility bus with dbus-broker, which activates the AT-SPI registry through
#   systemd asked for on the session bus; the app's session bus is a private dbus-run-session bus without systemd, so
#   the registry never starts and every read of the tree fails. A single bus for the whole step (the first fix) put
#   every app instance of the step and every portal they started on one registry, and the read of the file chooser
#   walked them all past its 6 s (12.12, media_send_file red with the chooser on screen). Here the step keeps the
#   topology it had before it ran in a unit: one accessibility bus per session, found through the session bus, gone
#   with the session. The session buses find the service through XDG_DATA_DIRS (standard_session_servicedirs), where a
#   directory listed first wins over /usr/share, so the stock launcher is not activated.
# input: a11y_bus.sh command [args...]. Keeps an AT_SPI_BUS_ADDRESS the caller already set (and changes nothing).
# output: the command's own stdout/stderr and exit status; rc 1 with a message when the AT-SPI configuration is missing.
# sideEffects: a temporary directory (the service file and a copy of a11y_session_bus.py), removed when the command
#   ends; the sessions' buses end with their sessions.
# context: FR_A11Y_CONF replaces the AT-SPI bus configuration (/usr/share/defaults/at-spi2/accessibility.conf).
# END_A11Y_BUS
set -uo pipefail
[ $# -gt 0 ] || { echo "usage: a11y_bus.sh command [args...]" >&2; exit 2; }
[ -z "${AT_SPI_BUS_ADDRESS:-}" ] || exec "$@"
here="$(cd "$(dirname "$0")" && pwd)"
conf="${FR_A11Y_CONF:-/usr/share/defaults/at-spi2/accessibility.conf}"
[ -f "$conf" ] || { echo "a11y_bus: no AT-SPI bus configuration $conf" >&2; exit 1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/a11y-bus.XXXXXX")" || exit 1
trap 'rm -rf "$d"' EXIT
# the service file's Exec line is split on spaces: the script and the configuration go by paths without them
mkdir -p "$d/dbus-1/services"; cp "$here/a11y_session_bus.py" "$conf" "$d/"
printf '[D-BUS Service]\nName=org.a11y.Bus\nExec=/usr/bin/python3 %s/a11y_session_bus.py --config %s/%s\n' \
  "$d" "$d" "${conf##*/}" > "$d/dbus-1/services/org.a11y.Bus.service"
export XDG_DATA_DIRS="$d:${XDG_DATA_DIRS:-/usr/local/share:/usr/share}"
"$@"
