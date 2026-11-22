#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_SLOT_RUN
# purpose: One heavy command behind a memory gate: wait until enough memory and
#   swap are free, run at low priority with a log, stop Gradle daemons, print
#   one line.
# intent: Several heavy commands may run in parallel; what limits them is memory
#   (MemAvailable and free swap), not an exclusive slot. Priority stays nice 19
#   and ionice idle. The old hub claim is gone: nothing here takes or checks one.
# context: See usage below. --as, --note and --ttl are accepted and ignored so
#   existing callers keep working.
# END_SLOT_RUN
#
# Usage: scripts/slot_run.sh [--as <role>] [--note <what>] [--ttl <min>] [--wait <min>]
#                            [--min-mem-gb <n>] [--min-swap-gb <n>]
#                            [--log <file>] -- <command...>
# Env:   SLOT_MIN_MEM_GB (default 8)   do not start while MemAvailable is below it,
#        SLOT_MIN_SWAP_GB (default 30) do not start while free swap is below it,
#        SLOT_POLL (seconds between checks while waiting, default 20),
#        SLOT_MEMINFO (file read instead of /proc/meminfo, for tests),
#        SLOT_WAIT (default for --wait: 0).
# Exit:  the command's code; 75 when memory stayed short (nothing was run);
#        2 usage error.
set -u

POLL=${SLOT_POLL:-20}
WAIT=${SLOT_WAIT:-0}
MIN_MEM_GB=${SLOT_MIN_MEM_GB:-8}
MIN_SWAP_GB=${SLOT_MIN_SWAP_GB:-30}
MEMINFO=${SLOT_MEMINFO:-/proc/meminfo}
ROLE=""; NOTE=""; LOG=""; TTL=""

usage() { echo "usage: slot_run.sh [--wait <min>] [--min-mem-gb <n>] [--min-swap-gb <n>] [--log <file>] -- <command...>" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --as) ROLE=${2:-}; shift 2 || usage ;;
    --note) NOTE=${2:-}; shift 2 || usage ;;
    --ttl) TTL=${2:-}; shift 2 || usage ;;
    --wait) WAIT=${2:-}; shift 2 || usage ;;
    --min-mem-gb) MIN_MEM_GB=${2:-}; shift 2 || usage ;;
    --min-swap-gb) MIN_SWAP_GB=${2:-}; shift 2 || usage ;;
    --log) LOG=${2:-}; shift 2 || usage ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
[ $# -gt 0 ] || usage
case "$WAIT$MIN_MEM_GB$MIN_SWAP_GB" in *[!0-9]*) usage ;; esac
[ -n "$NOTE" ] || NOTE="slot_run"
[ -n "$LOG" ] || LOG="${TMPDIR:-/tmp}/slot_run-$(date +%Y%m%d-%H%M%S)-$$.log"

CHILD=""; STARTED=0; RC=0; DONE=0; T0=$SECONDS

# purpose: Decide whether memory allows starting a heavy command: MemAvailable
#   at least MIN_MEM_GB and free swap at least MIN_SWAP_GB.
# input: MEMINFO, MIN_MEM_GB, MIN_SWAP_GB (globals).
# output: rc 0 when both are enough, 1 otherwise; sets GATE_LINE to a one-line
#   statement of the readings.
# sideEffects: reads MEMINFO only.
mem_gate() {
  local avail_kb swap_kb
  avail_kb=$(awk '/^MemAvailable:/ {print $2; exit}' "$MEMINFO" 2>/dev/null)
  swap_kb=$(awk '/^SwapFree:/ {print $2; exit}' "$MEMINFO" 2>/dev/null)
  avail_kb=${avail_kb:-0}; swap_kb=${swap_kb:-0}
  GATE_LINE="low-memory: MemAvailable $((avail_kb / 1048576)) GB (min $MIN_MEM_GB), free swap $((swap_kb / 1048576)) GB (min $MIN_SWAP_GB)"
  [ "$avail_kb" -ge $((MIN_MEM_GB * 1048576)) ] && [ "$swap_kb" -ge $((MIN_SWAP_GB * 1048576)) ]
}

# purpose: Pick the summary text from the command log (flutter result line, else last non-empty line).
# input: LOG (global).
# output: up to 200 characters on stdout, no double quotes.
# sideEffects: none.
last_line() {
  local clean l
  clean=$(tr '\r' '\n' < "$LOG" | sed -E 's/\x1b\[[0-9;?]*[A-Za-z]//g')
  l=$(printf '%s\n' "$clean" | grep -E '\+[0-9]+( ~[0-9]+)?( -[0-9]+)?: ' | tail -n 1)
  [ -n "$l" ] || l=$(printf '%s\n' "$clean" | grep -E '[^[:space:]]' | tail -n 1)
  l=${l//\"/\'}
  printf '%s' "${l:0:200}"
}

# purpose: Stop Gradle daemons when the command or its log involved Gradle.
# input: the command words.
# output: none.
# sideEffects: runs gradle --stop variants.
stop_gradle() {
  local uses=0 a
  for a in "$@"; do case "$a" in *gradle*) uses=1 ;; esac; done
  [ "$uses" = 1 ] || { [ -r "$LOG" ] && grep -qi 'gradle daemon' "$LOG"; } || return 0
  case "$1" in
    *gradlew) "$1" --stop >/dev/null 2>&1 || true ;;
  esac
  if command -v gradle >/dev/null 2>&1; then gradle --stop >/dev/null 2>&1 || true; fi
  if [ -x ./gradlew ]; then ./gradlew --stop >/dev/null 2>&1 || true; fi
  return 0
}

# purpose: Exit handler: stop the child, release the claim, print the summary.
# input: globals CHILD, STARTED, RC, DONE.
# output: the summary line when the command was started.
# sideEffects: kills the child.
finish() {
  [ "$DONE" = 1 ] && return
  DONE=1
  trap '' INT TERM
  if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then
    kill "$CHILD" 2>/dev/null; wait "$CHILD" 2>/dev/null
  fi
  if [ "$STARTED" = 1 ]; then
    stop_gradle "${CMD[@]}"
    echo "slot_run: rc=$RC dur=$((SECONDS - T0))s log=$LOG last=\"$(last_line)\""
  fi
}
CMD=("$@")
trap 'finish' EXIT
trap 'RC=143; exit 143' TERM
trap 'RC=130; exit 130' INT

# 1. wait for memory
deadline=$((SECONDS + WAIT * 60))
while ! mem_gate; do
  if [ "$SECONDS" -ge "$deadline" ]; then echo "$GATE_LINE"; DONE=1; exit 75; fi
  sleep "$POLL"
done

# 2. run at low priority; in the background so a signal reaches the trap at once
PRIO=(nice -n 19)
command -v ionice >/dev/null 2>&1 && PRIO+=(ionice -c3)
: > "$LOG"
STARTED=1
"${PRIO[@]}" "${CMD[@]}" > "$LOG" 2>&1 &
CHILD=$!
wait "$CHILD"; RC=$?
CHILD=""
exit "$RC"
