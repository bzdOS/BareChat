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
for f in hs_start hs_state hs_wait_gone hs_restart hs_start_wait; do eval "$(sed -n "/^$f() {/,/^}/p" "$here/wl_scenario.sh")"; done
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

# 3: start after a cut (net_up, media_net_restore): start.sh gives up after 1 s (rc 1), the server answers 2 s after
#    that; the wait counts WL_HS_WAIT from start.sh's return, so it passes (seen 08.12: 30 s counted from the call failed)
start_wait() { ( log="$T/log"; sleep() { command sleep 0.2; }; fail() { echo "FAIL $1: $2"; exit 1; }; hs_start_wait "$1"; echo "up" ); }
echo 0 >"$T/delay"; "$WL_HS_DIR/start.sh" >/dev/null 2>&1; "$WL_HS_DIR/stop.sh"; hs_wait_gone >/dev/null
echo 3 >"$T/delay"
chk "start after cut, slow bind" "$(WL_HS_WAIT=4 start_wait media_x)" up
chk "start.sh stderr kept in the log" "$(grep -c 'no answer after 1s' "$T/log")" 1
"$WL_HS_DIR/stop.sh"; hs_wait_gone >/dev/null

# 4: never answers: the failure names the step, start.sh's rc and last stderr line, the budget and the state
echo 600 >"$T/delay"
got4="$(WL_HS_WAIT=2 start_wait media_x)"
chk "never-up after cut fails the step" "$(printf '%s' "$got4" | grep -c '^FAIL media_x: server answers after start.sh: start.sh rc=1 (no answer after 1s), 2s after it returned: pid=[0-9]* alive=yes port=[0-9]* bound=no answers=no$')" 1
kill "$(pidof_new)" 2>/dev/null

# 5: media_net_restore after the server is back: a no-network node still in the tree fails the step and the
#    failure names that node (seen 08.12: "still shows the no-network state" said nothing about what matched)
eval "$(sed -n '/^sem_has() {/,/^}/p' "$here/wl_scenario.sh")"
eval "$(sed -n '/^media_net_restore() {/,/^}/p' "$here/wl_scenario.sh")"
cat >"$T/sem" <<'S'
#!/usr/bin/env bash
[ -e "$SEM_TREE" ] || exit 1
printf '%s\n' "$(cat "$SEM_TREE")"; exit 0
S
chmod +x "$T/sem"
restore() { ( hs_start_wait() { :; }; sleep() { :; }; fail() { echo "FAIL $1: $2"; exit 1; }
  SECONDS=0; net_wait=0; offline_re=x; STAND_WL_RUN="$T"; WL_SEMANTICS_CMD="$T/sem"; media_net_restore media_x; echo "ok" ); }
printf '{"name": "Не удалось отправить файл"}' >"$T/tree"
chk "restore with a no-network node names it" "$(SEM_TREE="$T/tree" restore)" 'FAIL media_x: app still shows the no-network state after the server returned (matched: {"name": "Не удалось отправить файл"};)'
chk "restore without a no-network node passes" "$(SEM_TREE="$T/none" restore)" ok

# 6: the scenario's own queued text, delivered after the reconnect, is not a no-network state (seen 08.12 run 065102:
#    the text was named wl-offline-text-*, the real offline_re searches "offline" in every node, and the delivered
#    bubble kept media_net_restore failing). The real regex and the real shared text, a tree with only that bubble.
eval "$(grep -m1 '^offline_re=' "$here/wl_scenario.sh")"
ot6="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["offline_names"]["linux"]["text"].format(run="065102"))' "$here/../scenario/media_steps.json")"
# a tree read that applies the needles with wl_semantics.py's own matcher (match_all) to the nodes in $SEM_TREE
cat >"$T/sem6" <<S
#!/usr/bin/env python3
import json, os, sys
sys.path.insert(0, "$here")
import wl_semantics
nodes = [json.load(open(os.environ["SEM_TREE"], encoding="utf-8"))]
ok, hits = wl_semantics.match_all(nodes, [a for a in sys.argv[2:] if a != "--regex"], regex=True)
for n in hits: print(json.dumps(n, ensure_ascii=False))
sys.exit(0 if ok else 1)
S
chmod +x "$T/sem6"
restore_real() { ( hs_start_wait() { :; }; sleep() { :; }; fail() { echo "FAIL $1: $2"; exit 1; }
  SECONDS=0; net_wait=0; STAND_WL_RUN="$T"; WL_SEMANTICS_CMD="$T/sem6"; media_net_restore media_x; echo "ok" ); }
printf '{"name": "%s\\nОтправлено 8 дек., 07:22\\nЗашифровано", "role": "button"}' "$ot6" >"$T/tree6"
chk "delivered queued-text bubble is not a no-network state" "$(SEM_TREE="$T/tree6" restore_real)" ok
printf '{"name": "Нет соединения с сервером"}' >"$T/tree7"
chk "real offline_re still catches a no-network banner" "$(SEM_TREE="$T/tree7" restore_real | grep -c '^FAIL media_x: app still shows the no-network state')" 1

# 7: the evidence reads the log of the app running NOW. app_start (real function, dbus-run-session stubbed to exit) records its
#    log; after a second app_start (the step-7 restart of the scenario, app-a2.log) media_net_restore hands THAT log to
#    wl_media.py, not app-a1.log (seen 09.12 run 0441bc8c: "sync round lines: 0" because the stale first log was read).
eval "$(sed -n '/^app_start() {/,/^}/p' "$here/wl_scenario.sh")"
mkdir -p "$T/bin"; printf '#!/usr/bin/env bash\nexit 0\n' >"$T/bin/dbus-run-session"; chmod +x "$T/bin/dbus-run-session"
rapp() { ( PATH="$T/bin:$PATH"; sleep() { :; }; STAND_WL_RUN="$T"; pids=""; app_start "$T/home" "$1" >/dev/null 2>&1
  [ -n "${2:-}" ] && app_start "$T/home" "$2" >/dev/null 2>&1
  hs_start_wait() { :; }; fail() { echo "FAIL $1: $2"; exit 1; }
  SECONDS=0; net_wait=0; offline_re=x; WL_SEMANTICS_CMD="$T/sem"; out="$T/out"; media_net_restore media_x; echo "$WL_MEDIA_APP_LOG" ); }
chk "evidence app log is the first instance's before a restart" "$(rapp "$T/out/app-a1.log" | tail -1)" "$T/out/app-a1.log"
chk "evidence app log is the restarted instance's after the restart" "$(rapp "$T/out/app-a1.log" "$T/out/app-a2.log" | tail -1)" "$T/out/app-a2.log"

# 8: one resolver for the server request log: WL_HS_LOG, else start.sh's own $TESTHS_DATA/hs.log, else nothing
eval "$(sed -n '/^hs_log_path() {/,/^}/p' "$here/wl_scenario.sh")"
chk "hs log: TESTHS_DATA/hs.log" "$(WL_HS_LOG= TESTHS_DATA=/d/x hs_log_path)" "/d/x/hs.log"
chk "hs log: explicit WL_HS_LOG wins" "$(WL_HS_LOG=/e/h.log TESTHS_DATA=/d/x hs_log_path)" "/e/h.log"
chk "hs log: none known is empty" "$(WL_HS_LOG= TESTHS_DATA= hs_log_path)" ""

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1; fi
