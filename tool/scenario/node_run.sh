#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_NODE_RUN
# purpose: Start wl_scenario.sh of one pushed build on the spare node under the node's limits and end with
#   one line GATE=<n> REPEAT=<n> SCENARIO=<the scenario's own last line>. Replaces spare_node_run.sh with the
#   same contract; the difference is how a step is confined.
# intent: Every step runs through run_unit.sh as its own systemd service with MemoryMax=6G at nice 19, so when
#   the step ends everything it started (the desktop session's bus, gvfs, wsdd) is killed with it; the old
#   `systemd-run --scope` left them running for days. The step runs inside a11y_bus.sh, which gives each D-Bus
#   session of it (each app instance) an accessibility bus of its own (the stock one cannot start its registry inside a
#   user unit). Each run gets a test matrix server of its own (a fresh stand): empty data, accounts registered
#   for the run, removed after it. With WL_FRESH_HS=0 the old shared server is used: it must outlive a step, so it
#   never lives in a step's unit: before and after a run this script starts it as its own service (run-barechat-hs)
#   when it does not answer. Refuses (rc 2) while another run holds the node's
#   run lock ($RUNS/.run.lock), while the power canary file exists or the package temperature is above
#   FR_MAX_TEMP (80). A sampler writes load, MemAvailable and temperature to sampler.tsv in the run directory
#   every FR_SAMPLE seconds and is stopped on any exit. On a green scenario the build name is written to GREEN
#   in the store, which spare_node.sh's retention keeps. After the run only the newest SPARE_KEEP_RUNS (5) run
#   directories stay in $RUNS: the one just ended always, plus runs named in SPARE_PIN_FILE.
#   With SPARE_WATCH_STDIN=1 (node_cmd.sh run sets it) the end of stdin means the caller is gone (its run was
#   superseded or killed): the run stops its step units, ends and removes its own server, freeing the run lock.
#   Without this the run went on to its end on the node, under the next run's feet.
# context: Usage: bash node_run.sh <sha8>, from the scenario sources the push shipped to the node
#   ($SPARE_SRC_ROOT/wl-scn-src-<sha8>/tool/scenario/), started by node_cmd.sh run.
#   Full mode (default; what push_build passes) defaults WL_GATES=1 and WL_R_N=20 when unset or empty.
#   SPARE_MODE=lite (manual use only) replaces the full scenario by a short run, three parts each
#   named in the SCENARIO text as console=ok|FAIL gui=ok|FAIL showcase=ok|FAIL: the plain
#   wl_scenario.sh once (no WL_GATES, no repeats; REPEAT=1 in the final line), wl_lite_checks.sh console (signs in as the
#   scenario's own accounts, same WL_RUN_ID), wl_lite_checks.sh showcase (seed.py --dry-run). The lite parts register no
#   account. Default full.
#   WL_CONSOLE_BIN: when $SPARE_STORE/<sha8>/bc_console exists it is exported as that file (over the env file and caller)
#   unless WL_CONSOLE_BIN_FORCE=1; the chosen console and its sha256 prefix go to stderr.
#   Env: SPARE_MODE, SPARE_STORE, SPARE_SRC_ROOT, SPARE_RUNS, SPARE_KEEP_RUNS, SPARE_PIN_FILE, FR_ENV_FILE (sourced: the WL_* settings of
#   the node; this script reads no credentials itself), FR_CANARY (/run/ups-guard.canary),
#   FR_TEMP_CMD (prints degrees C; tests), FR_SYSTEMD_RUN (systemd-run binary; tests, read by run_unit.sh), FR_SYSTEMCTL, FR_HS_UNIT (tests).
# END_NODE_RUN
set -uo pipefail
s8="${1:-}"; [[ "$s8" =~ ^[0-9a-f]{8}$ ]] || { echo "usage: node_run.sh <sha8>" >&2; exit 2; }
STORE="${SPARE_STORE:-/var/tmp/barechat-builds}"; SRC_ROOT="${SPARE_SRC_ROOT:-/var/tmp}"; RUNS="${SPARE_RUNS:-/var/tmp/wl-runs}"
mode="${SPARE_MODE:-full}"; case "$mode" in lite|full) ;; *) echo "usage: SPARE_MODE must be lite or full" >&2; exit 2 ;; esac
canary="${FR_CANARY:-/run/ups-guard.canary}"; max_temp="${FR_MAX_TEMP:-80}"; sample="${FR_SAMPLE:-5}"
# exported, so the scenario this script starts sees the WL_* settings
[ -z "${FR_ENV_FILE:-}" ] || { set -a; . "$FR_ENV_FILE"; set +a; }
# full mode is gated: an unset (or empty) WL_GATES / WL_R_N means gates on and 20 repeats; the env file or caller may override
[ "$mode" != full ] || { export WL_GATES="${WL_GATES:-1}" WL_R_N="${WL_R_N:-20}"; }
temp() {
  if [ -n "${FR_TEMP_CMD:-}" ]; then $FR_TEMP_CMD; return; fi
  LC_ALL=C sensors 2>/dev/null | sed -n 's/^Package id 0: *+\{0,1\}\([0-9]*\).*/\1/p' | head -1
}
[ ! -e "$canary" ] || { echo "node_run: power canary $canary present; not starting" >&2; exit 2; }
t="$(temp)"
if [ -n "$t" ] && [ "$t" -gt "$max_temp" ]; then echo "node_run: package temperature ${t}C above ${max_temp}C; not starting" >&2; exit 2; fi
# one run at a time on the node: concurrent scenarios share one display, one matrix
# server and one account set; the second refuses instead of colliding mid-run
mkdir -p "$RUNS"
exec 9>"$RUNS/.run.lock"
flock -n 9 || { echo "node_run: another run is active on the node ($RUNS/.run.lock held); not starting" >&2; exit 2; }
here="$(cd "$(dirname "$0")" && pwd)"
# START_CALLER_WATCH
# purpose: Stop this run when its caller is gone: stdin at EOF. The watcher sends TERM to this script and stops the
#   step units (run-wl-scn-<pid>-<n>) until the script has ended; the TERM takes effect when the step's systemd-run
#   returns, and the EXIT trap then removes the run's server.
# sideEffects: one background subshell (builtin read only; it does not hold the run lock).
# END_CALLER_WATCH
unit_prefix="run-wl-scn-$$"; steps=0; watch=""
if [ "${SPARE_WATCH_STDIN:-}" = 1 ]; then
  trap : PIPE   # the caller's end of stdout is gone too: a failed write must not end the script before its cleanup
  trap 'exit 143' TERM INT HUP
  exec 3<&0
  ( while read -r -u 3 _; do :; done
    export XDG_RUNTIME_DIR="/run/user/$(id -u)" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
    kill -TERM $$
    while kill -0 $$ 2>/dev/null; do ${FR_SYSTEMCTL:-systemctl} --user stop "$unit_prefix-*.service"; sleep 1; done
  ) 9>&- >/dev/null 2>&1 &
  watch=$!
  exec 3<&-
fi
scn="$SRC_ROOT/wl-scn-src-$s8/tool/linux/wl_scenario.sh"
[ -f "$scn" ] && [ -d "$STORE/$s8" ] || { echo "node_run: build or scenario sources of $s8 missing (push first)" >&2; exit 2; }
mkdir -p "$RUNS"
# the peer console the push shipped with this build (built from the same sha) serves the media steps; it wins over a
# WL_CONSOLE_BIN of the env file or caller, which is used only when none was shipped or WL_CONSOLE_BIN_FORCE=1
# (a fixed console from an old master kept console fixes away from the media steps)
if [ "${WL_CONSOLE_BIN_FORCE:-0}" != 1 ] && [ -x "$STORE/$s8/bc_console" ]; then export WL_CONSOLE_BIN="$STORE/$s8/bc_console"; fi
if [ -n "${WL_CONSOLE_BIN:-}" ]; then
  echo "node_run: console $WL_CONSOLE_BIN sha256=$(sha256sum "$WL_CONSOLE_BIN" 2>/dev/null | cut -c1-12)" >&2
fi
export WL_BUNDLE="$STORE/$s8" WL_OUT="$RUNS" WL_EXPECT_BUILD="$s8"
# purpose: make sure the shared test matrix server answers. It runs as its own service (run-barechat-hs), not in a
#   step's unit: it is shared by all runs, and a step's unit takes everything left in it down when the step ends.
#   The service runs the server through $WL_HS_DIR/start.sh and ends when that server ends, so the node's
#   stop.sh (pid file, exe check) keeps working on it. The server is found by the port of WL_HS_URL, not by a
#   pid file: start.sh of the node is not the in-repo copy and keeps its pid file elsewhere (the spare node's
#   writes <dir>/run/hs.pid), and a service that read a missing file ended at once and took the server it had just
#   started down with it. start.sh's own rc does not count: it gives up after its short wait (15 s) while the
#   server may still bind, so the service waits WL_HS_WAIT s (60) for the port, as the scenario's hs_restart does.
#   Does nothing when no server is configured.
# input: WL_HS_URL, WL_HS_DIR, TESTHS_BIN, WL_HS_TOKEN_SECRET_FILE, WL_HS_USER, WL_HS_WAIT from the env file.
# output: rc 0 when the server answers. sideEffects: may start the unit run-barechat-hs.
hs_up() { curl -sf --noproxy '*' --max-time 5 "$WL_HS_URL/_matrix/client/versions" >/dev/null; }
hs_ensure() {
  [ -n "${WL_HS_URL:-}" ] && [ -n "${WL_HS_DIR:-}" ] && [ -n "${TESTHS_BIN:-}" ] || return 0
  hs_up && return 0
  # root starts the server in the system manager as the run user; anybody else in their own user manager
  local as="" sc="${FR_SYSTEMCTL:-systemctl}"
  if [ "$(id -u)" = 0 ]; then as="${WL_HS_USER:-agent}"; else
    export XDG_RUNTIME_DIR="/run/user/$(id -u)" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
    sc="$sc --user"
  fi
  $sc stop "${FR_HS_UNIT:-run-barechat-hs}.service" 2>/dev/null
  # the supervising shell reads the token secret (a file the env file names), starts the server and stays until it ends
  bash "$here/run_unit.sh" --unit "${FR_HS_UNIT:-run-barechat-hs}" ${as:+--as "$as"} --detach --mem 2G --nice 0 -- bash -c '
    [ -z "${WL_HS_TOKEN_SECRET_FILE:-}" ] || export MATRIX_HS_TOKEN_SECRET="$(cat "$WL_HS_TOKEN_SECRET_FILE")"
    case "$WL_HS_URL ${TESTHS_ADDR:-127.0.0.1:}" in
      http://127.0.0.1:*" 127.0.0.1:"*|http://localhost:*" 127.0.0.1:"*)
        [ -n "${MATRIX_HS_REGISTRATION_TOKEN_FILE:-}" ] || export MATRIX_HS_REGISTRATION=open ;;
    esac
    "$WL_HS_DIR/start.sh" >/dev/null
    port="${WL_HS_URL##*:}"; port="${port%%/*}"; pid=""; t=$SECONDS
    while [ -z "$pid" ] && [ $((SECONDS - t)) -lt "${WL_HS_WAIT:-60}" ]; do
      pid="$(ss -Hltnp "sport = :$port" 2>/dev/null | sed -n "s/.*pid=\([0-9]*\).*/\1/p" | head -1)"
      [ -n "$pid" ] || sleep 0.5
    done
    [ -n "$pid" ] || { echo "node_run: no server listens on port $port ${WL_HS_WAIT:-60}s after start.sh" >&2; exit 1; }
    while kill -0 "$pid" 2>/dev/null; do sleep 1; done' 9>&- || return 1
  # the unit is up before the server answers: start.sh waits for it inside the unit
  local i; for i in $(seq $((2 * ${WL_HS_WAIT:-60} + 30))); do hs_up && return 0; sleep 0.5; done
  return 1
}
# START_FRESH_STAND
# purpose: Give this run a matrix server of its own: an empty data directory, a free port, two accounts registered
#   just now with a one-time registration token (fresh_accounts.py). The run's scenario is pointed at it through the
#   same names it already reads (WL_HS_DIR with the in-repo tool/linux/tesths start.sh/stop.sh, WL_HS_URL, WL_HS_LOG,
#   WL_ACCOUNTS, WL_USER_A, WL_USER_B), and the server and its directory are removed when the run ends.
# intent: One long-lived server shared by all runs kept everything every run left on it: after a week the two
#   accounts of the stand had 56 and 100 devices with keys, a room key went to each of them and the console's file
#   send outlasted its 20 s (media_recv_file red for a week). An integration run must start from nothing; a server
#   of its own makes stand cleanup (prune) unnecessary instead of trying to undo the previous runs.
# input: WL_FRESH_HS (1 by default; 0 keeps the shared server of the env file), TESTHS_BIN (the server binary of the
#   env file; without it no server is configured and nothing is started), WL_SERVER_NAME, WL_HS_TOKEN_SECRET_FILE,
#   WL_HS_WAIT, WL_FRESH_ROOT (where the run's directory is made, default /var/tmp).
# output: fresh_up rc 0 with the names above exported; fresh_down [run dir] stops the server, copies its log into the
#   run directory and removes the server's directory.
# sideEffects: one server process and one directory per run, both gone after it.
# END_FRESH_STAND
fresh=""
fresh_start() {
  ( [ -z "${WL_HS_TOKEN_SECRET_FILE:-}" ] || export MATRIX_HS_TOKEN_SECRET="$(cat "$WL_HS_TOKEN_SECRET_FILE")"
    exec "$WL_HS_DIR/start.sh" 9>&- ) >/dev/null
}
fresh_up() {
  local tesths="$SRC_ROOT/wl-scn-src-$s8/tool/linux/tesths" port sfx
  [ -x "$tesths/start.sh" ] && [ -x "$tesths/stop.sh" ] || { echo "node_run: $tesths/start.sh or stop.sh missing" >&2; return 1; }
  fresh="$(mktemp -d "${WL_FRESH_ROOT:-/var/tmp}/bc-run-hs.XXXXXX")" || return 1
  port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')" || return 1
  export TESTHS_DATA="$fresh/data" TESTHS_ADDR="127.0.0.1:$port" TESTHS_NAME="${WL_SERVER_NAME:-localhost}" \
    TESTHS_WAIT="${WL_HS_WAIT:-60}" MATRIX_HS_REGISTRATION_TOKEN_FILE="$fresh/registration.tok"
  export WL_HS_DIR="$tesths" WL_HS_URL="http://$TESTHS_ADDR" WL_HS_LOG="$fresh/data/hs.log" WL_ACCOUNTS="$fresh/accounts.env"
  fresh_start || { echo "node_run: the run's own server did not start: $(tail -3 "$WL_HS_LOG" 2>/dev/null | tr '\n' ' ')" >&2; return 1; }
  sfx="$(python3 "$here/fresh_accounts.py" --hs "$WL_HS_URL" --token-file "$MATRIX_HS_REGISTRATION_TOKEN_FILE" \
    --accounts "$WL_ACCOUNTS" --prefix bc_lin_ --count 2)" || return 1
  set -- $sfx; [ $# = 2 ] || { echo "node_run: no accounts registered" >&2; return 1; }
  export WL_USER_A="$1" WL_USER_B="$2"
  echo "node_run: the run's own server $WL_HS_URL in $fresh, accounts bc_lin_$1 bc_lin_$2" >&2
}
fresh_down() {
  [ -n "$fresh" ] || return 0
  "$WL_HS_DIR/stop.sh" >/dev/null 2>&1
  [ -z "${1:-}" ] || [ ! -d "$1" ] || cp "$WL_HS_LOG" "$1/hs.log" 2>/dev/null
  rm -rf "$fresh"; fresh=""
}
# the server answers between the parts of a run (a step may have stopped it and its unit took the restart down)
stand_ensure() {
  if [ -n "$fresh" ]; then hs_up || fresh_start; else hs_ensure; fi
}
if [ "${WL_FRESH_HS:-1}" = 1 ] && [ -n "${TESTHS_BIN:-}" ]; then
  if ! fresh_up; then
    fresh_down
    echo "GATE=${WL_GATES:-0} REPEAT=${WL_R_N:-20} SCENARIO=FAIL step=fresh_stand the run's own test server or its accounts could not be set up"
    exit 1
  fi
else
  hs_ensure || echo "node_run: the shared test server does not answer before the run; the scenario starts it" >&2
fi
log="$(mktemp)"; sampler=""
cleanup() { [ -z "$watch" ] || kill "$watch" 2>/dev/null; [ -z "$sampler" ] || kill "$sampler" 2>/dev/null; rm -f "$log"; fresh_down; }
trap cleanup EXIT
sampler_file="$RUNS/.sampler-$s8.tsv"; : > "$sampler_file"
( while :; do
    printf '%s\t%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(cut -d' ' -f1 /proc/loadavg)" "$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)" "$(temp)" >> "$sampler_file"
    sleep "$sample"
  done ) 9>&- &
sampler=$!
# each session of a step gets an accessibility bus of its own: inside a user unit the stock one cannot start its registry (a11y_bus.sh)
scoped() { steps=$((steps+1)); bash "$here/run_unit.sh" --unit "$unit_prefix-$steps" --mem 6G --nice 19 -- bash "$here/a11y_bus.sh" bash "$@" 9>&- 2>&1 | tee -a "$log"; }
if [ "$mode" = lite ]; then
  # lite: the plain GUI scenario once (no WL_GATES, so no second app and no repeats), console check, showcase dry run
  lite="$(dirname "$scn")/wl_lite_checks.sh"
  [ -f "$lite" ] || { echo "node_run: $lite missing (push first)" >&2; exit 2; }
  unset WL_GATES; WL_R_N=1
  # the console part signs in as the accounts the scenario of this run registers (the lite parts register none)
  export WL_RUN_ID="${WL_RUN_ID:-$(date +%H%M%S)}"
  part_ok() { grep -q "^LITE $1: OK" "$log" && echo ok || echo FAIL; }
  scoped "$scn"
  g="$(grep '^SCENARIO:' "$log" | tail -1)"; g="${g:-SCENARIO: none}"
  stand_ensure
  scoped "$lite" console
  c="$(part_ok console)"
  stand_ensure
  scoped "$lite" showcase
  s="$(part_ok showcase)"
  gs=FAIL; case "$g" in "SCENARIO: OK"*) gs=ok ;; esac
  body="${g#SCENARIO: }"
  if [ "$c$gs$s" != "okokok" ] && [ "$gs" = ok ]; then
    f=console; [ "$c" = ok ] && f=showcase
    body="FAIL step=lite_$f ${body#OK }"
  fi
  printf 'SCENARIO: %s console=%s gui=%s showcase=%s\n' "$body" "$c" "$gs" "$s" >> "$log"
else
  scoped "$scn"
fi
# whatever the steps left of the shared server went down with the last step's unit: bring it back for the next run
[ -n "$fresh" ] || hs_ensure || echo "node_run: the shared test server does not answer after the run" >&2
last="$(grep '^SCENARIO:' "$log" | tail -1)"; last="${last:-SCENARIO: none}"
case "$last" in "SCENARIO: OK"*) printf '%s\n' "$s8" > "$STORE/GREEN" ;; esac
d="$(printf '%s' "$last" | sed -n 's/.*table=\(.*\)\/steps.tsv.*/\1/p')"
[ -z "$d" ] || [ ! -d "$d" ] || cp "$sampler_file" "$d/sampler.tsv"
# the run's own server goes with the run; its log stays with the run's evidence
fresh_down "$d"
rm -f "$sampler_file"
# keep the newest SPARE_KEEP_RUNS runs on the node (the same 5 the pulled copies keep): nothing else ever removed them,
# and a full run (~160M, media databases included) filled the node's disk at about 3G a day. The run that just ended
# is never removed (node_cmd.sh pull fetches it next), nor a run named in SPARE_PIN_FILE. Run under the run lock, so
# no other run is writing.
keep="${SPARE_KEEP_RUNS:-5}"; [[ "$keep" =~ ^[1-9][0-9]*$ ]] || keep=5
pin="${SPARE_PIN_FILE:-/var/lib/fleet/state/pinned-runs.txt}"; n=0
for r in $(ls -1 "$RUNS" 2>/dev/null | grep '^scn-' | sort -r); do
  [ "$RUNS/$r" != "$d" ] || continue
  n=$((n+1)); [ "$n" -ge "$keep" ] || continue
  grep -qxF -- "$r" "$pin" 2>/dev/null && continue
  rm -rf -- "${RUNS:?}/$r"
done
echo "GATE=${WL_GATES:-0} REPEAT=${WL_R_N:-20} SCENARIO=${last#SCENARIO: }"
case "$last" in "SCENARIO: OK"*) exit 0;; *) exit 1;; esac
