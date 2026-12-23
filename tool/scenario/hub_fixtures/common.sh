#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_COMMON
# purpose: the shared body of the K1-K4 hub fixtures. One scenario set runs on
#   every configuration: a thin k<N>.sh declares only the topology of its hub
#   (where the catalog lives, whether a sync face exists) and calls
#   hub_fixture_main (K2, whose hub has two sides, composes the same steps
#   itself); the seed, the runner call, the store export and the
#   pairwise verdict live here once. The seed is written under one node name and
#   the client writes under another, the same two in every K: task ids carry the
#   writer's name and the K verdict compares them. The client (bc_console + core) writes
#   tree-<K>.txt from what it read; HUB_STATE_CMD exports hub-<K>.tsv from the
#   store with its own parsers; verify_kconfig.py compares the two and the
#   K1-K4 matrix (the sync face, the N/A scenarios) is applied by the verdict,
#   never by a scenario.
# input: sourced by a fixture after it sets HUB_FIXTURE_CONFIG (k1-k4) and,
#   optionally, HUB_FIXTURE_SYNC ("synced" when the topology has a bridge). Env
#   contract: BC_HUB_DIR (optional override; default is a fresh mktemp under
#   TMPDIR), BC_HUB_CONFIG, HUB_STATE_CMD, BC_CONSOLE_BIN, FIXTURE_PROJECT,
#   FIXTURE_AGENT, SEED_TASK_TEXT, <K>_KEEP=1 to keep the dir,
#   <K>_MUTATE_AFTER_VIEW=1 to prove the verdict is red when the catalog
#   changes after the client observed it, <K>_CORRUPT_AFTER_VIEW=1 to prove the
#   verdict is red and names the divergence when one hub artefact line is edited,
#   <K>_SKIP_SYNC=1 (a topology with an exchange) to prove the verdict is red
#   when the client's writes never leave it.
# output: artefacts tree-<K>.txt (client view, pipe-separated) and hub-<K>.tsv
#   (store, tab-separated) inside the fixture's hub dir; the runner's step lines
#   and the verdict.
# sideEffects: creates and removes a fresh temp hub directory (kept when
#   <K>_KEEP=1); touches only that directory. No homeserver, no bridge.
# END_FIXTURE_COMMON

HUB_FIXTURE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
HUB_FIXTURE_SCENARIO_DIR="${HUB_FIXTURE_SCENARIO_DIR:-$HUB_FIXTURE_ROOT/tool/scenario}"
HUB_FIXTURE_CONFIG="${HUB_FIXTURE_CONFIG:-}"
# The node the seed is written by, and the device the client writes as (the name
# form a fleet node's device inbox accepts).
HUB_FIXTURE_SEED_NODE="bc-fixture"
HUB_FIXTURE_CLIENT_NODE="bc-kfixture"

# START_FIXTURE_COMMON_VALUES
# contract:
#   input: the id of a generated hub scenario table and a step id.
#   output: the step's value column, or empty when the table or the step is
#     absent. The seed takes its names from the schema-generated tables - the
#     fixture must record exactly what the scenario set looks for - so the
#     literals live in schema/barechat.xml only, never copied into the fixture
#     (owner law 18.11/21.11: repeated data is generated from one schema).
fixture_step_value() {
  local table="$HUB_FIXTURE_SCENARIO_DIR/generated/$1.hub.g.tsv" step="$2"
  [ -f "$table" ] || return 0
  awk -F'\t' -v s="$step" '$1 == s { print $7; exit }' "$table"
}
# END_FIXTURE_COMMON_VALUES

# The seed values of the common scenario set, with the documented env overrides.
hub_fixture_values() {
  HUB_FIXTURE_PROJECT="${FIXTURE_PROJECT:-$(fixture_step_value agent_task_visible pick-project)}"
  HUB_FIXTURE_AGENT="${FIXTURE_AGENT:-$(fixture_step_value role_reply pick-role)}"
  HUB_FIXTURE_QUEUE_TEXT="${FIXTURE_QUEUE_TEXT:-$(fixture_step_value role_reply_read expect-seeded-queue)}"
  HUB_FIXTURE_TASK_TEXT="${SEED_TASK_TEXT:-$(fixture_step_value task_card_status open-card)}"
  HUB_FIXTURE_DECISION_TEXT="$(fixture_step_value reaction_decision open-card)"
  HUB_FIXTURE_NOTE_PREFIX="$(fixture_step_value thread_details expect-thread-line)"
}

# START_FIXTURE_COMMON_ENV
# contract:
#   input: HUB_FIXTURE_CONFIG already set by the sourcing fixture.
#   output: HUB_FIXTURE_DIR (the fresh temp hub), the hub env contract exported,
#     and an EXIT trap that removes ONLY that directory.
# sideEffects: creates the directory and its marker; refuses a dir outside the
#   temp roots before any seed or teardown could touch a real hub base.
hub_fixture_setup() {
  if [ -z "$HUB_FIXTURE_CONFIG" ]; then
    echo "hub fixture: HUB_FIXTURE_CONFIG is not set" >&2
    exit 2
  fi
  local tmp_root="${TMPDIR:-/tmp}"
  HUB_FIXTURE_DIR="${BC_HUB_DIR:-$(mktemp -d "${tmp_root%/}/hubd-${HUB_FIXTURE_CONFIG}.XXXXXX")}"
  HUB_FIXTURE_MARKER="${HUB_FIXTURE_DIR}/.${HUB_FIXTURE_CONFIG}-fixture-created"
  case "$HUB_FIXTURE_DIR" in
    "$tmp_root"/*|/tmp/*|/var/tmp/*) ;;
    *) echo "${HUB_FIXTURE_CONFIG} fixture: refuse: hub dir outside temp roots: $HUB_FIXTURE_DIR" >&2; exit 2 ;;
  esac
  mkdir -p "$HUB_FIXTURE_DIR"
  : > "$HUB_FIXTURE_MARKER"
  printf '%s' "$HUB_FIXTURE_SEED_NODE" > "$HUB_FIXTURE_DIR.node"
  # The hub the store artefact is exported from; a topology with two sides
  # names the far one.
  HUB_FIXTURE_STORE_DIR="$HUB_FIXTURE_DIR"

  export BC_HUB_DIR="$HUB_FIXTURE_DIR"
  export BC_HUB_CONFIG="$HUB_FIXTURE_CONFIG"
  # The tree artefact's folder.
  export BC_TREE_OUT_DIR="${BC_TREE_OUT_DIR:-$HUB_FIXTURE_DIR}"
  unset BARECHAT_HS
  if [ "${HUB_FIXTURE_SYNC:-}" = "synced" ]; then
    # The topology has a bridge/server: the sync face of the hub is "synced" (the
    # matrix expects it for K1). The marker is the hub's own sync field, read by
    # the client and by the store export alike.
    printf 'synced\n' > "$HUB_FIXTURE_DIR/.sync-status"
  fi
  trap hub_fixture_teardown EXIT INT TERM
}
# END_FIXTURE_COMMON_ENV

hub_fixture_keep() {  # 0 when the caller asked to keep this config's dir
  local name="${HUB_FIXTURE_CONFIG^^}_KEEP"
  [ "${!name:-0}" = "1" ]
}

# START_FIXTURE_CONSOLE_BIN
# contract:
#   input: BC_CONSOLE_BIN (optional), the build's target dir (CARGO_TARGET_DIR)
#     and this tree's cargo target dirs.
#   output: the path of an executable bc_console on stdout, or nothing (exit 1).
#     The build's own target dir comes first: when the fleet sets
#     CARGO_TARGET_DIR, cargo puts the binary there, not under the tree.
# sideEffects: reads the filesystem only.
hub_fixture_console_bin() {
  if [ -n "${BC_CONSOLE_BIN:-}" ] && [ -x "$BC_CONSOLE_BIN" ]; then
    printf '%s\n' "$BC_CONSOLE_BIN"; return 0
  fi
  local candidate
  for candidate in "${CARGO_TARGET_DIR:+$CARGO_TARGET_DIR/release/bc_console}" \
                   "${CARGO_TARGET_DIR:+$CARGO_TARGET_DIR/debug/bc_console}" \
                   "$HUB_FIXTURE_ROOT/native/barechat_core/target/debug/bc_console" \
                   "$HUB_FIXTURE_ROOT/native/barechat_core/target/release/bc_console"; do
    [ -n "$candidate" ] || continue
    if [ -x "$candidate" ]; then printf '%s\n' "$candidate"; return 0; fi
  done
  return 1
}
# END_FIXTURE_CONSOLE_BIN

hub_fixture_mutate() {  # 0 when the caller asked for the post-view mutation
  local name="${HUB_FIXTURE_CONFIG^^}_MUTATE_AFTER_VIEW"
  [ "${!name:-0}" = "1" ]
}

hub_fixture_corrupt() {  # 0 when the caller asked for the edited-line negative
  local name="${HUB_FIXTURE_CONFIG^^}_CORRUPT_AFTER_VIEW"
  [ "${!name:-0}" = "1" ]
}

hub_fixture_skip_sync() {  # 0 when the caller asked for the never-synced negative
  local name="${HUB_FIXTURE_CONFIG^^}_SKIP_SYNC"
  [ "${!name:-0}" = "1" ]
}

# What happens between the client's scenarios and the store export: nothing,
# unless the topology has a far side to sync with (it redefines this).
hub_fixture_exchange() { :; }

# START_FIXTURE_COMMON_TEARDOWN
# contract:
#   input: the rc of the fixture run, captured before the trap is disarmed.
#   output: none; removes HUB_FIXTURE_DIR only when it carries this fixture's
#     marker and <K>_KEEP is not 1, then exits with the given rc.
# sideEffects: removes ONLY the directory this fixture created.
hub_fixture_teardown() {
  local rc="${1:-$?}"
  trap - EXIT INT TERM
  if ! hub_fixture_keep && [ -f "${HUB_FIXTURE_MARKER:-}" ]; then
    cd "${TMPDIR:-/tmp}" 2>/dev/null || cd /tmp
    rm -rf -- "$HUB_FIXTURE_DIR"
    rm -f -- "$HUB_FIXTURE_DIR.node"  # the node name the core keeps beside the hub
  fi
  unset BC_HUB_DIR BC_TREE_OUT_DIR \
        BC_HUB_CONFIG HUB_STATE_CMD BARECHAT_HS BC_CONSOLE_BIN 2>/dev/null || true
  exit "$rc"
}
# END_FIXTURE_COMMON_TEARDOWN

# START_FIXTURE_COMMON_SEED
# contract:
#   input: the hub env contract of hub_fixture_setup and BC_CONSOLE_BIN.
#   output: the fixture hub seeded by the core the app runs (bc_console hub-local):
#     a project with two tasks for one role, one board decision and a thread note
#     on the baseline task. The role queue has no hub action, so its file is
#     written here in the hub's usual format.
# sideEffects: writes only inside HUB_FIXTURE_DIR (and the node name beside it).
hub_fixture_call() {  # <tool> <key> <value>... -> the console's answer line
  local tool="$1"
  shift
  "$BC_CONSOLE_BIN" hub-local call "$tool" "$(python3 -c \
    'import json, sys; print(json.dumps(dict(zip(sys.argv[1::2], sys.argv[2::2]))))' "$@")"
}

hub_fixture_seed() {
  local name
  for name in HUB_FIXTURE_PROJECT HUB_FIXTURE_AGENT HUB_FIXTURE_QUEUE_TEXT HUB_FIXTURE_TASK_TEXT \
              HUB_FIXTURE_DECISION_TEXT HUB_FIXTURE_NOTE_PREFIX; do
    if [ -z "${!name:-}" ]; then
      echo "${HUB_FIXTURE_CONFIG} fixture: $name is empty - the generated scenario tables are the seed contract" >&2
      exit 2
    fi
  done
  local added baseline_id
  added="$(hub_fixture_call task_add title "$HUB_FIXTURE_TASK_TEXT" \
    project "$HUB_FIXTURE_PROJECT" assignee "$HUB_FIXTURE_AGENT")"
  baseline_id="$(printf '%s' "$added" | python3 -c 'import json, sys; print(json.load(sys.stdin)["result"]["id"])')"
  hub_fixture_call task_add title "$HUB_FIXTURE_DECISION_TEXT" \
    project "$HUB_FIXTURE_PROJECT" assignee "$HUB_FIXTURE_AGENT" >/dev/null
  hub_fixture_call report project "$HUB_FIXTURE_PROJECT" agent "$HUB_FIXTURE_AGENT" \
    kind decision text "approved: hub fixture decision" >/dev/null
  hub_fixture_call report project "$HUB_FIXTURE_PROJECT" agent "$HUB_FIXTURE_AGENT" \
    kind note text "$HUB_FIXTURE_NOTE_PREFIX for task #$baseline_id" >/dev/null
  mkdir -p "$BC_HUB_DIR/queues"
  printf '## %s from %s\n%s\n' "$(date -u '+%Y-%m-%d %H:%M')" "$HUB_FIXTURE_PROJECT" "$HUB_FIXTURE_QUEUE_TEXT" \
    >> "$BC_HUB_DIR/queues/$HUB_FIXTURE_AGENT.fixture.queue.md"
}
# END_FIXTURE_COMMON_SEED

# START_FIXTURE_COMMON_CORRUPT
# contract:
#   input: the tree artefact, the hub artefact and the config of one fixture run.
#   output: nothing when <K>_CORRUPT_AFTER_VIEW is not 1; otherwise one line of
#     hub-<K>.tsv is edited into hub-<K>.corrupt.tsv and the verdict on
#     (tree, corrupt hub) must be red AND name the divergence - a green or an
#     unnamed red exits 1, because both are the same defect: no honest negative.
# sideEffects: writes hub-<K>.corrupt.tsv inside the fixture dir only.
hub_fixture_corrupt_check() {
  hub_fixture_corrupt || return 0
  local tree="$1" hub_tsv="$2"
  local corrupt_tsv="${hub_tsv%.tsv}.corrupt.tsv"
  python3 - "$hub_tsv" "$corrupt_tsv" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
with open(src, encoding="utf-8") as fh:
    lines = fh.read().splitlines()
if not lines:
    sys.exit("corrupt negative: the hub artefact is empty")
key, _, value = lines[0].partition("\t")
lines[0] = "%s\t%s-edited" % (key, value)
with open(dst, "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
print("edited line 1: %s" % lines[0])
PY
  local rc=0 out
  out="$(python3 "$HUB_FIXTURE_SCENARIO_DIR/verify_kconfig.py" "$tree" "$corrupt_tsv")" || rc=$?
  printf '%s\n' "$out"
  if [ "$rc" -eq 0 ] || ! printf '%s' "$out" | grep -q 'divergence'; then
    echo "${HUB_FIXTURE_CONFIG} negative: one edited hub line did not turn the verdict red with a named divergence (rc=$rc)" >&2
    exit 1
  fi
  echo "${HUB_FIXTURE_CONFIG} negative: verify red as expected on one edited hub line (rc=$rc)"
}
# END_FIXTURE_COMMON_CORRUPT

# START_FIXTURE_COMMON_SCENARIOS
# contract:
#   input: none; the generated hub tables under tool/scenario/generated.
#   output: every *.hub.g.tsv path, sorted as the shell glob returns them, one
#     per line. The set is the schema's, never a hand list: a scenario added to
#     schema/barechat.xml and generated enters every K fixture on its own, and a
#     table deleted from the schema leaves it - the same set in every K is the
#     design's invariant (design-k1k4-1981.md §0), so a copy of the list here
#     would be a second source that drifts.
# sideEffects: reads the generated directory only.
hub_fixture_scenarios() {
  local tsv
  for tsv in "$HUB_FIXTURE_SCENARIO_DIR"/generated/*.hub.g.tsv; do
    [ -f "$tsv" ] && printf '%s\n' "$tsv"
  done
}
# END_FIXTURE_COMMON_SCENARIOS

# START_FIXTURE_COMMON_CONSOLE
# contract:
#   input: see hub_fixture_console_bin.
#   output: BC_CONSOLE_BIN exported; exit 2 when there is no console binary.
# sideEffects: none.
hub_fixture_require_console() {
  local console_bin="${BC_CONSOLE_BIN:-}"
  if [ -z "$console_bin" ]; then
    console_bin="$(hub_fixture_console_bin)" || console_bin=""
  fi
  if [ -z "$console_bin" ] || [ ! -x "$console_bin" ]; then
    echo "${HUB_FIXTURE_CONFIG} fixture: no bc_console binary (build it or set BC_CONSOLE_BIN)" >&2
    exit 2
  fi
  export BC_CONSOLE_BIN="$console_bin"
}
# END_FIXTURE_COMMON_CONSOLE

# START_FIXTURE_COMMON_RUN
# contract:
#   input: a seeded fixture and the generated hub scenario tables of
#     hub_fixture_scenarios plus a bc_console binary.
#   output: tree-<K>.txt written by the runner from the client's rows,
#     hub-<K>.tsv written by HUB_STATE_CMD (default hub_state_export.py) from
#     the store, and the verify_kconfig verdict; exit 0 only when they agree.
# sideEffects: writes the two artefacts inside HUB_FIXTURE_DIR.
hub_fixture_run() {
  local config="$HUB_FIXTURE_CONFIG"
  local scenario_tsvs=()
  local tsv
  while IFS= read -r tsv; do
    scenario_tsvs+=("$tsv")
  done < <(hub_fixture_scenarios)
  if [ "${#scenario_tsvs[@]}" -eq 0 ]; then
    echo "${config} fixture: no generated hub scenario in $HUB_FIXTURE_SCENARIO_DIR/generated (run scripts/gen_schema.py)" >&2
    exit 2
  fi

  local tree="$HUB_FIXTURE_DIR/tree-${config}.txt"
  local hub_tsv="$HUB_FIXTURE_DIR/hub-${config}.tsv"

  # The client runs the scenarios: tree-<K>.txt is written from the rows bc_console
  # read (hub-view over BC_HUB_DIR), never from the store. The writes of the write
  # scenarios (2/4/5) go through the core's hub actions on THIS fixture directory.
  python3 "$HUB_FIXTURE_SCENARIO_DIR/headless_runner.py" --driver console --config "$config" \
    "${scenario_tsvs[@]}"

  hub_fixture_exchange

  # A catalog change AFTER the client's observation: the store export sees it, the
  # tree does not, so the verdict must be red (this is the independence proof).
  if hub_fixture_mutate; then
    BC_HUB_DIR="$HUB_FIXTURE_STORE_DIR" \
      hub_fixture_call task_add title "hub late task" project late-project assignee late-role >/dev/null
  fi

  # The store side, exported independently of the client view. HUB_STATE_CMD is the
  # fixture env contract (a command string); the default reads the store directly.
  if [ -n "${HUB_STATE_CMD:-}" ]; then
    bash -c "$HUB_STATE_CMD" > "$hub_tsv"
  else
    HUB_STATE_CMD="python3 $HUB_FIXTURE_SCENARIO_DIR/hub_state_export.py $HUB_FIXTURE_STORE_DIR"
    python3 "$HUB_FIXTURE_SCENARIO_DIR/hub_state_export.py" "$HUB_FIXTURE_STORE_DIR" > "$hub_tsv"
  fi

  local verdict=0
  BC_HUB_DIR="$HUB_FIXTURE_DIR" \
    python3 "$HUB_FIXTURE_SCENARIO_DIR/verify_kconfig.py" "$config" || verdict=$?

  if hub_fixture_mutate || hub_fixture_skip_sync; then
    if [ "$verdict" -eq 0 ]; then
      echo "${config} negative: verify stayed green after the catalog changed or with no sync - the producers are not independent" >&2
      exit 1
    fi
    echo "${config} negative: verify red as expected (rc=$verdict)"
    exit 0
  fi
  if [ "$verdict" -ne 0 ]; then
    echo "${config}: artefacts $tree and $hub_tsv disagree (rc=$verdict)" >&2
    exit "$verdict"
  fi
  hub_fixture_corrupt_check "$tree" "$hub_tsv"
  echo "${config}: green - $tree (client view) and $hub_tsv (store) agree"
  if hub_fixture_keep; then
    echo "${config} fixture kept (${config^^}_KEEP=1): $HUB_FIXTURE_DIR"
  fi
}
# END_FIXTURE_COMMON_RUN

hub_fixture_main() {
  HUB_FIXTURE_CONFIG="$1"
  hub_fixture_values
  hub_fixture_setup
  hub_fixture_require_console
  hub_fixture_seed
  printf '%s' "$HUB_FIXTURE_CLIENT_NODE" > "$HUB_FIXTURE_DIR.node"
  hub_fixture_run
}

# Executed directly (not sourced): --list prints the scenario set the fixtures
# run, so a check can compare it with the schema-generated tables.
if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "${1:-}" = "--list" ]; then
  hub_fixture_scenarios
  exit 0
fi
