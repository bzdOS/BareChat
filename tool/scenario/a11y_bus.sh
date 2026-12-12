#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_A11Y_BUS
# purpose: Run a command with an accessibility bus of its own: a dbus-daemon with the AT-SPI configuration at an address
#   known in advance, exported as AT_SPI_BUS_ADDRESS, so the app under test and the reader of its accessibility tree
#   meet on it, and the AT-SPI registry is started on it by plain D-Bus activation.
# intent: A scenario step runs as a service of the caller's systemd user manager (run_unit.sh). Inside a user unit
#   at-spi-bus-launcher starts the accessibility bus with dbus-broker, and dbus-broker activates the registry through
#   systemd, asked for on the session bus; the app's session bus is a private dbus-run-session bus without systemd, so the
#   registry never starts ("Could not activate remote peer 'org.a11y.atspi.Registry': unit failed") and every read of
#   the tree fails. Run outside a user unit (an ssh session) the launcher used dbus-daemon and this never showed. With
#   AT_SPI_BUS_ADDRESS set, the app and the reader skip the launcher and use this bus; the variable is set before the
#   daemon starts, so the registry it activates finds the same bus. The daemon belongs to the step's unit and dies with
#   it; this script also stops it when the command ends.
# input: a11y_bus.sh command [args...]. Keeps an AT_SPI_BUS_ADDRESS the caller already set (and starts nothing).
# output: the command's own stdout/stderr and exit status; rc 1 with a message when the daemon does not start.
# sideEffects: one dbus-daemon and a temporary directory holding its socket, both gone when the command ends.
# context: FR_A11Y_CONF replaces the AT-SPI bus configuration (/usr/share/defaults/at-spi2/accessibility.conf).
# END_A11Y_BUS
set -uo pipefail
[ $# -gt 0 ] || { echo "usage: a11y_bus.sh command [args...]" >&2; exit 2; }
[ -z "${AT_SPI_BUS_ADDRESS:-}" ] || exec "$@"
conf="${FR_A11Y_CONF:-/usr/share/defaults/at-spi2/accessibility.conf}"
[ -f "$conf" ] || { echo "a11y_bus: no AT-SPI bus configuration $conf" >&2; exit 1; }
d="$(mktemp -d "${TMPDIR:-/tmp}/a11y-bus.XXXXXX")" || exit 1
export AT_SPI_BUS_ADDRESS="unix:path=$d/bus"
pid="$(dbus-daemon --config-file="$conf" --address="$AT_SPI_BUS_ADDRESS" --fork --print-pid)" || { rm -rf "$d"; echo "a11y_bus: dbus-daemon did not start" >&2; exit 1; }
trap 'kill "$pid" 2>/dev/null; rm -rf "$d"' EXIT
"$@"
