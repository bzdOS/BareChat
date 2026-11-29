#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_HS_RESTART
# purpose: The server restart of wl_scenario.sh against a fake slow-exiting, slow-starting server.
# intent: stop.sh returns while the old process still holds the port (exits 2 s later) and the new one needs
#   3 s to listen while start.sh gives up after 1 s. The restart must wait for the old one, start once, wait for
#   the answer; a server that never comes up must still FAIL with its real state. Without hs_restart the test
#   runs the old inline sequence (stop.sh; start; one hs_up) and fails.
#   Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# END_TEST_HS_RESTART
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'kill $(cat "$T"/*.pid 2>/dev/null) 2>/dev/null; rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
PORT=$((20000 + RANDOM % 20000)); mkdir -p "$T/hs/www/_matrix/client"; echo '{}' >"$T/hs/www/_matrix/client/versions"
cat >"$T/srv.py" <<'S'
import http.server, signal, sys, time, os
delay, exitdelay, port, www = float(sys.argv[1]), float(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
def term(*_):
    time.sleep(exitdelay); os._exit(0)
signal.signal(signal.SIGTERM, term)
time.sleep(delay)
os.chdir(www)
http.server.ThreadingHTTPServer(("127.0.0.1", port), http.server.SimpleHTTPRequestHandler).serve_forever()
S
# start.sh: spawn the server (start delay from $T/delay), wait only 1 s for it like the real one's short wait, rc 1 on no answer
cat >"$T/hs/start.sh" <<S
#!/usr/bin/env bash
nohup python3 "$T/srv.py" "\$(cat "$T/delay")" 2 $PORT "$T/hs/www" >/dev/null 2>&1 </dev/null &
echo \$! >"$T/hs.pid"
sleep 1
curl -sf --noproxy '*' --max-time 1 http://127.0.0.1:$PORT/_matrix/client/versions >/dev/null || { echo "no answer after 1s" >&2; exit 1; }
S
# stop.sh: SIGTERM and return at once; the process needs 2 s to exit (the race)
cat >"$T/hs/stop.sh" <<S
#!/usr/bin/env bash
kill "\$(cat "$T/hs.pid")" 2>/dev/null; exit 0
S
chmod +x "$T/hs/start.sh" "$T/hs/stop.sh"
eval "$(sed -n '/^hs_up() {/p' "$here/wl_scenario.sh")"
for f in hs_start hs_state hs_wait_gone hs_restart; do eval "$(sed -n "/^$f() {/,/^}/p" "$here/wl_scenario.sh")"; done
export WL_HS_DIR="$T/hs" WL_HS_URL="http://127.0.0.1:$PORT" WL_HS_PID_FILE="$T/hs.pid" WL_HS_STOP_WAIT=10 WL_HS_WAIT=10
unset WL_HS_TOKEN_SECRET_FILE http_proxy https_proxy
restart() { if declare -F hs_restart >/dev/null; then hs_restart; else "$WL_HS_DIR/stop.sh" && hs_start && hs_up; fi; }
pidof_new() { cat "$T/hs.pid"; }

# 1: slow exit of the old one, slow start of the new one
echo 0 >"$T/delay"; "$WL_HS_DIR/start.sh" >/dev/null 2>&1; old="$(pidof_new)"
echo 3 >"$T/delay"
restart >"$T/out1" 2>&1; rc=$?
chk "slow restart rc" "$rc" 0
chk "slow restart answers" "$(hs_up && echo up || echo down)" up
chk "old process is gone" "$(kill -0 "$old" 2>/dev/null && echo alive || echo gone)" gone
kill "$(pidof_new)" 2>/dev/null; sleep 2.5

# 2: the new one never listens: must FAIL once, with its state in the message
echo 0 >"$T/delay"; "$WL_HS_DIR/start.sh" >/dev/null 2>&1; echo 600 >"$T/delay"
WL_HS_WAIT=3 restart >"$T/out2" 2>&1; rc=$?
chk "never-up rc" "$([ "$rc" != 0 ] && echo fail || echo ok)" fail
chk "never-up reports state" "$(grep -c 'alive=yes.*bound=no' "$T/out2")" 1
kill "$(pidof_new)" 2>/dev/null

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1; fi
