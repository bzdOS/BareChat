#!/usr/bin/env bash
# K3 hub fixture: one isolated, offline local hubd in a fresh temp directory.
#
# K3 matrix: local hubd yes, Matrix server/bridge no, client offline. The fixture
# seeds a throwaway hub through the hub CLI, exports the runner env contract, and
# tears down only the directory it created. The hub directory is always a fresh
# temp root, so the CLI never points at a real human/shared hub base.
#
# Exported for the test runner:
#   BC_HUB_DIR      isolated hubd directory (a test hub, not a human ~/.hubd)
#   BC_HUB_CONFIG   k3
#   HUB_STATE_CMD   local hub CLI read of semantic hub state
#   BARECHAT_HS     unset for K3 (no homeserver / bridge)
# HUBD_DIR plus PROJECT_HUB_DIR/HUBD_TEAM_DIR/HUBD_QUEUE_DIR map the
# barechat-facing BC_HUB_DIR onto the hub CLI state resolution so every seed and
# read stays inside the isolated directory.
set -euo pipefail

CONFIG="k3"
FIXTURE_PROJECT="${FIXTURE_PROJECT:-k3fixture}"
FIXTURE_AGENT="${FIXTURE_AGENT:-fixture}"
SEED_TASK_TEXT="${SEED_TASK_TEXT:-K3 baseline task}"

TMP_ROOT="${TMPDIR:-/tmp}"
HUB_DIR="$(mktemp -d "${TMP_ROOT%/}/hubd-${CONFIG}.XXXXXX")"
MARKER="${HUB_DIR}/.${CONFIG}-fixture-created"
: > "$MARKER"

# A test hub is always a fresh temp directory. Refuse anything outside the temp
# roots before any seed or teardown could touch a real hub base.
case "$HUB_DIR" in
  "$TMP_ROOT"/*|/tmp/*|/var/tmp/*) ;;
  *) echo "k3 fixture: refuse: hub dir outside temp roots: $HUB_DIR" >&2; exit 2 ;;
esac

export BC_HUB_DIR="$HUB_DIR"
export HUBD_DIR="$HUB_DIR"
export PROJECT_HUB_DIR="$HUB_DIR"
export HUBD_TEAM_DIR="$HUB_DIR"
export HUBD_QUEUE_DIR="$HUB_DIR/queues"
export BC_HUB_CONFIG="$CONFIG"
export HUB_STATE_CMD="${HUB_STATE_CMD:-hub task list --json}"
unset BARECHAT_HS

k3_teardown() {
  trap - EXIT INT TERM
  local rc="${1:-$?}"
  if [ "${K3_KEEP:-0}" != "1" ] && [ -f "$MARKER" ]; then
    cd "$TMP_ROOT" 2>/dev/null || cd /tmp
    rm -rf -- "$HUB_DIR"
  fi
  unset BC_HUB_DIR HUBD_DIR PROJECT_HUB_DIR HUBD_TEAM_DIR HUBD_QUEUE_DIR \
        BC_HUB_CONFIG HUB_STATE_CMD BARECHAT_HS 2>/dev/null || true
  exit "$rc"
}
trap k3_teardown EXIT INT TERM

mkdir -p "$HUB_DIR/queues"
hub init "$HUB_DIR" >/dev/null 2>&1
hub task add "$SEED_TASK_TEXT" -p "$FIXTURE_PROJECT" --by "$FIXTURE_AGENT" >/dev/null 2>&1

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  echo "k3 fixture ready: BC_HUB_CONFIG=$BC_HUB_CONFIG BC_HUB_DIR=$BC_HUB_DIR"
  echo "k3 state cmd: $HUB_STATE_CMD"
  if state_out="$($HUB_STATE_CMD 2>&1)"; then
    printf '%s\n' "$state_out"
  else
    echo "k3 self-check: HUB_STATE_CMD failed" >&2
    exit 1
  fi
  if [ "${K3_KEEP:-0}" = "1" ]; then
    echo "k3 fixture kept (K3_KEEP=1): $HUB_DIR; remove it or call k3_teardown when done."
    trap - EXIT INT TERM
  fi
fi
