#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_K2
# purpose: K2 hub fixture - no local hubd catalog for the client, the hub on a
#   server: a local matrix-hs (the same one the console gate raises, HG_HS_BIN)
#   runs its hubd replicator and queue bridge over a seeded hub folder - those
#   are the bridge, the seed is the hub - and the logged-in client reads the
#   catalog back through `bc_console hub-tree` (server form, BC_HUB_DIR unset).
#   The shared body (common.sh) seeds the same registries and runs the same
#   scenario set as K1/K3/K4; here the seed lives in the bridge's hub folder
#   while the client has no local catalog, so the store export reads that
#   folder and the tree comes from the server. common.sh seeds baseline
#   state only; the three write scenarios (task_card_status /
#   reaction_decision / role_reply) are driven by the runner console driver,
#   whose hub CLI (_hub_cli) writes through HUBD_DIR and the team/queue dirs
#   into the bridge server hub folder (MATRIX_HS_HUBD_HUB_DIR /
#   MATRIX_HS_HUBD_QUEUES_DIR) - the server side of this local bridge, not a
#   Matrix room-to-hub write. The bc_console client only logs in and reads the
#   replicated catalog over `hub-tree`; BC_HUB_DIR stays unset, no fallback hub.
# input: see common.sh; K2_KEEP=1 keeps the dirs, K2_MUTATE_AFTER_VIEW=1 proves
#   the verdict red when the bridge folder changes after the view. HG_HS_BIN is
#   the matrix-hs binary (default like scripts/headless_gate.sh).
# output: tree-k2.txt (client view over the server) and hub-k2.tsv (bridge
#   folder, exported independently) in the fixture dir; the verdict.
# sideEffects: one temp hub folder and one matrix-hs on a free 127.0.0.1 port,
#   both removed by the teardown; no shared stand, no bridge outside this run.
# END_FIXTURE_K2
set -euo pipefail

HUB_FIXTURE_CONFIG=k2
HUB_FIXTURE_SYNC=synced          # the server form is the connected face
HUB_FIXTURE_LOCAL_CATALOG=0      # the client has no BC_HUB_DIR
# One node name for both sides of the bridge (the seed's hub CLI and the
# replicator): the hub's own default is the machine name, lowercased.
HUBD_NODE="${HUBD_NODE:-$(hostname | tr '[:upper:]' '[:lower:]')}"
export HUBD_NODE
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

HS_BIN="${HG_HS_BIN:-${BARECHAT_HS_BIN:-/var/lib/barechat-autobuild/bin/matrix-hs}}"
USER_A="k2fix_a_$$"
USER_B="k2fix_b_$$"
PASS="k2fix-pass-$$"
HS_PID=""

k2_free_port() {
  python3 - <<'PY'
import socket
with socket.socket() as s:
    s.bind(("127.0.0.1", 0))
    print(s.getsockname()[1])
PY
}

k2_wait_http() { # url
  local i=0
  while [ "$i" -lt 300 ]; do
    if curl --noproxy "*" -fsS -o /dev/null "$1" 2>/dev/null; then return 0; fi
    sleep 0.1; i=$((i + 1))
  done
  return 1
}

k2_stop_hs() {
  [ -n "${HS_PID:-}" ] || return 0
  if [ -e "/proc/$HS_PID" ] \
     && [ "$(readlink -f "/proc/$HS_PID/exe" 2>/dev/null)" = "$(readlink -f "$HS_BIN")" ]; then
    kill "$HS_PID" 2>/dev/null || true
    local i=0
    while [ -e "/proc/$HS_PID" ] && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i + 1)); done
    [ -e "/proc/$HS_PID" ] && kill -9 "$HS_PID" 2>/dev/null || true
  fi
  HS_PID=""
}

k2_teardown() {
  local rc="${1:-$?}"
  k2_stop_hs
  hub_fixture_teardown "$rc"
}

k2_start_server() {
  [ -x "$HS_BIN" ] || { echo "k2 fixture: matrix-hs not executable: $HS_BIN" >&2; exit 2; }
  local port hs_dir="$HUB_FIXTURE_DIR/.hs"
  mkdir -p "$hs_dir"
  port="$(k2_free_port)"
  BARECHAT_HS="http://127.0.0.1:$port"
  export BARECHAT_HS
  MATRIX_HS_LISTEN="127.0.0.1:$port" MATRIX_HS_DATA_DIR="$hs_dir" \
  MATRIX_HS_SERVER_NAME="localhost" MATRIX_HS_HUBD_HUB_DIR="$HUB_FIXTURE_DIR" \
  MATRIX_HS_HUBD_QUEUES_DIR="$HUB_FIXTURE_DIR/queues" \
  MATRIX_HS_HUBD_OPERATORS="@$USER_A:localhost" MATRIX_HS_HUBD_NODE="$HUBD_NODE" \
  MATRIX_HS_HUBD_POLL_MS="150" \
    setsid nohup "$HS_BIN" >"$hs_dir/hs.log" 2>&1 </dev/null &
  HS_PID=$!
  if ! k2_wait_http "$BARECHAT_HS/_matrix/client/versions"; then
    echo "k2 fixture: matrix-hs did not answer on $BARECHAT_HS: $(tail -n 2 "$hs_dir/hs.log" | tr '\n' ' ')" >&2
    exit 1
  fi
}

k2_client_env() {
  local console_bin
  console_bin="$(hub_fixture_console_bin)" || {
    echo "k2 fixture: no bc_console binary (build it or set BC_CONSOLE_BIN)" >&2; exit 2; }
  export BC_CONSOLE_BIN="$console_bin"
  printf '%s=%s\n%s=%s\n' "$USER_A" "$PASS" "$USER_B" "$PASS" > "$HUB_FIXTURE_DIR/.accounts"
  chmod 600 "$HUB_FIXTURE_DIR/.accounts"
  cat > "$HUB_FIXTURE_DIR/.accounts.sh" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
u="$2"; line="$(grep "^${u}=" "$STAND_ACCOUNTS_FILE" | tail -1)"
[ -n "$line" ] || exit 1
if [ "${3:-}" = "--password" ]; then printf '%s\n' "${line#*=}"; else printf '%s\n' "$u"; fi
EOS
  chmod +x "$HUB_FIXTURE_DIR/.accounts.sh"
  export WL_USER_A="$USER_A" WL_USER_B="$USER_B" \
         WL_ACCOUNTS="$HUB_FIXTURE_DIR/.accounts" \
         WL_ACCOUNTS_CMD="$HUB_FIXTURE_DIR/.accounts.sh"
  # The topology's read verb: the catalog is on the server, the client is logged in.
  export BC_HUB_VIEW_VERB="hub-tree"
}

k2_join_hub() {
  local console_bin="$1" i=0
  "$console_bin" register "$USER_A" "$PASS" >/dev/null 2>&1
  "$console_bin" register "$USER_B" "$PASS" >/dev/null 2>&1
  # The hub room is invite-only and history visibility is "joined": join BEFORE
  # the seed, so the whole seeded history is visible to this member.
  while [ "$i" -lt 120 ]; do
    if BARECHAT_HS="$BARECHAT_HS" "$console_bin" join "$USER_A" "$PASS" "!hubd-hub:hubd" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.5; i=$((i + 1))
  done
  echo "k2 fixture: the operator was never let into the hub room" >&2
  exit 1
}

k2_wait_seed() { # the client sees the seeded project room through the server
  local console_bin="$1" i=0 out
  while [ "$i" -lt 120 ]; do
    out="$(printf '%s\n' "$PASS" | BARECHAT_HS="$BARECHAT_HS" \
      "$console_bin" hub-tree "$USER_A" - 2>/dev/null)" || out=""
    if printf '%s' "$out" | grep -q 'fleet-hub.task-card'; then return 0; fi
    sleep 0.5; i=$((i + 1))
  done
  echo "k2 fixture: the seeded hub never reached the server view" >&2
  exit 1
}

hub_fixture_values
hub_fixture_setup
trap k2_teardown EXIT INT TERM
k2_start_server
k2_client_env
k2_join_hub "$BC_CONSOLE_BIN"
hub_fixture_seed
k2_wait_seed "$BC_CONSOLE_BIN"

# The runner's hub-side writes land in the bridge hub folder; the client reads
# the replicated room. Let the replicator's poll round settle after each write,
# so the next step reads what was just written. K1/K3/K4 read the folder
# directly and need no wait; only this server topology does.
k2_hub_cli_settle() {
  local real_hub wrapper
  real_hub="$(command -v hub)" || { echo "k2 fixture: no hub CLI on PATH" >&2; exit 2; }
  wrapper="$HUB_FIXTURE_DIR/.hub-cli-settle"
  cat > "$wrapper" <<'EOS'
#!/usr/bin/env bash
set -euo pipefail
"$K2_REAL_HUB" "$@"
sleep "${K2_WRITE_SETTLE_S:-2}"
EOS
  chmod +x "$wrapper"
  export K2_REAL_HUB="$real_hub" HUB_CLI="$wrapper"
}

k2_hub_cli_settle
hub_fixture_run
