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
# pipefail is required, not cosmetic: `run_as` pipes the binary into `_record`
# and returns `${PIPESTATUS[0]}` to report the BINARY's status. Without pipefail
# that index still works (it reads the real per-command statuses), but a failure
# anywhere in the pipeline would otherwise go unnoticed.
set -o pipefail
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
# Fixed existing account pair; this script never registers accounts (owner rule:
# no new accounts on the stand). Per-run isolation: fresh room and fresh device id.
: "${WL_USER_A:?WL_USER_A is not set: suffix of the existing account for side A (this script never registers)}"
: "${WL_USER_B:?WL_USER_B is not set: suffix of the existing account for side B (this script never registers)}"
export STAND_HOMESERVER="$BARECHAT_HS"
[ -z "${WL_ACCOUNTS:-}" ] || export STAND_ACCOUNTS_FILE="$WL_ACCOUNTS"
ACCOUNTS_CMD="${WL_ACCOUNTS_CMD:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/stand_accounts.sh}"
USER="$("$ACCOUNTS_CMD" get "$WL_USER_A")" || { echo "cannot look up $WL_USER_A" >&2; exit 2; }
USERB="$("$ACCOUNTS_CMD" get "$WL_USER_B")" || { echo "cannot look up $WL_USER_B" >&2; exit 2; }
# Passwords go to 600 files and reach the console as @FILE; never argv, never printed.
PWFILE="$(mktemp)"; PWFILE_B="$(mktemp)"; chmod 600 "$PWFILE" "$PWFILE_B"
"$ACCOUNTS_CMD" get "$WL_USER_A" --password > "$PWFILE" || { echo "cannot read password of $WL_USER_A" >&2; exit 2; }
"$ACCOUNTS_CMD" get "$WL_USER_B" --password > "$PWFILE_B" || { echo "cannot read password of $WL_USER_B" >&2; exit 2; }
PASS="@$PWFILE"; PASSB="@$PWFILE_B"
trap 'rm -f "$PWFILE" "$PWFILE_B"' EXIT
DEVICE="CONSOLE${STAMP}"
ROOM="console $STAMP"
BASE_DB_DIR="${BARECHAT_BASE_DB_DIR:-/tmp/bc_console_stores}"
rm -rf "$BASE_DB_DIR"
mkdir -p "$BASE_DB_DIR"

# Each user gets their own store directory and deterministic store key
#
# EVERY invocation goes through _record, which counts how many actually
# succeeded (`"ok":true`). Without that counter this script prints all 18
# `### S…` labels and exits 0 EVEN IF EVERY STEP FAILED -- `say` is called
# before the command, so the labels describe intent, not outcome. Measured on
# 2026-09-30 with a stand-in binary that fails every call: 18 labels, exit 0,
# `"ok":true` count 0, not even a traceback from the room_id parse. A reader
# (or a script) counting labels therefore reads a total failure as a green run.
# The count is the guard: it cannot be satisfied by a binary that did nothing.
_OK_COUNT=0
_FAIL_COUNT=0
_step="?"

run_as() {
  local user="$1"; shift
  export BARECHAT_DB_PATH="${BASE_DB_DIR}/${user}"
  # Deterministic key per user (stable across invocations in same run)
  export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'barechat-console-$user').digest()[:32]).decode())")"
  # Deliberately NOT a pipeline: a function on the right-hand side of a pipe
  # runs in a SUBSHELL, so its counter increments would be thrown away and the
  # totals would read 0 even on a total failure. Capture first, count in the
  # current shell, then emit.
  local out rc
  out="$("$BIN" "$@" 2>&1)"; rc=$?
  if grep -q '"ok":true' <<<"$out"; then
    _OK_COUNT=$((_OK_COUNT + 1))
  else
    _FAIL_COUNT=$((_FAIL_COUNT + 1))
    echo "!! шаг '$_step' не дал ok:true — вывод ниже НЕ является успехом" >&2
  fi
  printf '%s\n' "$out"
  return "$rc"
}

step() { # names the step for the guard's error messages
  _step="$1"
}

say() { echo "### $*"; }

# Extract a field from a bc_console JSON reply. The binary writes tracing to
# stderr, and run_as merges stderr into stdout (2>&1), so a plain json.load on
# the whole stream fails. Take the last line that starts with '{' and parse it.
json_get() {  # usage: echo "$TEXT" | json_get "['room_id']"
  python3 -c 'import json,sys
lines=[l for l in sys.stdin if l.strip().startswith("{")]
if not lines:
    sys.exit(1)
d=json.loads(lines[-1])
print(d'"$1"')'
}

say "S0 versions: $BARECHAT_HS"
run_as "$USER" versions

say "S2 login $USER"
run_as "$USER" login "$USER" "$PASS" --device-id "$DEVICE"

say "S3 create-room '$ROOM' (encrypted)"
ROOM_JSON="$(run_as "$USER" create-room "$USER" "$PASS" --device-id "$DEVICE" "$ROOM" --encrypt)"
echo "$ROOM_JSON"
ROOM_ID="$(echo "$ROOM_JSON" | json_get '["room_id"]')"

say "S4 send"
run_as "$USER" send "$USER" "$PASS" --device-id "$DEVICE" "$ROOM_ID" "hello from bc-console $STAMP"

say "S5 sync"
run_as "$USER" sync "$USER" "$PASS" --device-id "$DEVICE"

say "S6 timeline $ROOM_ID"
run_as "$USER" timeline "$USER" "$PASS" --device-id "$DEVICE" "$ROOM_ID" 10

say "S7 e2ee-status"
run_as "$USER" e2ee-status "$USER" "$PASS" --device-id "$DEVICE"

say "S8 two-user receive (plain room): fixed pair, create, invite, join, send, read"
BROOM_JSON="$(run_as "$USERB" create-room "$USERB" "$PASSB" --device-id "$DEVICE" "plain $STAMP")"
echo "$BROOM_JSON"
BROOM_ID="$(echo "$BROOM_JSON" | json_get '["room_id"]')"
USERA_JSON="$(run_as "$USER" login "$USER" "$PASS" --device-id "$DEVICE")"
echo "$USERA_JSON"
USERA_ID="$(echo "$USERA_JSON" | json_get "[\"session\"][\"user_id\"]")"
run_as "$USERB" invite "$USERB" "$PASSB" --device-id "$DEVICE" "$BROOM_ID" "$USERA_ID"
run_as "$USER" join "$USER" "$PASS" --device-id "$DEVICE" "$BROOM_ID"
run_as "$USER" send "$USER" "$PASS" --device-id "$DEVICE" "$BROOM_ID" "ping from A $STAMP"
run_as "$USERB" timeline "$USERB" "$PASSB" --device-id "$DEVICE" "$BROOM_ID" 10

say "S9 two-user ENCRYPTED read: A creates --encrypt, B joins, A sends, B decrypts"
USEREA="$USER"    # same fixed pair, fresh encrypted room
USEREB="$USERB"
EROOM_JSON="$(run_as "$USEREA" create-room "$USEREA" "$PASS" --device-id "$DEVICE" "secret $STAMP" --encrypt)"
echo "$EROOM_JSON"
EROOM_ID="$(echo "$EROOM_JSON" | json_get '["room_id"]')"
EBA_JSON="$(run_as "$USEREB" login "$USEREB" "$PASSB" --device-id "$DEVICE")"
echo "$EBA_JSON"
EBA_ID="$(echo "$EBA_JSON" | json_get "[\"session\"][\"user_id\"]")"
run_as "$USEREA" invite "$USEREA" "$PASS" --device-id "$DEVICE" "$EROOM_ID" "$EBA_ID"
run_as "$USEREB" join "$USEREB" "$PASSB" --device-id "$DEVICE" "$EROOM_ID"
say "S9a B sync (upload keys, learn room)"
run_as "$USEREB" sync "$USEREB" "$PASSB" --device-id "$DEVICE"
say "S9b A sync (learn B joined)"
run_as "$USEREA" sync "$USEREA" "$PASS" --device-id "$DEVICE"
say "S9c A sends secret"
run_as "$USEREA" send "$USEREA" "$PASS" --device-id "$DEVICE" "$EROOM_ID" "secret from A $STAMP"
say "S9d B reads (expect decrypted body)"
run_as "$USEREB" timeline "$USEREB" "$PASSB" --device-id "$DEVICE" "$EROOM_ID" 10

say "S10 E2EE key persistence across restart: A sends while B down, B restarts and decrypts new message"
say "S10a A sends another secret while B is 'down' (no B process running)"
run_as "$USEREA" send "$USEREA" "$PASS" --device-id "$DEVICE" "$EROOM_ID" "secret from A after B restart $STAMP"
say "S10b B restarts (new process, same store) and syncs"
run_as "$USEREB" sync "$USEREB" "$PASSB" --device-id "$DEVICE"
say "S10c B reads (expect decrypted body from store, no new key exchange)"
run_as "$USEREB" timeline "$USEREB" "$PASSB" --device-id "$DEVICE" "$EROOM_ID" 10

cat <<EOF
---
repeat: re-run this script (fixed account pair; fresh room and device id each run).
cleanup: none needed server-side (light traffic); local state: none (in-memory store).
EOF

# ------------------------------------------------------------------ verdict
# Exit status is the part a CI job or an orchestrator actually reads, and until
# this line existed it was ALWAYS 0. The step labels above are printed BEFORE
# the command runs, so they cannot witness anything.
cat <<EOF
=== ИТОГ ПРОГОНА
ok:true  = $_OK_COUNT
шагов без ok:true = $_FAIL_COUNT
EOF

if [ "$_OK_COUNT" -eq 0 ]; then
  cat >&2 <<EOF
ПРОГОН НЕ СОСТОЯЛСЯ: ни один вызов не вернул ok:true, поэтому паники/ошибки
здесь НЕ измерены, а отсутствуют. Типичные причины, все дают именно эту
картину: BARECHAT_HS не задан или пуст; $BIN не запускается (не тот путь/
не executable); ключ стора не соответствует уже существующей папке
(aead::Error). Проверь эти три, прежде чем читать нули как результат.
EOF
  exit 1
fi

if [ "$_FAIL_COUNT" -gt 0 ]; then
  echo "ЕСТЬ ШАГИ БЕЗ ok:true — прогон неполный, приёмку по нему не выдавать." >&2
  exit 1
fi
exit 0
