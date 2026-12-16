#!/usr/bin/env bash
# K2 hub fixture skeleton: no local hubd (catalog not created), server/bridge yes,
# client logged in. The fixture exports the runner env contract with no local hub
# directory; BC_HUB_DIR is unset and HUB_STATE_CMD reads through the bridge.
set -euo pipefail

CONFIG="k2"
FIXTURE_PROJECT="${FIXTURE_PROJECT:-k2fixture}"
FIXTURE_AGENT="${FIXTURE_AGENT:-fixture}"
SEED_TASK_TEXT="${SEED_TASK_TEXT:-K2 baseline task}"

TMP_ROOT="${TMPDIR:-/tmp}"
# K2 has no local hubd catalog; keep a marker dir only for teardown parity.
HUB_DIR="$(mktemp -d "${TMP_ROOT%/}/hubd-${CONFIG}.XXXXXX")"
MARKER="${HUB_DIR}/.${CONFIG}-fixture-created"
: > "$MARKER"

case "$HUB_DIR" in
  "$TMP_ROOT"/*|/tmp/*|/var/tmp/*) ;;
  *) echo "k2 fixture: refuse: hub dir outside temp roots: $HUB_DIR" >&2; exit 2 ;;
esac

# K2: no local hubd; do not export BC_HUB_DIR/HUBD_*.
export BC_HUB_CONFIG="$CONFIG"
export HUB_STATE_CMD="${HUB_STATE_CMD:-hub task list --json}"
# Server form (BARECHAT_HS) intentionally unset in skeleton; provided later.
unset BARECHAT_HS BC_HUB_DIR HUBD_DIR PROJECT_HUB_DIR HUBD_TEAM_DIR HUBD_QUEUE_DIR

k2_teardown() {
  trap - EXIT INT TERM
  local rc="${1:-$?}"
  if [ "${K2_KEEP:-0}" != "1" ] && [ -f "$MARKER" ]; then
    cd "$TMP_ROOT" 2>/dev/null || cd /tmp
    rm -rf -- "$HUB_DIR"
  fi
  unset BC_HUB_DIR HUBD_DIR PROJECT_HUB_DIR HUBD_TEAM_DIR HUBD_QUEUE_DIR \
        BC_HUB_CONFIG HUB_STATE_CMD BARECHAT_HS 2>/dev/null || true
  exit "$rc"
}
trap k2_teardown EXIT INT TERM

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  echo "k2 fixture ready: BC_HUB_CONFIG=$BC_HUB_CONFIG (no local hubd)"
  echo "k2 state cmd: $HUB_STATE_CMD"
  if [ -n "${BARECHAT_HS:-}" ]; then
    if state_out="$($HUB_STATE_CMD 2>&1)"; then
      printf '%s\n' "$state_out"
    else
      echo "k2 self-check: HUB_STATE_CMD failed" >&2
      exit 1
    fi
  else
    echo "k2 self-check: BARECHAT_HS unset (skeleton); skip state read"
  fi
  if [ "${K2_KEEP:-0}" = "1" ]; then
    echo "k2 fixture kept (K2_KEEP=1): $HUB_DIR; remove it or call k2_teardown when done."
    trap - EXIT INT TERM
  fi
fi
