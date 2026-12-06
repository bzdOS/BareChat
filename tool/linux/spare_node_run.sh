#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_SPARE_NODE_RUN
# purpose: Start wl_scenario.sh of one pushed build on the spare node under the node's limits and
#   end with one line GATE=<n> REPEAT=<n> SCENARIO=<the scenario's own last line>.
# intent: Refuses (rc 2) while another run holds the node's run lock ($RUNS/.run.lock), while
#   the power canary file exists or the package temperature is above
#   FR_MAX_TEMP (80); runs the scenario in one cgroup scope with MemoryMax=6G at nice 19; a
#   sampler writes load, MemAvailable and temperature to sampler.tsv in the run directory every
#   FR_SAMPLE seconds and is stopped on any exit. On a green scenario the build name is written
#   to GREEN in the store, which spare_node.sh's retention keeps.
# context: Usage: bash spare_node_run.sh <sha8>. Installed into $SPARE_STORE by `spare_node.sh push`.
#   Full mode (default; what push_build passes) defaults WL_GATES=1 and WL_R_N=20 when unset or empty.
#   SPARE_MODE=lite (manual use only) replaces the full scenario by a short run, three parts each
#   named in the SCENARIO text as console=ok|FAIL gui=ok|FAIL showcase=ok|FAIL: the plain
#   wl_scenario.sh once (no WL_GATES, no repeats; REPEAT=1 in the final line), wl_lite_checks.sh console (signs in as the
#   scenario's own accounts, same WL_RUN_ID), wl_lite_checks.sh showcase (seed.py --dry-run). The lite parts register no
#   account. Default full.
#   WL_CONSOLE_BIN: when $SPARE_STORE/<sha8>/bc_console exists it is exported as that file (over the env file and caller)
#   unless WL_CONSOLE_BIN_FORCE=1; the chosen console and its sha256 prefix go to stderr.
#   Env: SPARE_MODE, SPARE_STORE, SPARE_SRC_ROOT, SPARE_RUNS, FR_ENV_FILE (sourced: the WL_* settings of
#   the node; this script reads no credentials itself), FR_CANARY (/run/ups-guard.canary),
#   FR_TEMP_CMD (prints degrees C; tests), FR_SYSTEMD_RUN (default systemd-run; tests).
# END_SPARE_NODE_RUN
set -uo pipefail
s8="${1:-}"; [[ "$s8" =~ ^[0-9a-f]{8}$ ]] || { echo "usage: spare_node_run.sh <sha8>" >&2; exit 2; }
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
[ ! -e "$canary" ] || { echo "spare_node_run: power canary $canary present; not starting" >&2; exit 2; }
t="$(temp)"
if [ -n "$t" ] && [ "$t" -gt "$max_temp" ]; then echo "spare_node_run: package temperature ${t}C above ${max_temp}C; not starting" >&2; exit 2; fi
# one run at a time on the node: concurrent scenarios share one display, one matrix
# server and one account set; the second refuses instead of colliding mid-run
mkdir -p "$RUNS"
exec 9>"$RUNS/.run.lock"
flock -n 9 || { echo "spare_node_run: another run is active on the node ($RUNS/.run.lock held); not starting" >&2; exit 2; }
scn="$SRC_ROOT/wl-scn-src-$s8/tool/linux/wl_scenario.sh"
[ -f "$scn" ] && [ -d "$STORE/$s8" ] || { echo "spare_node_run: build or scenario sources of $s8 missing (push first)" >&2; exit 2; }
mkdir -p "$RUNS"
# the peer console the push shipped with this build (built from the same sha) serves the media steps; it wins over a
# WL_CONSOLE_BIN of the env file or caller, which is used only when none was shipped or WL_CONSOLE_BIN_FORCE=1
# (a fixed console from an old master kept console fixes away from the media steps)
if [ "${WL_CONSOLE_BIN_FORCE:-0}" != 1 ] && [ -x "$STORE/$s8/bc_console" ]; then export WL_CONSOLE_BIN="$STORE/$s8/bc_console"; fi
if [ -n "${WL_CONSOLE_BIN:-}" ]; then
  echo "spare_node_run: console $WL_CONSOLE_BIN sha256=$(sha256sum "$WL_CONSOLE_BIN" 2>/dev/null | cut -c1-12)" >&2
fi
export WL_BUNDLE="$STORE/$s8" WL_OUT="$RUNS" WL_EXPECT_BUILD="$s8"
log="$(mktemp)"; sampler=""
cleanup() { [ -z "$sampler" ] || kill "$sampler" 2>/dev/null; rm -f "$log"; }
trap cleanup EXIT
sampler_file="$RUNS/.sampler-$s8.tsv"; : > "$sampler_file"
( while :; do
    printf '%s\t%s\t%s\t%s\n' "$(date -u +%FT%TZ)" "$(cut -d' ' -f1 /proc/loadavg)" "$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)" "$(temp)" >> "$sampler_file"
    sleep "$sample"
  done ) 9>&- &
sampler=$!
scoped() { ${FR_SYSTEMD_RUN:-systemd-run} --scope --quiet -p MemoryMax=6G nice -n 19 bash "$@" 9>&- 2>&1 | tee -a "$log"; }
if [ "$mode" = lite ]; then
  # lite: the plain GUI scenario once (no WL_GATES, so no second app and no repeats), console check, showcase dry run
  lite="$(dirname "$scn")/wl_lite_checks.sh"
  [ -f "$lite" ] || { echo "spare_node_run: $lite missing (push first)" >&2; exit 2; }
  unset WL_GATES; WL_R_N=1
  # the console part signs in as the accounts the scenario of this run registers (the lite parts register none)
  export WL_RUN_ID="${WL_RUN_ID:-$(date +%H%M%S)}"
  part_ok() { grep -q "^LITE $1: OK" "$log" && echo ok || echo FAIL; }
  scoped "$scn"
  g="$(grep '^SCENARIO:' "$log" | tail -1)"; g="${g:-SCENARIO: none}"
  scoped "$lite" console
  c="$(part_ok console)"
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
last="$(grep '^SCENARIO:' "$log" | tail -1)"; last="${last:-SCENARIO: none}"
case "$last" in "SCENARIO: OK"*) printf '%s\n' "$s8" > "$STORE/GREEN" ;; esac
d="$(printf '%s' "$last" | sed -n 's/.*table=\(.*\)\/steps.tsv.*/\1/p')"
[ -z "$d" ] || [ ! -d "$d" ] || cp "$sampler_file" "$d/sampler.tsv"
rm -f "$sampler_file"
echo "GATE=${WL_GATES:-0} REPEAT=${WL_R_N:-20} SCENARIO=${last#SCENARIO: }"
case "$last" in "SCENARIO: OK"*) exit 0;; *) exit 1;; esac
