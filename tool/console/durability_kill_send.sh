#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# Durability test: kill bc_console mid-send, verify no loss/duplicate.
# Usage: export BARECHAT_HS=... ; bash tool/console/durability_kill_send.sh
set -u
set -o pipefail
: "${BARECHAT_HS:?set BARECHAT_HS}"
unset ALL_PROXY all_proxy HTTP_PROXY http_proxy HTTPS_PROXY https_proxy
BIN="${BC_CONSOLE_BIN:-native/barechat_core/target/debug/bc_console}"
[[ -x "$BIN" ]] || { echo "build first"; exit 2; }

STAMP="$(date +%H%M%S)"
SENDER="dur_${STAMP}_s"
RECV="dur_${STAMP}_r"
PWFILE="$(mktemp)"; chmod 600 "$PWFILE"
printf '%s\n' "TmpPass-${STAMP}-x" > "$PWFILE"
PASS="@$PWFILE"   # console reads the password from this file; never on argv
trap 'rm -f "$PWFILE"' EXIT
DEVICE="DUR1"
BASE_DB="/tmp/bc_dur_${STAMP}"
rm -rf "$BASE_DB"; mkdir -p "$BASE_DB"

run_as() {
  local user="$1"; shift
  export BARECHAT_DB_PATH="${BASE_DB}/${user}"
  export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'dur-$user').digest()[:32]).decode())")"
  "$BIN" "$@" 2>&1
}

json_get() {
  python3 -c 'import json,sys; lines=[l for l in sys.stdin if l.strip().startswith("{")]; d=json.loads(lines[-1]); print(d'"$1"')'
}

# register
run_as "$SENDER" register "$SENDER" "$PASS" --device-id "$DEVICE" >/dev/null 2>&1 || true
run_as "$RECV" register "$RECV" "$PASS" --device-id "$DEVICE" >/dev/null 2>&1 || true

# create room as sender
ROOM_JSON="$(run_as "$SENDER" create-room "$SENDER" "$PASS" --device-id "$DEVICE" "dur $STAMP")"
ROOM_ID="$(echo "$ROOM_JSON" | json_get '["room_id"]')"
SENDER_ID="$(run_as "$SENDER" login "$SENDER" "$PASS" --device-id "$DEVICE" | json_get '["session"]["user_id"]')"
run_as "$RECV" login "$RECV" "$PASS" --device-id "$DEVICE" >/dev/null 2>&1
run_as "$SENDER" invite "$SENDER" "$PASS" --device-id "$DEVICE" "$ROOM_ID" "@${RECV}:localhost" >/dev/null 2>&1
run_as "$RECV" join "$RECV" "$PASS" --device-id "$DEVICE" "$ROOM_ID" >/dev/null 2>&1

FAIL=0
for i in 1 2 3 4 5; do
  TEXT="durability msg $i $STAMP"
  # start send in background
  export BARECHAT_DB_PATH="${BASE_DB}/${SENDER}"
  export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'dur-$SENDER').digest()[:32]).decode())")"
  $BIN send "$SENDER" "$PASS" --device-id "$DEVICE" "$ROOM_ID" "$TEXT" > /tmp/dur_send_$i.log 2>&1 &
  SPID=$!
  # kill after random delay
  DELAY=$(python3 -c "import random; print(random.choice([0.05,0.1,0.2,0.3,0.5]))")
  sleep "$DELAY"
  kill -9 "$SPID" 2>/dev/null || true
  wait "$SPID" 2>/dev/null || true
  # Diag: dump send_queue_events from sender store right after kill.
  python3 - "$BASE_DB/$SENDER/matrix-sdk-state.sqlite3" <<'PYDUMP' 2>/dev/null || true
import sqlite3,sys
db=sys.argv[1]
try:
    con=sqlite3.connect(db)
    n=con.execute("select count(*) from send_queue_events").fetchone()[0]
    print(f"DIAG queue rows after kill: {n}")
    con.close()
except Exception as e:
    print("DIAG queue dump err:", e)
PYDUMP
  # flush queue
  env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy -u ALL_PROXY -u all_proxy NO_PROXY='*' no_proxy='*' BARECHAT_HS="$BARECHAT_HS" \
    BARECHAT_DB_PATH="${BASE_DB}/${SENDER}" BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'dur-$SENDER').digest()[:32]).decode())")" \
    $BIN sync "$SENDER" "$PASS" --device-id "$DEVICE" >/dev/null 2>&1 || true
  # verify count on server via receiver
  export BARECHAT_DB_PATH="${BASE_DB}/${RECV}"
  export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'dur-$RECV').digest()[:32]).decode())")"
  COUNT=$(env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy -u ALL_PROXY -u all_proxy NO_PROXY='*' no_proxy='*' BARECHAT_HS="$BARECHAT_HS" \
    $BIN timeline "$RECV" "$PASS" --device-id "$DEVICE" "$ROOM_ID" 50 2>/dev/null | python3 -c 'import json,sys; lines=[l for l in sys.stdin if l.strip().startswith("{")]; d=json.loads(lines[-1]) if lines else {}; print(sum(1 for e in d.get("events",[]) if e.get("body")==sys.argv[1]))' "$TEXT")
  echo "iteration $i delay=$DELAY count=$COUNT"
  if [[ "$COUNT" != "1" ]]; then
    echo "FAIL iteration $i: expected 1, got $COUNT"
    FAIL=1
  fi
done

if [[ "$FAIL" -eq 0 ]]; then
  echo "ALL 5 ITERATIONS PASSED"
  exit 0
else
  echo "SOME ITERATIONS FAILED"
  exit 1
fi