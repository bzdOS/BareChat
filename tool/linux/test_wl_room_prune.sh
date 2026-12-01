#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_WL_ROOM_PRUNE
# purpose: hs_prune / hs_restart of wl_scenario.sh against a stub server dir.
# intent: room files older than 24 h go while the server is stopped, younger ones stay, the log says
#   "rooms pruned: N"; nothing is deleted with WL_HS_DIR unset or the server still answering; the accounts file
#   and token secret are never touched. Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# END_TEST_WL_ROOM_PRUNE
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'kill $(cat "$T"/*.pid 2>/dev/null) 2>/dev/null; rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
PORT=$((20000 + RANDOM % 20000)); mkdir -p "$T/hs/www/_matrix/client" "$T/hs/data/rooms/sub"; echo '{}' >"$T/hs/www/_matrix/client/versions"
cat >"$T/srv.py" <<'S'
import http.server, os, sys
os.chdir(sys.argv[2]); http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), http.server.SimpleHTTPRequestHandler).serve_forever()
S
cat >"$T/hs/start.sh" <<S
#!/usr/bin/env bash
nohup python3 "$T/srv.py" $PORT "$T/hs/www" >/dev/null 2>&1 </dev/null &
echo \$! >"$T/hs.pid"; sleep 1
S
cat >"$T/hs/stop.sh" <<S
#!/usr/bin/env bash
kill "\$(cat "$T/hs.pid")" 2>/dev/null; exit 0
S
chmod +x "$T/hs/start.sh" "$T/hs/stop.sh"
eval "$(sed -n '/^hs_up() {/p' "$here/wl_scenario.sh")"
for f in hs_start hs_state hs_wait_gone hs_prune hs_restart; do eval "$(sed -n "/^$f() {/,/^}/p" "$here/wl_scenario.sh")"; done
export WL_HS_USER="$(id -un)" WL_HS_URL="http://127.0.0.1:$PORT" WL_HS_PID_FILE="$T/hs.pid" WL_HS_STOP_WAIT=10 WL_HS_WAIT=10
unset WL_HS_TOKEN_SECRET_FILE http_proxy https_proxy HTTP_PROXY HTTPS_PROXY
R="$T/hs/data/rooms"
seed() {
  rm -rf "$R"; mkdir -p "$R/sub"
  for i in 1 2 3; do touch -d '2 days ago' "$R/old$i"; done
  touch -d '3 days ago' "$R/sub/oldsub"
  touch "$R/new1"; touch -d '2 hours ago' "$R/new2"
  echo acc >"$T/hs/data/accounts.jsonl"; echo sec >"$T/hs/data/token.secret"
  touch -d '9 days ago' "$T/hs/data/accounts.jsonl" "$T/hs/data/token.secret"
}
have() { ls "$R" "$R/sub" 2>/dev/null | grep -v '^$' | grep -v ':' | sort | tr '\n' ' '; }

# 1: server up, restart: stop, prune, start
seed; export WL_HS_DIR="$T/hs"
"$WL_HS_DIR/start.sh"; sleep 0.5
hs_restart >"$T/out1" 2>&1; rc=$?
chk "restart rc" "$rc" 0
chk "only old deleted" "$(have)" "new1 new2 sub "
chk "log line" "$(grep -c '^rooms pruned: 4$' "$T/out1")" 1
chk "log lines" "$(grep -c 'rooms pruned' "$T/out1")" 1
chk "accounts kept" "$(cat "$T/hs/data/accounts.jsonl")" acc
chk "token kept" "$(cat "$T/hs/data/token.secret")" sec
kill "$(cat "$T/hs.pid")"; sleep 0.5

# 2: server still up: hs_prune deletes nothing
seed; "$WL_HS_DIR/start.sh"; sleep 0.5
out="$(hs_prune 2>&1)"
chk "up: nothing deleted" "$(ls "$R" | wc -l)" 6
chk "up: no log" "$out" ""
kill "$(cat "$T/hs.pid")"; sleep 0.5

# 3: WL_HS_DIR unset (stopped server)
seed; out="$(WL_HS_DIR= hs_prune 2>&1)"
chk "unset: nothing deleted" "$(ls "$R" | wc -l)" 6
chk "unset: no log" "$out" ""

# 4: rooms dir missing: no-op
rm -rf "$R"; out="$(hs_prune 2>&1)"; rc=$?
chk "missing rc" "$rc" 0
chk "missing no log" "$out" ""

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1; fi
