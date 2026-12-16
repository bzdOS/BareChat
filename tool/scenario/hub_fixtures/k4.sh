#!/usr/bin/env bash
# K4 hub fixture skeleton: local hubd appears mid-run (offline -> connect).
# K4 matrix: local hubd yes -> connect mid-run, server appears mid-run, client
# offline -> connect. The fixture starts an isolated offline hubd (like K3) and
# exports a connect hook the runner calls mid-scenario to attach the server form.
# Server form (BARECHAT_HS) intentionally unset in skeleton; provided later.
set -euo pipefail

CONFIG="k4"
FIXTURE_PROJECT="${FIXTURE_PROJECT:-k4fixture}"
FIXTURE_AGENT="${FIXTURE_AGENT:-fixture}"
SEED_TASK_TEXT="${SEED_TASK_TEXT:-K4 baseline task}"

TMP_ROOT="${TMPDIR:-/tmp}"
HUB_DIR="$(mktemp -d "${TMP_ROOT%/}/hubd-${CONFIG}.XXXXXX")"
MARKER="${HUB_DIR}/.${CONFIG}-fixture-created"
: > "$MARKER"

case "$HUB_DIR" in
  "$TMP_ROOT"/*|/tmp/*|/var/tmp/*) ;;
  *) echo "k4 fixture: refuse: hub dir outside temp roots: $HUB_DIR" >&2; exit 2 ;;
esac

export BC_HUB_DIR="$HUB_DIR"
export HUBD_DIR="$HUB_DIR"
export PROJECT_HUB_DIR="$HUB_DIR"
export HUBD_TEAM_DIR="$HUB_DIR"
export HUBD_QUEUE_DIR="$HUB_DIR/queues"
export BC_HUB_CONFIG="$CONFIG"
export HUB_STATE_CMD="${HUB_STATE_CMD:-hub task list --json}"
unset BARECHAT_HS

# Connect hook: runner calls this mid-scenario to attach server form.
k4_connect() {
  if [ -n "${BARECHAT_HS:-}" ]; then
    export BC_HUB_CONFIG="k4"
    echo "k4 connect: BARECHAT_HS=$BARECHAT_HS"
  else
    echo "k4 connect: BARECHAT_HS unset (skeleton); no-op"
  fi
}
export -f k4_connect

k4_teardown() {
  trap - EXIT INT TERM
  local rc="${1:-$?}"
  if [ "${K4_KEEP:-0}" != "1" ] && [ -f "$MARKER" ]; then
    cd "$TMP_ROOT" 2>/dev/null || cd /tmp
    rm -rf -- "$HUB_DIR"
  fi
  unset BC_HUB_DIR HUBD_DIR PROJECT_HUB_DIR HUBD_TEAM_DIR HUBD_QUEUE_DIR \
        BC_HUB_CONFIG HUB_STATE_CMD BARECHAT_HS 2>/dev/null || true
  exit "$rc"
}
trap k4_teardown EXIT INT TERM

mkdir -p "$HUB_DIR/queues"
hub init "$HUB_DIR" >/dev/null 2>&1
hub task add "$SEED_TASK_TEXT" -p "$FIXTURE_PROJECT" --by "$FIXTURE_AGENT" >/dev/null 2>&1

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  echo "k4 fixture ready: BC_HUB_CONFIG=$BC_HUB_CONFIG BC_HUB_DIR=$BC_HUB_DIR"
  echo "k4 state cmd: $HUB_STATE_CMD"
  if state_out="$($HUB_STATE_CMD 2>&1)"; then
    printf '%s\n' "$state_out"
  else
    echo "k4 self-check: HUB_STATE_CMD failed" >&2
    exit 1
  fi
  if [ "${K4_KEEP:-0}" = "1" ]; then
    echo "k4 fixture kept (K4_KEEP=1): $HUB_DIR; remove it or call k4_teardown when done."
    trap - EXIT INT TERM
  fi
fi
