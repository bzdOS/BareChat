#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_K3
# purpose: K3 hub fixture - an isolated, offline local hub in a fresh temp directory
#   (K3: local hubd, no Matrix server, no hs/token). Seeds the hub's own registries
#   through the hub CLI (a project card, a role queue, tasks in that project for that
#   role, a thread note), runs the hub scenarios of the K matrix through the runner's
#   console driver - the CLIENT (bc_console + core) reads the catalog and tree-k3.txt is
#   written from what it read - then exports hub-k3.tsv from the store and compares the
#   two with verify_kconfig.py.
#   Tears down only the directory it created.
# input: env BC_HUB_DIR (optional override; default is a fresh mktemp under TMPDIR),
#   BC_HUB_CONFIG, HUB_STATE_CMD (command printing the hub state rows; default
#   hub_state_export.py over the fixture's store), BC_CONSOLE_BIN (bc_console binary;
#   default: the in-tree debug/release build), FIXTURE_PROJECT, FIXTURE_AGENT,
#   SEED_TASK_TEXT, K3_KEEP=1 to keep the dir, K3_MUTATE_AFTER_VIEW=1 to prove the
#   verdict is red when the catalog changes after the client observed it.
# output: artefacts tree-k3.txt (client view, pipe-separated) and hub-k3.tsv (store,
#   tab-separated) inside BC_HUB_DIR; the runner's step lines and the verdict.
# sideEffects: creates and removes a fresh temp hub directory (kept when K3_KEEP=1);
#   touches only that directory. No homeserver, no bridge.
# END_FIXTURE_K3
set -euo pipefail

CONFIG="k3"
FIXTURE_PROJECT="${FIXTURE_PROJECT:-k3fixture}"
FIXTURE_AGENT="${FIXTURE_AGENT:-fixture-role}"
SEED_TASK_TEXT="${SEED_TASK_TEXT:-K3 baseline task}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SCENARIO_DIR="$ROOT/tool/scenario"
# The hub scenarios of the K1-K4 matrix, generated from schema/barechat.xml. The
# configuration is chosen by --config, never by a file: every scenario runs on K3.
SCENARIO_TSVS=(
  "$SCENARIO_DIR/generated/hub_rooms_identity.hub.g.tsv"
  "$SCENARIO_DIR/generated/task_card_status.hub.g.tsv"
  "$SCENARIO_DIR/generated/thread_details.hub.g.tsv"
  "$SCENARIO_DIR/generated/reaction_decision.hub.g.tsv"
  "$SCENARIO_DIR/generated/role_reply.hub.g.tsv"
  "$SCENARIO_DIR/generated/agent_task_visible.hub.g.tsv"
  "$SCENARIO_DIR/generated/hub_silent_setup.hub.g.tsv"
  "$SCENARIO_DIR/generated/sync_status.hub.g.tsv"
)
for tsv in "${SCENARIO_TSVS[@]}"; do
  if [ ! -f "$tsv" ]; then
    echo "k3 fixture: missing generated scenario $tsv (run scripts/gen_schema.py)" >&2
    exit 2
  fi
done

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
export HUBD_TEAM_DIR="$HUB_DIR"   # queue root follows it (HUBD_QUEUE_DIR is the legacy name)
export HUBD_QUEUE_DIR="$HUB_DIR/queues"
export BC_HUB_CONFIG="$CONFIG"
unset BARECHAT_HS

k3_teardown() {
  trap - EXIT INT TERM
  local rc="${1:-$?}"
  if [ "${K3_KEEP:-0}" != "1" ] && [ -f "$MARKER" ]; then
    cd "$TMP_ROOT" 2>/dev/null || cd /tmp
    rm -rf -- "$HUB_DIR"
  fi
  unset BC_HUB_DIR HUBD_DIR PROJECT_HUB_DIR HUBD_TEAM_DIR HUBD_QUEUE_DIR \
        BC_HUB_CONFIG HUB_STATE_CMD BARECHAT_HS BC_CONSOLE_BIN 2>/dev/null || true
  exit "$rc"
}
trap k3_teardown EXIT INT TERM

# START_FIXTURE_K3_SEED
mkdir -p "$HUB_DIR/queues"
hub init "$HUB_DIR" >/dev/null 2>&1
# The catalog's registries, not only tasks: a project card (projects/) and a role
# queue (queues/). The task is in that project and assigned to that role, so the
# store export and the client view can agree - and an entry only one of them
# knows (the K3_MUTATE_AFTER_VIEW step below) is a real divergence.
hub card "$FIXTURE_PROJECT" -m "K3 fixture project" >/dev/null 2>&1
hub queue send "$FIXTURE_AGENT" "K3 fixture role queue" --from "$FIXTURE_PROJECT" \
  --new-reader >/dev/null 2>&1
hub task add "$SEED_TASK_TEXT" -p "$FIXTURE_PROJECT" --assignee "$FIXTURE_AGENT" \
  --by "$FIXTURE_AGENT" >/dev/null 2>&1
# The decision card (reaction_decision) and a thread note on the baseline card
# (thread_details): both through the hub CLI, so the client and the store read
# what the hub itself recorded.
hub task add "K3 decision task" -p "$FIXTURE_PROJECT" --assignee "$FIXTURE_AGENT" \
  --by "$FIXTURE_AGENT" >/dev/null 2>&1
BASELINE_ID="$(python3 - "$HUB_DIR/tasks.json" "$SEED_TASK_TEXT" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    tasks = json.load(fh).get("tasks", [])
print(next((t["id"] for t in tasks if t.get("text") == sys.argv[2]), ""))
PY
)"
hub report -p "$FIXTURE_PROJECT" --agent "$FIXTURE_AGENT" -k note \
  -m "seed-note for task #$BASELINE_ID" >/dev/null 2>&1
# END_FIXTURE_K3_SEED

# START_FIXTURE_K3_ARTEFACTS
TREE="$HUB_DIR/tree-${CONFIG}.txt"
HUB_TSV="$HUB_DIR/hub-${CONFIG}.tsv"

CONSOLE_BIN="${BC_CONSOLE_BIN:-}"
if [ -z "$CONSOLE_BIN" ]; then
  for candidate in "$ROOT/native/barechat_core/target/debug/bc_console" \
                   "$ROOT/native/barechat_core/target/release/bc_console"; do
    if [ -x "$candidate" ]; then CONSOLE_BIN="$candidate"; break; fi
  done
fi
if [ -z "$CONSOLE_BIN" ] || [ ! -x "$CONSOLE_BIN" ]; then
  echo "k3 fixture: no bc_console binary (build it or set BC_CONSOLE_BIN)" >&2
  exit 2
fi
export BC_CONSOLE_BIN="$CONSOLE_BIN"

# The client runs the scenarios: tree-k3.txt is written from the rows bc_console read
# (hub-view over BC_HUB_DIR), never from the store. The hub-side writes of the write
# scenarios (2/4/5) go through the hub CLI of THIS fixture directory.
python3 "$SCENARIO_DIR/headless_runner.py" --driver console --config "$CONFIG" "${SCENARIO_TSVS[@]}"

# A catalog change AFTER the client's observation: the store export sees it, the
# tree does not, so the verdict must be red (this is the independence proof).
if [ "${K3_MUTATE_AFTER_VIEW:-0}" = "1" ]; then
  hub task add "K3 late task" -p late-project --assignee late-role --by late-role \
    >/dev/null 2>&1 || true
fi

# The store side, exported independently of the client view. HUB_STATE_CMD is the
# fixture env contract (a command string); the default reads the store directly.
if [ -n "${HUB_STATE_CMD:-}" ]; then
  bash -c "$HUB_STATE_CMD" > "$HUB_TSV"
else
  HUB_STATE_CMD="python3 $SCENARIO_DIR/hub_state_export.py $HUB_DIR"
  python3 "$SCENARIO_DIR/hub_state_export.py" "$HUB_DIR" > "$HUB_TSV"
fi

verdict=0
python3 "$SCENARIO_DIR/verify_kconfig.py" "$CONFIG" || verdict=$?
# END_FIXTURE_K3_ARTEFACTS

if [ "${K3_MUTATE_AFTER_VIEW:-0}" = "1" ]; then
  if [ "$verdict" -eq 0 ]; then
    echo "k3 negative: verify stayed green after the catalog changed - the producers are not independent" >&2
    exit 1
  fi
  echo "k3 negative: verify red as expected (rc=$verdict)"
  exit 0
fi

if [ "$verdict" -ne 0 ]; then
  echo "k3: artefacts $TREE and $HUB_TSV disagree (rc=$verdict)" >&2
  exit "$verdict"
fi
echo "k3: green - $TREE (client view) and $HUB_TSV (store) agree"
if [ "${K3_KEEP:-0}" = "1" ]; then
  echo "k3 fixture kept (K3_KEEP=1): $HUB_DIR"
fi
