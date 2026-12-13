#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_K3
# purpose: K3 hub fixture - an isolated, offline local hubd in a fresh temp
#   directory. Seeds a throwaway hub through the hub CLI, exports the runner env
#   contract, writes the tree-k3.txt and hub-k3.tsv artefacts that
#   verify_kconfig.py compares pairwise (green on agreement, red on divergence),
#   and tears down only the directory it created.
# input: env BC_HUB_DIR (optional override; default is a fresh mktemp under
#   TMPDIR), BC_HUB_CONFIG (optional config file sourced before seeding),
#   HUB_STATE_CMD (command that emits hub state; default `hub task list --json`),
#   FIXTURE_PROJECT, FIXTURE_AGENT, SEED_TASK_TEXT, K3_KEEP=1 to keep the dir.
# output: artefacts tree-k3.txt (pipe-separated) and hub-k3.tsv (tab-separated)
#   inside BC_HUB_DIR; one verdict line on stdout; exit 0 on success.
# sideEffects: creates and removes a fresh temp hub directory (kept when
#   K3_KEEP=1); touches only that directory. No homeserver / bridge.
# END_FIXTURE_K3
set -euo pipefail

CONFIG="k3"
FIXTURE_PROJECT="${FIXTURE_PROJECT:-k3fixture}"
FIXTURE_AGENT="${FIXTURE_AGENT:-fixture}"
SEED_TASK_TEXT="${SEED_TASK_TEXT:-K3 baseline task}"

TMP_ROOT="${TMPDIR:-/tmp}"
HUB_DIR="${BC_HUB_DIR:-$(mktemp -d "${TMP_ROOT%/}/hubd-${CONFIG}.XXXXXX")}"
MARKER="${HUB_DIR}/.${CONFIG}-fixture-created"

# A test hub is always a fresh temp directory. Refuse anything outside the temp
# roots before any seed or teardown could touch a real hub base.
case "$HUB_DIR" in
  "$TMP_ROOT"/*|/tmp/*|/var/tmp/*) ;;
  *) echo "k3 fixture: refuse: hub dir outside temp roots: $HUB_DIR" >&2; exit 2 ;;
esac

mkdir -p "$HUB_DIR"
: > "$MARKER"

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

# START_FIXTURE_K3_SEED
mkdir -p "$HUB_DIR/queues"
hub init "$HUB_DIR" >/dev/null 2>&1
hub task add "$SEED_TASK_TEXT" -p "$FIXTURE_PROJECT" --by "$FIXTURE_AGENT" >/dev/null 2>&1
hub task add "k3 scenario 2: write task_card_status" -p "$FIXTURE_PROJECT" -i high --by "$FIXTURE_AGENT" >/dev/null 2>&1 || true
hub task add "k3 scenario 3: thread_details" -p "$FIXTURE_PROJECT" -i normal --by "$FIXTURE_AGENT" >/dev/null 2>&1 || true
hub task add "k3 scenario 4: reaction_decision" -p "$FIXTURE_PROJECT" -i high --by "$FIXTURE_AGENT" >/dev/null 2>&1 || true
# END_FIXTURE_K3_SEED

# START_FIXTURE_K3_ARTEFACTS
# artefacts: tree (pipe) and hub (tab), same fields so verify_kconfig compares pairwise
TREE="$HUB_DIR/tree-k3.txt"
HUB_TSV="$HUB_DIR/hub-k3.tsv"
: > "$TREE"; : > "$HUB_TSV"
hub task list --json >"${TMPDIR:-/tmp}/k3-tasks.json" 2>/dev/null || true
python3 - "$TREE" "$HUB_TSV" "${TMPDIR:-/tmp}/k3-tasks.json" <<'PY'
import json, sys
tree, hub, src = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    with open(src, encoding="utf-8") as fh:
        data = json.load(fh)
except (OSError, ValueError):
    data = {}
with open(tree, "w", encoding="utf-8") as tf, open(hub, "w", encoding="utf-8") as hf:
    for t in data.get("tasks", []):
        tid = t.get("id", "")
        text = t.get("text", "")
        project = t.get("project", "")
        status = t.get("status", "")
        tf.write("%s|%s|%s|%s\n" % (tid, text, project, status))
        hf.write("%s\t%s\t%s\t%s\n" % (tid, text, project, status))
PY
rm -f "${TMPDIR:-/tmp}/k3-tasks.json"
# END_FIXTURE_K3_ARTEFACTS

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  echo "k3 fixture ready: BC_HUB_CONFIG=$BC_HUB_CONFIG BC_HUB_DIR=$BC_HUB_DIR"
  echo "k3 state cmd: $HUB_STATE_CMD"
  echo "k3: artefacts $TREE and $HUB_TSV ($(wc -l < "$TREE") tasks)"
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
