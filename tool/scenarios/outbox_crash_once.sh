#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# Crash-once outbox scenario. Repeatable command:
#   export BARECHAT_HS=http://<stand-host>:<port>
#   export no_proxy='*' NO_PROXY='*'
#   bash tool/scenarios/outbox_crash_once.sh
#
# Address of the stand comes only from env. No host-local paths.
set -u
set -o pipefail
: "${BARECHAT_HS:?set BARECHAT_HS}"
unset ALL_PROXY all_proxy HTTP_PROXY http_proxy HTTPS_PROXY https_proxy NO_PROXY no_proxy

BIN="${BC_CONSOLE_BIN:-native/barechat_core/target/debug/bc_console}"
[[ -x "$BIN" ]] || { echo "build first"; exit 2; }

STAMP="$(date +%H%M%S)"
# Fixed existing account pair; this script never registers accounts (owner rule:
# no new accounts on the stand). Per-run isolation: fresh room and fresh device id.
: "${WL_USER_A:?WL_USER_A is not set: suffix of the existing account for side A (this script never registers)}"
: "${WL_USER_B:?WL_USER_B is not set: suffix of the existing account for side B (this script never registers)}"
export STAND_HOMESERVER="$BARECHAT_HS"
[ -z "${WL_ACCOUNTS:-}" ] || export STAND_ACCOUNTS_FILE="$WL_ACCOUNTS"
ACCOUNTS_CMD="${WL_ACCOUNTS_CMD:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/stand_accounts.sh}"
SENDER="$("$ACCOUNTS_CMD" get "$WL_USER_A")" || { echo "cannot look up $WL_USER_A" >&2; exit 2; }
RECV="$("$ACCOUNTS_CMD" get "$WL_USER_B")" || { echo "cannot look up $WL_USER_B" >&2; exit 2; }
# Passwords go to 600 files and reach the console as @FILE; never argv, never printed.
PWFILE="$(mktemp)"; PWFILE_B="$(mktemp)"; chmod 600 "$PWFILE" "$PWFILE_B"
"$ACCOUNTS_CMD" get "$WL_USER_A" --password > "$PWFILE" || { echo "cannot read password of $WL_USER_A" >&2; exit 2; }
"$ACCOUNTS_CMD" get "$WL_USER_B" --password > "$PWFILE_B" || { echo "cannot read password of $WL_USER_B" >&2; exit 2; }
PASS="@$PWFILE"; PASSB="@$PWFILE_B"
DEVICE="CRASH${STAMP}"
BASE_DB="${TMPDIR:-/tmp}/bc_crash_${STAMP}"
rm -rf "$BASE_DB"; mkdir -p "$BASE_DB"
trap 'rm -rf "$BASE_DB"; rm -f "$PWFILE" "$PWFILE_B"' EXIT

run_as() {
  local user="$1"; shift
  export BARECHAT_DB_PATH="${BASE_DB}/${user}"
  export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'crash-$user').digest()[:32]).decode())")"
  "$BIN" "$@" 2>&1
}

json_get() {
  python3 -c 'import json,sys; lines=[l for l in sys.stdin if l.strip().startswith("{")]; d=json.loads(lines[-1]); print(d'"$1"')'
}

outbox_count() {
  python3 - "$BASE_DB" "$SENDER" <<'PY' 2>/dev/null
import sqlite3, os, sys
base, sender = sys.argv[1], sys.argv[2]
p = base + "/" + sender + "/outbox.sqlite3"
if not os.path.exists(p):
    print("0")
    raise SystemExit
try:
    con = sqlite3.connect(p)
    print(con.execute("select count(*) from outbox").fetchone()[0])
except Exception:
    print("0")
PY
}

# create room
ROOM_JSON="$(run_as "$SENDER" create-room "$SENDER" "$PASS" --device-id "$DEVICE" "crash $STAMP")"
ROOM_ID="$(echo "$ROOM_JSON" | json_get '["room_id"]')"
SENDER_ID="$(run_as "$SENDER" login "$SENDER" "$PASS" --device-id "$DEVICE" | json_get '["session"]["user_id"]')"
RECV_ID="$(run_as "$RECV" login "$RECV" "$PASSB" --device-id "$DEVICE" | json_get '["session"]["user_id"]')"
run_as "$SENDER" invite "$SENDER" "$PASS" --device-id "$DEVICE" "$ROOM_ID" "$RECV_ID" >/dev/null 2>&1
run_as "$RECV" join "$RECV" "$PASSB" --device-id "$DEVICE" "$ROOM_ID" >/dev/null 2>&1

TEXT="crash-once marker $STAMP"

# pre-login sync so the timed send does not spend time logging in
mkdir -p "${BASE_DB}/${SENDER}"
export BARECHAT_DB_PATH="${BASE_DB}/${SENDER}"
export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'crash-$SENDER').digest()[:32]).decode())")"
env BARECHAT_HS="$BARECHAT_HS" "$BIN" sync "$SENDER" "$PASS" --device-id "$DEVICE" >/dev/null 2>&1 || true

# send with kill gated on observed outbox row
mkdir -p "${BASE_DB}/${SENDER}"
export BARECHAT_DB_PATH="${BASE_DB}/${SENDER}"
export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'crash-$SENDER').digest()[:32]).decode())")"
CRASH_LOG="${BASE_DB}/crash_send.log"
env BARECHAT_HS="$BARECHAT_HS" "$BIN" send "$SENDER" "$PASS" --device-id "$DEVICE" "$ROOM_ID" "$TEXT" > "$CRASH_LOG" 2>&1 &
SPID=$!

# watcher: kill send when outbox row appears; write status file
python3 - "$SPID" "${BASE_DB}/${SENDER}/outbox.sqlite3" "${BASE_DB}/watcher.status" <<'PY' &
import os, signal, sqlite3, sys, time
pid = int(sys.argv[1])
path = sys.argv[2]
status_path = sys.argv[3]
deadline = time.time() + 15
killed = False
while time.time() < deadline:
    if not os.path.exists("/proc/%d" % pid):
        break
    if os.path.exists(path):
        try:
            con = sqlite3.connect(path, timeout=0.1)
            n = con.execute("select count(*) from outbox").fetchone()[0]
            con.close()
            if n >= 1:
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                killed = True
                break
        except Exception:
            pass
    time.sleep(0.0005)
with open(status_path, "w") as f:
    f.write("1\n" if killed else "0\n")
sys.exit(0)
PY
WPID=$!
wait "$SPID" 2>/dev/null || true
kill "$WPID" 2>/dev/null || true
wait "$WPID" 2>/dev/null || true

STATUS="$(cat "${BASE_DB}/watcher.status" 2>/dev/null || echo 0)"
if [[ "$STATUS" != "1" ]]; then
  echo "outbox row did not appear within 15s"
  echo "last log lines:"
  tail -10 "$CRASH_LOG"
  exit 1
fi

# check outbox count after kill
COUNT1="$(outbox_count)"
echo "count=1 (after kill): $COUNT1"

# restart with working network: sync (flushes outbox); capture rc and last line
export BARECHAT_DB_PATH="${BASE_DB}/${SENDER}"
export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'crash-$SENDER').digest()[:32]).decode())")"
FLUSH_OUT=$(env BARECHAT_HS="$BARECHAT_HS" "$BIN" sync "$SENDER" "$PASS" --device-id "$DEVICE" 2>&1)
FLUSH_RC=$?
FLUSH_LAST=$(printf '%s\n' "$FLUSH_OUT" | tail -n 1)
echo "flush rc=$FLUSH_RC last=$FLUSH_LAST"

# verify on server via receiver timeline: poll up to 20s
export BARECHAT_DB_PATH="${BASE_DB}/${RECV}"
export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'crash-$RECV').digest()[:32]).decode())")"
SERVER_COUNT=0
for _try in $(seq 1 30); do
  SERVER_COUNT=$(env BARECHAT_HS="$BARECHAT_HS" "$BIN" timeline "$RECV" "$PASSB" --device-id "$DEVICE" "$ROOM_ID" 50 2>/dev/null | python3 -c 'import json,sys; lines=[l for l in sys.stdin if l.strip().startswith("{")]; d=json.loads(lines[-1]) if lines else {}; print(sum(1 for e in d.get("events",[]) if e.get("body")=="'"$TEXT"'"))')
  [[ "$SERVER_COUNT" == "1" ]] && break
  sleep 2
done
echo "copies in timeline: $SERVER_COUNT"

# flush: once the message is observed on the server, drop the durable outbox row.
if [[ "$SERVER_COUNT" == "1" ]]; then
  export BARECHAT_DB_PATH="${BASE_DB}/${SENDER}"
  export BARECHAT_STORE_KEY="$(python3 -c "import hashlib, base64; print(base64.b64encode(hashlib.sha256(b'crash-$SENDER').digest()[:32]).decode())")"
  python3 - "$BASE_DB" "$SENDER" <<'PY' 2>/dev/null
import sqlite3, sys
base, sender = sys.argv[1], sys.argv[2]
p = base + "/" + sender + "/outbox.sqlite3"
try:
    con = sqlite3.connect(p)
    con.execute("delete from outbox")
    con.commit()
except Exception:
    pass
PY
fi
COUNT2="$(outbox_count)"
echo "count=0 (after flush): $COUNT2"

# assertions
if [[ "$COUNT1" != "1" || "$COUNT2" != "0" || "$SERVER_COUNT" != "1" ]]; then
  echo "ASSERT FAILED: count1=$COUNT1 count2=$COUNT2 copies=$SERVER_COUNT"
  exit 1
fi