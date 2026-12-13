#!/usr/bin/env bash
# K1 hub fixture skeleton: local hubd + Matrix server/bridge + client logged into stand.
# K1 matrix: local hubd yes, server/bridge yes, client logged in. The fixture seeds a
# throwaway hub through the hub CLI on 127.0.0.1 only, exports the runner env
# contract. Server/bridge form (BARECHAT_HS, bridge ports 1892/1982) comes from
# the stand; until it is provided, BARECHAT_HS stays unset and the
# scenario is not coded (skeleton only).
set -euo pipefail

CONFIG="k1"
FIXTURE_PROJECT="${FIXTURE_PROJECT:-k1fixture}"
FIXTURE_AGENT="${FIXTURE_AGENT:-fixture}"
SEED_TASK_TEXT="${SEED_TASK_TEXT:-K1 baseline task}"

TMP_ROOT="${TMPDIR:-/tmp}"
HUB_DIR="$(mktemp -d "${TMP_ROOT%/}/hubd-${CONFIG}.XXXXXX")"
MARKER="${HUB_DIR}/.${CONFIG}-fixture-created"
: > "$MARKER"

case "$HUB_DIR" in
  "$TMP_ROOT"/*|/tmp/*|/var/tmp/*) ;;
  *) echo "k1 fixture: refuse: hub dir outside temp roots: $HUB_DIR" >&2; exit 2 ;;
esac

export BC_HUB_DIR="$HUB_DIR"
export HUBD_DIR="$HUB_DIR"
export PROJECT_HUB_DIR="$HUB_DIR"
export HUBD_TEAM_DIR="$HUB_DIR"
export HUBD_QUEUE_DIR="$HUB_DIR/queues"
export BC_HUB_CONFIG="$CONFIG"
export HUB_STATE_CMD="${HUB_STATE_CMD:-hub task list --json}"
# Server form (BARECHAT_HS) intentionally unset in skeleton; provided later.
unset BARECHAT_HS

k1_teardown() {
  trap - EXIT INT TERM
  local rc="${1:-$?}"
  if [ "${K1_KEEP:-0}" != "1" ] && [ -f "$MARKER" ]; then
    cd "$TMP_ROOT" 2>/dev/null || cd /tmp
    rm -rf -- "$HUB_DIR"
  fi
  unset BC_HUB_DIR HUBD_DIR PROJECT_HUB_DIR HUBD_TEAM_DIR HUBD_QUEUE_DIR \
        BC_HUB_CONFIG HUB_STATE_CMD BARECHAT_HS 2>/dev/null || true
  exit "$rc"
}
trap k1_teardown EXIT INT TERM

mkdir -p "$HUB_DIR/queues"
hub init "$HUB_DIR" >/dev/null 2>&1
hub task add "$SEED_TASK_TEXT" -p "$FIXTURE_PROJECT" --by "$FIXTURE_AGENT" >/dev/null 2>&1

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  echo "k1 fixture ready: BC_HUB_CONFIG=$BC_HUB_CONFIG BC_HUB_DIR=$BC_HUB_DIR"
  echo "k1 state cmd: $HUB_STATE_CMD"
  if state_out="$($HUB_STATE_CMD 2>&1)"; then
    printf '%s\n' "$state_out"
  else
    echo "k1 self-check: HUB_STATE_CMD failed" >&2
    exit 1
  fi
  if [ "${K1_KEEP:-0}" = "1" ]; then
    echo "k1 fixture kept (K1_KEEP=1): $HUB_DIR; remove it or call k1_teardown when done."
    trap - EXIT INT TERM
  fi
fi
