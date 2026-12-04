#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Start a release bundle on a private Xvfb with an unlocked, empty-password
# gnome-keyring, so no keyring prompt window ever appears.
#
#   tool/linux/stand_session.sh <bundle-dir> <home-dir> <display>   e.g. :97
#
# The build id is read from the bundle's libapp.so (the --dart-define stamp
# `<sha>[+dirty]@<iso8601>`). If STAND_EXPECT_BUILD_ID is set it must equal the
# stamp's sha part. An unstamped bundle is refused unless STAND_ALLOW_UNSTAMPED=1.
# Prints one line: pid=<client> display=<display> build-id=<id> drs=<dbus-run-session pid>
# dbus=<dbus-daemon pid> keyring=<keyring pid of this session, 0 if it joined another>
# xvfb=<Xvfb pid>. The caller stops every one of those pids; nothing is stopped by name.
set -euo pipefail
[ $# -eq 3 ] || { echo "usage: $0 <bundle> <home> <display>" >&2; exit 2; }
bundle="$(cd "$1" && pwd)"; home="$2"; disp="$3"
[ -x "$bundle/barechat" ] || { echo "stand_session: no executable $bundle/barechat" >&2; exit 1; }

# Release bundles carry no stamp in libapp.so; a BASE.txt written by the build
# recipe (`commit:  <full sha>`) is the provenance instead.
bid=""
if [ -f "$bundle/BASE.txt" ]; then
  bc="$(sed -n 's/^commit:[[:space:]]*\([0-9a-f]\{7,\}\).*/\1/p' "$bundle/BASE.txt" | head -1)"
  [ -z "$bc" ] || bid="${bc:0:8}@BASE.txt"
fi
[ -n "$bid" ] || bid="$(strings -n 8 "$bundle/lib/libapp.so" | grep -E -m1 '^[0-9a-f]{7,}(\+dirty)?@20[0-9]{2}-[0-9]{2}-[0-9]{2}T' || true)"
if [ -z "$bid" ]; then
  [ "${STAND_ALLOW_UNSTAMPED:-0}" = 1 ] || { echo "stand_session: bundle carries no build stamp" >&2; exit 1; }
  bid=unstamped
fi
if [ -n "${STAND_EXPECT_BUILD_ID:-}" ] && [ "${bid%%[+@]*}" != "$STAND_EXPECT_BUILD_ID" ]; then
  echo "stand_session: build-id $bid does not match expected $STAND_EXPECT_BUILD_ID" >&2; exit 1
fi

if [ -n "${STAND_EXPECT_SHA256:-}" ]; then
  have="$(sha256sum "$bundle/barechat" | cut -d' ' -f1)"
  case "$have" in "$STAND_EXPECT_SHA256"*) ;; *) echo "stand_session: barechat sha256 ${have:0:12} does not start with $STAND_EXPECT_SHA256" >&2; exit 1;; esac
fi
mkdir -p "$home"; chmod 700 "$home"
pidf="$home/.stand.pid"; rm -f "$pidf" "$home/.stand.keyring"
logf="$home/stand.log"
Xvfb "$disp" -screen 0 1280x800x24 >"$home/xvfb.log" 2>&1 &
xpid=$!
ok=0
drs=""
trap '[ "$ok" = 1 ] || { kill "$xpid" $drs 2>/dev/null; true; }' EXIT   # a failed start leaves no Xvfb or session behind
sleep 1
kill -0 "$xpid" 2>/dev/null || { echo "stand_session: Xvfb failed on $disp" >&2; exit 1; }

# One dbus session; the keyring is unlocked with an empty password BEFORE the
# client starts, so the client never asks (no gcr-prompter window).
HOME="$home" XDG_DATA_HOME="$home/.local/share" XDG_CONFIG_HOME="$home/.config" \
DISPLAY="$disp" LANG=ru_RU.UTF-8 LC_ALL=ru_RU.UTF-8 \
setsid dbus-run-session -- bash -c '
  printf "\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null
  # the keyring daemon of THIS bus: same bus address in its environment
  # only keyring daemons are checked (pgrep), not a fork per /proc entry: on a
  # loaded host that scan alone ate the start window and side B never started
  for p in $(pgrep -x gnome-keyring-d); do
    tr "\0" "\n" <"/proc/$p/environ" 2>/dev/null | grep -qxF "DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS" && echo "$p"
  done >"$3"
  echo $$ > "$1"
  exec "$2/barechat"
' _ "$pidf" "$bundle" "$home/.stand.keyring" >"$logf" 2>&1 &
drs=$!
for _ in $(seq 1 20); do [ -s "$pidf" ] && break; sleep 0.5; done
[ -s "$pidf" ] || { echo "stand_session: client did not start; see $logf" >&2; exit 1; }
ok=1
dbusd="$(pgrep -P "$drs" -x dbus-daemon | head -1)"
printf 'pid=%s display=%s build-id=%s drs=%s dbus=%s keyring=%s xvfb=%s\n' "$(cat "$pidf")" "$disp" "$bid" "$drs" "${dbusd:-0}" "$(head -1 "$home/.stand.keyring" 2>/dev/null | grep -E '^[0-9]+$' || echo 0)" "$xpid"
