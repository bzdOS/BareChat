#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_SLOT_RUN
# purpose: One heavy command inside the shared build slot: claim, run at low
#   priority with a log, release in every outcome, stop Gradle daemons, print
#   one line.
# intent: The slot is one build tree; any live claim on it, the caller's own
#   included, means busy, so two calls of the same role never run together.
# context: See usage below. The busy-check deliberately omits --agent.
# END_SLOT_RUN
#
# Usage: scripts/slot_run.sh --as <role> --note <what> [--ttl <min>] [--wait <min>]
#                            [--log <file>] -- <command...>
# Env:   SLOT_PROJECT (default barechat), SLOT_AREA (default heavy-build-slot),
#        SLOT_POLL (seconds between busy-checks while waiting, default 20),
#        SLOT_TTL / SLOT_WAIT (defaults for --ttl / --wait: 120 / 0).
# Exit:  the command's code; 75 when the slot stayed busy (nothing was run);
#        2 usage error; 70 when the claim could not be taken.
set -u

PROJECT=${SLOT_PROJECT:-barechat}
AREA=${SLOT_AREA:-heavy-build-slot}
POLL=${SLOT_POLL:-20}
TTL=${SLOT_TTL:-120}
WAIT=${SLOT_WAIT:-0}
ROLE=""; NOTE=""; LOG=""

usage() { echo "usage: slot_run.sh --as <role> --note <what> [--ttl <min>] [--wait <min>] [--log <file>] -- <command...>" >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --as) ROLE=${2:-}; shift 2 || usage ;;
    --note) NOTE=${2:-}; shift 2 || usage ;;
    --ttl) TTL=${2:-}; shift 2 || usage ;;
    --wait) WAIT=${2:-}; shift 2 || usage ;;
    --log) LOG=${2:-}; shift 2 || usage ;;
    --) shift; break ;;
    *) usage ;;
  esac
done
[ -n "$ROLE" ] && [ $# -gt 0 ] || usage
case "$TTL$WAIT" in *[!0-9]*) usage ;; esac
[ -n "$NOTE" ] || NOTE="slot_run"
[ -n "$LOG" ] || LOG="${TMPDIR:-/tmp}/slot_run-$(date +%Y%m%d-%H%M%S)-$$.log"

LOCK=""; CHILD=""; STARTED=0; RC=0; DONE=0; T0=$SECONDS

# purpose: Decide whether the slot is free; free iff the first line of
#   `claim check` starts with "free — ".
# input: AREA, PROJECT (globals).
# output: rc 0 when free, 1 when busy; sets CHECK_OUT to the first line.
# sideEffects: runs `hub claim check`. No --agent is passed: with it the hub
#   leaves out the caller's own claim, and a second call of the same role
#   would start inside a running one. The project is passed explicitly
#   because a worktree does not resolve to a project on its own.
slot_state() {
  CHECK_OUT=$(hub claim check "$AREA" -p "$PROJECT" 2>&1 | head -n 1)
  case "$CHECK_OUT" in "free — "*) return 0 ;; *) return 1 ;; esac
}

# purpose: Print the one "busy: <holder> since <time>" line.
# input: CHECK_OUT (global) from slot_state.
# output: one line on stdout.
# sideEffects: none.
busy_line() {
  local who since
  who=$(printf '%s' "$CHECK_OUT" | sed -E 's/^[^—]*— ([^ ]+) .*/\1/')
  since=$(printf '%s' "$CHECK_OUT" | sed -nE 's/.* since ([0-9-]+ [0-9:]+).*/\1/p')
  echo "busy: ${who:-unknown} since ${since:-unknown}"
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
# input: globals CHILD, LOCK, STARTED, RC, DONE.
# output: the summary line when the command was started.
# sideEffects: kills the child, runs `hub release`.
finish() {
  [ "$DONE" = 1 ] && return
  DONE=1
  trap '' INT TERM
  if [ -n "$CHILD" ] && kill -0 "$CHILD" 2>/dev/null; then
    kill "$CHILD" 2>/dev/null; wait "$CHILD" 2>/dev/null
  fi
  if [ -n "$LOCK" ]; then hub release "$LOCK" >/dev/null 2>&1; LOCK=""; fi
  if [ "$STARTED" = 1 ]; then
    stop_gradle "${CMD[@]}"
    echo "slot_run: rc=$RC dur=$((SECONDS - T0))s log=$LOG last=\"$(last_line)\""
  fi
}
CMD=("$@")
trap 'finish' EXIT
trap 'RC=143; exit 143' TERM
trap 'RC=130; exit 130' INT

# 1. wait for / take the slot
deadline=$((SECONDS + WAIT * 60))
while ! slot_state; do
  if [ "$SECONDS" -ge "$deadline" ]; then busy_line; DONE=1; exit 75; fi
  sleep "$POLL"
done
CLAIM_OUT=$(hub claim "$PROJECT" "$AREA" -t "$TTL" --note "$ROLE: $NOTE" --agent "$ROLE" 2>&1)
LOCK=$(printf '%s\n' "$CLAIM_OUT" | sed -nE 's/^Lock: ([^ ]+).*/\1/p' | head -n 1)
if [ -z "$LOCK" ]; then echo "slot_run: could not take the claim"; DONE=1; exit 70; fi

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
