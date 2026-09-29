#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Консольные сценарии против стенда. Повторяемая команда:
#   export BARECHAT_HS=http://<stand-host>:<port>
#   export no_proxy='*' NO_PROXY='*'
#   bash tool/console/run_scenarios.sh
#
# Адрес стенда — только из env, в репо его нет. Лёгкий ручной трафик:
# один пользователь, одна комната, несколько сообщений. Ничего не слушает.
set -u
: "${BARECHAT_HS:?set BARECHAT_HS, e.g. export BARECHAT_HS=http://127.0.0.1:PORT}"
# Ядро (reqwest) идёт через proxy из env и падает на discovery через него
# (см. REQ-MISC-011 в native/barechat_core/src/lib.rs) — чистим полностью:
# стенд в LAN, ходим напрямую.
unset ALL_PROXY all_proxy HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy

BIN="${BC_CONSOLE_BIN:-native/barechat_core/target/debug/bc_console}"
if [[ ! -x "$BIN" ]]; then
  echo "build first: cargo build -p barechat_core --bin bc_console" >&2
  exit 2
fi

STAMP="$(date +%H%M%S)"
USER="bc_console_${STAMP}"
PASS="TmpPass-$(date +%s)-x"
DEVICE="CONSOLE1"
ROOM="console $STAMP"
BASE_DB_DIR="${BARECHAT_BASE_DB_DIR:-/tmp/bc_console_stores}"
rm -rf "$BASE_DB_DIR"
mkdir -p "$BASE_DB_DIR"

# Each user gets their own store directory and deterministic store key
run_as() {
  local user="$1"; shift
  export BARECHAT_DB_PATH="${BASE_DB_DIR}/${user}"
  # Deterministic key per user (stable across invocations in same run)
  export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'barechat-console-$user').digest()[:32]).decode())")"
  "$BIN" "$@"
}

say() { echo "### $*"; }

say "S0 versions: $BARECHAT_HS"
run_as "$USER" versions

say "S1 register $USER"
run_as "$USER" register "$USER" "$PASS" --device-id "$DEVICE" || {
  echo "register failed (user may exist) — continuing to login"; }

say "S2 login $USER"
run_as "$USER" login "$USER" "$PASS" --device-id "$DEVICE"

say "S3 create-room '$ROOM' (encrypted)"
ROOM_JSON="$(run_as "$USER" create-room "$USER" "$PASS" --device-id "$DEVICE" "$ROOM" --encrypt)"
echo "$ROOM_JSON"
ROOM_ID="$(echo "$ROOM_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["room_id"])')"

say "S4 send"
run_as "$USER" send "$USER" "$PASS" --device-id "$DEVICE" "$ROOM_ID" "hello from bc-console $STAMP"

say "S5 sync"
run_as "$USER" sync "$USER" "$PASS" --device-id "$DEVICE"

say "S6 timeline $ROOM_ID"
run_as "$USER" timeline "$USER" "$PASS" --device-id "$DEVICE" "$ROOM_ID" 10

say "S7 e2ee-status"
run_as "$USER" e2ee-status "$USER" "$PASS" --device-id "$DEVICE"

say "S8 two-user receive (plain room): register $USER-b, create, invite, join, send, read"
USERB="${USER}_b"
run_as "$USERB" register "$USERB" "$PASS" --device-id "$DEVICE"
BROOM_JSON="$(run_as "$USERB" create-room "$USERB" "$PASS" --device-id "$DEVICE" "plain $STAMP")"
echo "$BROOM_JSON"
BROOM_ID="$(echo "$BROOM_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["room_id"])')"
USERA_ID="$(run_as "$USER" login "$USER" "$PASS" --device-id "$DEVICE" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session"]["user_id"])')"
run_as "$USERB" invite "$USERB" "$PASS" --device-id "$DEVICE" "$BROOM_ID" "$USERA_ID"
run_as "$USER" join "$USER" "$PASS" --device-id "$DEVICE" "$BROOM_ID"
run_as "$USER" send "$USER" "$PASS" --device-id "$DEVICE" "$BROOM_ID" "ping from A $STAMP"
run_as "$USERB" timeline "$USERB" "$PASS" --device-id "$DEVICE" "$BROOM_ID" 10

say "S9 two-user ENCRYPTED read: A creates --encrypt, B joins, A sends, B decrypts"
USEREA="${USER}_ea"
USEREB="${USER}_eb"
run_as "$USEREA" register "$USEREA" "$PASS" --device-id "$DEVICE"
run_as "$USEREB" register "$USEREB" "$PASS" --device-id "$DEVICE"
EROOM_JSON="$(run_as "$USEREA" create-room "$USEREA" "$PASS" --device-id "$DEVICE" "secret $STAMP" --encrypt)"
echo "$EROOM_JSON"
EROOM_ID="$(echo "$EROOM_JSON" | python3 -c 'import json,sys; print(json.load(sys.stdin)["room_id"])')"
EBA_ID="$(run_as "$USEREB" login "$USEREB" "$PASS" --device-id "$DEVICE" | python3 -c 'import json,sys; print(json.load(sys.stdin)["session"]["user_id"])')"
run_as "$USEREA" invite "$USEREA" "$PASS" --device-id "$DEVICE" "$EROOM_ID" "$EBA_ID"
run_as "$USEREB" join "$USEREB" "$PASS" --device-id "$DEVICE" "$EROOM_ID"
say "S9a B sync (upload keys, learn room)"
run_as "$USEREB" sync "$USEREB" "$PASS" --device-id "$DEVICE"
say "S9b A sync (learn B joined)"
run_as "$USEREA" sync "$USEREA" "$PASS" --device-id "$DEVICE"
say "S9c A sends secret"
run_as "$USEREA" send "$USEREA" "$PASS" --device-id "$DEVICE" "$EROOM_ID" "secret from A $STAMP"
say "S9d B reads (expect decrypted body)"
run_as "$USEREB" timeline "$USEREB" "$PASS" --device-id "$DEVICE" "$EROOM_ID" 10

say "S10 E2EE key persistence across restart: A sends while B down, B restarts and decrypts new message"
say "S10a A sends another secret while B is 'down' (no B process running)"
run_as "$USEREA" send "$USEREA" "$PASS" --device-id "$DEVICE" "$EROOM_ID" "secret from A after B restart $STAMP"
say "S10b B restarts (new process, same store) and syncs"
run_as "$USEREB" sync "$USEREB" "$PASS" --device-id "$DEVICE"
say "S10c B reads (expect decrypted body from store, no new key exchange)"
run_as "$USEREB" timeline "$USEREB" "$PASS" --device-id "$DEVICE" "$EROOM_ID" 10

cat <<***REMOVED***
---
repeat: re-run this script (new user each run, STAMP-derived).
cleanup: none needed server-side (light traffic); local state: none (in-memory store).
***REMOVED***
