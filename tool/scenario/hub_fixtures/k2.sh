#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_K2
# purpose: K2 hub fixture - the hub that reached the device through a git
#   repository. A node hub is seeded with the registries of every K and published
#   to a bare repository; the device joins it by its address, into an empty
#   folder, with the git inside mrgd. The scenarios (view and writes) run on the
#   DEVICE, then the device syncs; the hub side merges what the device sent in a
#   SECOND clone, and hub-k2.tsv is read from that clone, so an agreeing tree and
#   tsv prove that two hubs converged, not that one folder was read.
# intent: no server, port or invitation: the repository is the whole exchange,
#   and here it is a local path, or ssh behind the hub's device gate
#   (K2_DEVICE_GATE=<device-gate.sh>: an sshd of the fixture's own on 127.0.0.1,
#   the node name and key the gate makes). A device sends only to refs/nodes/<node>; main
#   is written by the hub side. Everything the device does goes through the
#   console; the git program is used only for the hub side.
# input: see common.sh; K2_SKIP_SYNC=1 proves the verdict red when the device
#   never syncs.
# output: artefacts tree-k2.txt and hub-k2.tsv in the fixture dir; the verdict.
# sideEffects: creates and removes its own temp directory.
# END_FIXTURE_K2
set -euo pipefail

HUB_FIXTURE_CONFIG="k2"
# No marker written by hand: the sync face is what the exchange answered.
HUB_FIXTURE_SYNC=""
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# One field of the console's `result` object ("a.b" reads inside it).
k2_result() {  # <field> <answer line>
  printf '%s' "$2" | python3 -c 'import json, sys
value = json.load(sys.stdin)["result"]
for name in sys.argv[1].split("."):
    value = (value or {}).get(name)
print(json.dumps(value) if isinstance(value, bool) else (value or ""))' "$1"
}

k2_git() { git -c user.name=k2-node -c user.email=k2-node@fixture "$@"; }

# START_K2_GATE
# contract:
#   input: K2_DEVICE_GATE - the hub's device-gate.sh; K2_REPO.
#   output: an sshd of this run on a free 127.0.0.1 port (K2_PORT, K2_GATE_DIR)
#     that lets the keys the gate adds use K2_REPO and nothing else.
# sideEffects: starts sshd and stops that process, by its pid, at exit.
k2_gate() {
  K2_GATE_DIR="$HUB_FIXTURE_DIR/gate"
  mkdir -m 700 "$K2_GATE_DIR"
  ssh-keygen -q -t ed25519 -N '' -f "$K2_GATE_DIR/host"
  : > "$K2_GATE_DIR/authorized_keys"
  K2_PORT="$(python3 -c 'import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])')"
  printf '%s\n' "Port $K2_PORT" "ListenAddress 127.0.0.1" "HostKey $K2_GATE_DIR/host" \
    "AuthorizedKeysFile $K2_GATE_DIR/authorized_keys" "StrictModes no" "UsePAM yes" \
    "PasswordAuthentication no" "KbdInteractiveAuthentication no" \
    "PidFile $K2_GATE_DIR/sshd.pid" > "$K2_GATE_DIR/sshd_config"
  "$(command -v sshd || echo /usr/sbin/sshd)" -D -f "$K2_GATE_DIR/sshd_config" -E "$K2_GATE_DIR/sshd.log" &
  K2_SSHD=$!
  trap 'rc=$?; kill "$K2_SSHD" 2>/dev/null || true; hub_fixture_teardown "$rc"' EXIT INT TERM
  local tries=0
  until (: < "/dev/tcp/127.0.0.1/$K2_PORT") 2>/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -gt 100 ] || ! kill -0 "$K2_SSHD" 2>/dev/null; then
      echo "k2 fixture: the sshd of the device gate did not start" >&2
      cat "$K2_GATE_DIR/sshd.log" >&2
      exit 1
    fi
    sleep 0.1
  done
}
# END_K2_GATE

# START_K2_PUBLISH
# contract:
#   input: the seeded node hub.
#   output: K2_REPO - the bare repository holding it.
# sideEffects: writes inside the fixture dir.
k2_publish() {
  K2_REPO="$HUB_FIXTURE_DIR/hub.git"
  k2_git init -q -b main "$K2_SEED_HUB"
  # presence/ is each node's own state and never part of a hub's repository.
  printf 'presence/\n' >> "$K2_SEED_HUB/.git/info/exclude"
  k2_git -C "$K2_SEED_HUB" add -A
  k2_git -C "$K2_SEED_HUB" commit -q -m "k2 node hub"
  k2_git clone -q --bare "$K2_SEED_HUB" "$K2_REPO"
}
# END_K2_PUBLISH

# START_K2_JOIN
# contract:
#   input: K2_REPO and an empty device hub folder (BC_HUB_DIR).
#   output: the device holds the repository's hub and syncs with it; its sync
#     field is the state the console answered. Behind the gate the node name is
#     the one the gate made.
# sideEffects: writes the device hub and the join file beside it; the file holds
#   the device key behind the gate and is removed.
k2_join() {
  local answer state target="$HUB_FIXTURE_DIR/device/join.json"
  if [ -n "${K2_DEVICE_GATE:-}" ]; then
    HUB_FIXTURE_CLIENT_NODE="$(sh "$K2_DEVICE_GATE" add "$K2_REPO" "ssh://$(id -un)@127.0.0.1:$K2_PORT$K2_REPO" \
      "$K2_GATE_DIR/host.pub" "$K2_GATE_DIR/authorized_keys" "$target")"
    printf '%s' "$HUB_FIXTURE_CLIENT_NODE" > "$BC_HUB_DIR.node"
  else
    python3 -c 'import json, sys
print(json.dumps({"url": sys.argv[1], "node": sys.argv[2]}))' "$K2_REPO" "$HUB_FIXTURE_CLIENT_NODE" > "$target"
  fi
  if ! answer="$("$BC_CONSOLE_BIN" hub-local join "@$target")"; then
    echo "k2 fixture: the console could not join the device to the repository: $answer" >&2
    exit 1
  fi
  rm -f "$target"
  state="$(k2_result state "$answer")"
  if [ "$state" != "synced" ]; then
    echo "k2 fixture: the device did not take the hub from the repository (state=$state)" >&2
    exit 1
  fi
  # The sync field is this device's own, never a part of what it sends.
  printf '.sync-status\n' >> "$BC_HUB_DIR/.git/info/exclude"
  printf '%s\n' "$state" > "$BC_HUB_DIR/.sync-status"
}
# END_K2_JOIN

# START_K2_EXCHANGE
# contract:
#   input: the device hub after the scenarios, K2_REPO.
#   output: the second clone (HUB_FIXTURE_STORE_DIR) holding main merged with
#     every refs/nodes/*, pushed back as main; its sync field says "synced" after
#     a sync that succeeded. A device that writes main itself, or whose ref does
#     not hold its own head after the sync (the join already made the ref, so
#     its existence proves nothing), or whose commit was not accepted, fails the
#     fixture. K2_SKIP_SYNC=1 merges without the device's sync.
# sideEffects: writes the repository and the second clone.
hub_fixture_exchange() {
  local answer state="" main ref
  main="$(k2_git -C "$K2_REPO" rev-parse refs/heads/main)"
  if hub_fixture_skip_sync; then
    echo "k2 negative: the device does not sync"
  else
    answer="$("$BC_CONSOLE_BIN" hub-local sync)"
    state="$(k2_result state "$answer")"
    if [ "$state" != "synced" ]; then
      echo "k2 fixture: the device's sync did not succeed (state=$state)" >&2
      exit 1
    fi
    if [ "$(k2_git -C "$K2_REPO" rev-parse refs/heads/main)" != "$main" ]; then
      echo "k2 fixture: the device wrote main; it may send only to refs/nodes/$HUB_FIXTURE_CLIENT_NODE" >&2
      exit 1
    fi
    if [ "$(k2_git -C "$K2_REPO" rev-parse -q --verify "refs/nodes/$HUB_FIXTURE_CLIENT_NODE")" \
         != "$(k2_git -C "$BC_HUB_DIR" rev-parse HEAD)" ] || [ "$(k2_result verdict.ok "$answer")" != "true" ]; then
      echo "k2 fixture: refs/nodes/$HUB_FIXTURE_CLIENT_NODE does not hold what the device has after its sync" >&2
      exit 1
    fi
  fi
  # The hub side: what the node exchange does with what devices sent.
  k2_git clone -q "$K2_REPO" "$HUB_FIXTURE_STORE_DIR"
  k2_git -C "$HUB_FIXTURE_STORE_DIR" fetch -q origin '+refs/nodes/*:refs/remotes/nodes/*'
  for ref in $(k2_git -C "$HUB_FIXTURE_STORE_DIR" for-each-ref --format='%(refname)' refs/remotes/nodes); do
    k2_git -C "$HUB_FIXTURE_STORE_DIR" merge -q --no-edit "$ref"
  done
  k2_git -C "$HUB_FIXTURE_STORE_DIR" push -q origin main
  printf '%s' "$HUB_FIXTURE_SEED_NODE" > "$HUB_FIXTURE_STORE_DIR.node"
  if [ -n "$state" ]; then printf '%s\n' "$state" > "$HUB_FIXTURE_STORE_DIR/.sync-status"; fi
}
# END_K2_EXCHANGE

k2_main() {
  hub_fixture_values
  hub_fixture_setup
  hub_fixture_require_console
  # The node's hub, the device's and the second clone live inside the fixture
  # dir; the artefacts stay beside them.
  K2_SEED_HUB="$HUB_FIXTURE_DIR/seed"
  HUB_FIXTURE_STORE_DIR="$HUB_FIXTURE_DIR/check"
  mkdir -p "$K2_SEED_HUB" "$HUB_FIXTURE_DIR/device"
  printf '%s' "$HUB_FIXTURE_SEED_NODE" > "$K2_SEED_HUB.node"
  export BC_HUB_DIR="$K2_SEED_HUB"
  hub_fixture_seed
  k2_publish
  if [ -n "${K2_DEVICE_GATE:-}" ]; then k2_gate; fi
  export BC_HUB_DIR="$HUB_FIXTURE_DIR/device/hub"
  printf '%s' "$HUB_FIXTURE_CLIENT_NODE" > "$BC_HUB_DIR.node"
  k2_join
  hub_fixture_run
}

# Sourced by one_store.sh for the steps above; run only when executed.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then k2_main; fi
