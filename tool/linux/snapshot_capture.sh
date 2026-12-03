#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Re-capture the five Linux UI snapshots (login, chat_list, chat_view, timeline,
# settings) from a DEBUG bundle in one command and print one summary line.
#
#   STAND_HOMESERVER=<base-url> tool/linux/snapshot_capture.sh <debug-bundle-dir>
#
# What it does: needs the capture account <SNAP_PREFIX>_<SNAP_SUFFIX> (default
# bc_lin_snap1) to exist already in the accounts file (scripts/stand_accounts.sh;
# the password lives only in the accounts file). This tool never registers an
# account and stops at once when the account is missing. It then
# creates its two rooms once (tool/linux/snapshot_rooms.py), starts the bundle on
# a private 1280x800 Xvfb at device pixel ratio 1.0 under a bare window manager
# (maximised, no decoration), with a gnome-keyring unlocked by an empty password
# BEFORE the client starts so no prompt window ever appears, then drives the
# window by label (tool/linux/snapshot_drive.py) and records each screen with
# scripts/ui_snapshot.py. The files are replaced only when all five succeed.
#
# Environment:
#   STAND_HOMESERVER      required; plain base URL of the test homeserver. It is
#                         masked as https://matrix.example.org (SNAPSHOT_DISPLAY_URL) in what is written.
#   STAND_ACCOUNTS_FILE   default /var/lib/barechat-stand/accounts.env
#   STAND_TOOLS_DIR       where scripts/stand_accounts.sh lives (default: this repo)
#   SNAP_SUFFIX           default snap1; the account must already exist
#   SNAP_PREFIX           account name prefix, bc_[a-z]+ , default bc_lin
#   SNAP_WORK             work dir, mode 700, default /var/tmp/barechat-snap
#   SNAP_DISPLAY          X display number, default 77
#   SNAP_OUT              output dir, default <repo>/ui-snapshots
# The work dir keeps the session log (it contains a login) and stays local.
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; repo="$(cd "$here/../.." && pwd)"
fail() { printf 'snapshot_capture: FAILED: %s\n' "$*" >&2; exit 1; }
[ $# -eq 1 ] || fail "usage: STAND_HOMESERVER=<url> $0 <debug-bundle-dir>"
bundle="$(cd "$1" && pwd)"; [ -x "$bundle/barechat.sh" ] || fail "no $bundle/barechat.sh"
: "${STAND_HOMESERVER:?STAND_HOMESERVER is not set}"
export STAND_HOMESERVER
export STAND_ACCOUNTS_FILE="${STAND_ACCOUNTS_FILE:-/var/lib/barechat-stand/accounts.env}"
tools="${STAND_TOOLS_DIR:-$repo}"; suffix="${SNAP_SUFFIX:-snap1}"; prefix="${SNAP_PREFIX:-bc_lin}"; user="${prefix}_$suffix"
work="${SNAP_WORK:-/var/tmp/barechat-snap}"; disp="${SNAP_DISPLAY:-77}"
out="${SNAP_OUT:-$repo/ui-snapshots}"
umask 077; mkdir -p "$work"; chmod 700 "$work"
log="$work/capture.log"; : > "$log"

accts="$tools/scripts/stand_accounts.sh"
[ -f "$accts" ] || fail "no $accts (set STAND_TOOLS_DIR)"
[[ "$prefix" =~ ^bc_[a-z]+$ ]] || fail "SNAP_PREFIX must match bc_[a-z]+ (got $prefix)"
export STAND_USER_PREFIX="${prefix}_"
bash "$accts" get "$suffix" >/dev/null 2>&1 \
  || fail "account $user is not in the accounts file; this tool does not register accounts, pass an existing SNAP_SUFFIX"
bash "$accts" get "$suffix" --password | python3 "$here/snapshot_rooms.py" \
  "$STAND_HOMESERVER" "$user" "$work/rooms.json" >>"$log" 2>&1 || fail "rooms (see $log)"

# Fresh client state every run; a bare window manager config that maximises.
rm -rf "$work/home" "$work/fbhome" "$work/xml"
mkdir -p "$work/home" "$work/fbhome/.fluxbox" "$work/xml"
printf '[app] (name=.*)\n  [Deco] {NONE}\n  [Maximized] {yes}\n[end]\n' > "$work/fbhome/.fluxbox/apps"
printf 'session.screen0.toolbar.visible:\tfalse\nsession.appsFile:\t%s/fbhome/.fluxbox/apps\n' "$work" \
  > "$work/fbhome/.fluxbox/init"
applog="$work/app.log"
env -i PATH=/usr/bin:/bin HOME="$work/home" LANG=ru_RU.UTF-8 LC_ALL=ru_RU.UTF-8 \
  setsid dbus-run-session -- xvfb-run -n "$disp" -s '-screen 0 1280x800x24' bash -c '
    printf "\n" | gnome-keyring-daemon --unlock --components=secrets >/dev/null
    HOME="$1" fluxbox >"$2/fb.log" 2>&1 &
    sleep 3
    exec "$3/barechat.sh"' _ "$work/fbhome" "$work" "$bundle" >"$applog" 2>&1 </dev/null &
leader=$!
stop() { kill -TERM -- "-$leader" 2>/dev/null || true; }
trap stop EXIT
xauth=""
for _ in $(seq 1 40); do
  xauth="$(ps -eo args | sed -n "s/^Xvfb :$disp .* -auth \(\S*\).*/\1/p" | head -1)"
  [ -n "$xauth" ] && grep -q 'Dart VM service' "$applog" 2>/dev/null && break
  sleep 1
done
[ -n "$xauth" ] || fail "display :$disp did not come up (see $applog)"
export DISPLAY=":$disp" XAUTHORITY="$xauth" SNAPSHOT_SERVER_URL="$STAND_HOMESERVER"
# The signed-in account itself must not reach the written snapshots: the writer
# replaces this mxid and display name with the fixed placeholder pair. The mxid's
# server name is taken from the homeserver host, and the bare-name replacement
# below still masks the account even if the server names ever differ.
snap_host="${STAND_HOMESERVER#*://}"; snap_host="${snap_host%%/*}"; snap_host="${snap_host%%:*}"
export SNAPSHOT_ANON_USER="@$user:$snap_host" SNAPSHOT_ANON_NAME="$user"
d() { python3 "$here/snapshot_drive.py" "$applog" "$@" >>"$log" 2>&1 || fail "step: $*"; }
snap() { python3 "$repo/scripts/ui_snapshot.py" --vm-service "$applog" --out "$work/xml" --screen "$1" \
           >>"$log" 2>&1 || fail "snapshot $1 (see $log)"; }

d wait 'Имя пользователя' 90; sleep 2
snap login
printf '%s' "$STAND_HOMESERVER" | d type 'Домашний сервер'
printf '%s' "$user" | d type 'Имя пользователя'
bash "$accts" get "$suffix" --password | tr -d '\n' | d type '=Пароль'
d click '=Войти'
d wait '=lnx-long' 90; d wait '=lnx-empty' 30; sleep 3
snap chat_list
d click '=lnx-empty'; d wait 'Сообщение...' 30; sleep 3; snap chat_view
d click 'Назад к комнатам'; d wait '=lnx-long' 30
d click '=lnx-long'; d wait 'Сообщение 42' 30; sleep 3; snap timeline
d click 'Назад к комнатам'; d wait '=lnx-long' 30
d click '=Больше'; d wait '=Настройки' 30; d click '=Настройки'; d wait 'Ваш публичный профиль' 30; sleep 2
snap settings

mkdir -p "$out"; cp "$work"/xml/{login,chat_list,chat_view,timeline,settings}.xml "$out/"
bid="$(grep -o 'buildId="[^"]*"' "$out/login.xml" | head -1)"
printf 'snapshot_capture: OK 5 screens (login chat_list chat_view timeline settings) %s -> %s\n' \
  "$bid" "${out#"$repo"/}"
