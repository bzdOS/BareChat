#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Behaviour test: stand_session.sh starts a (fake) bundle on its own Xvfb and
# reports the keyring daemon of its own dbus session, within the start window.
# Needs Xvfb, dbus-run-session, gnome-keyring-daemon; skips if any is missing.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
for b in Xvfb dbus-run-session gnome-keyring-daemon; do
  command -v "$b" >/dev/null || { echo "SKIP: no $b"; exit 0; }
done
tmp="$(mktemp -d "${TMPDIR:-/var/tmp}/stand-session-test.XXXXXX")"
pids=""
cleanup() {
  # session helpers (a11y bus, registry, gvfs) found by this session's bus address in environ, never by name
  if [ -n "${busaddr:-}" ]; then
    for e in $(grep -laF "DBUS_SESSION_BUS_ADDRESS=$busaddr" /proc/[0-9]*/environ 2>/dev/null || true); do
      pids="$pids $(basename "$(dirname "$e")")"
    done
  fi
  [ -z "$pids" ] || kill $pids 2>/dev/null || true; rm -rf "$tmp"
}
trap cleanup EXIT
mkdir -p "$tmp/bundle"
printf '#!/bin/sh\nexec sleep 60\n' >"$tmp/bundle/barechat"; chmod +x "$tmp/bundle/barechat"
disp=":$(( 300 + RANDOM % 200 ))"
out="$(STAND_ALLOW_UNSTAMPED=1 "$here/stand_session.sh" "$tmp/bundle" "$tmp/home" "$disp")"
echo "$out"
val() { sed -n "s/.*\b$1=\([^ ]*\).*/\1/p" <<<"$out"; }
pid="$(val pid)"; kr="$(val keyring)"; drs="$(val drs)"; dbus="$(val dbus)"; xvfb="$(val xvfb)"
pids="$pid $kr $drs $dbus $xvfb"
fail() { echo "FAIL: $*"; exit 1; }
[ "$(val build-id)" = unstamped ] || fail "build-id"
kill -0 "$pid" 2>/dev/null || fail "client pid $pid not alive"
[ "$(cat /proc/"$pid"/comm)" = sleep ] || fail "client pid is not the bundle's process"
[ "$kr" != 0 ] || fail "keyring of this session not found"
[ "$(cat /proc/"$kr"/comm)" = gnome-keyring-d ] || fail "keyring pid $kr is not a keyring daemon"
bus="$(tr '\0' '\n' </proc/"$pid"/environ | grep '^DBUS_SESSION_BUS_ADDRESS=')"
tr '\0' '\n' </proc/"$kr"/environ | grep -qxF "$bus" || fail "keyring $kr belongs to another bus"
busaddr="${bus#DBUS_SESSION_BUS_ADDRESS=}"
for k in a11y_ms registry_ms gvfs_ms; do
  v="$(val "$k")"
  [[ "$v" =~ ^[0-9]+$ ]] || fail "$k missing or not an integer in the output line: '$v'"
done
found=0
for p in $(pgrep -x at-spi-bus-laun); do
  tr '\0' '\n' </proc/"$p"/environ | grep -qxF "$bus" && found=1
done
[ "$found" = 1 ] || fail "no at-spi-bus-launcher in this session"
echo "PASS stand_session start"
