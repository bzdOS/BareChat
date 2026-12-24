#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_ONE_STORE
# purpose: the hub and the rooms keep their data once. One device directory, as
#   the app lays it out (hub/ and the Matrix store side by side), takes a hub
#   from a git repository as in K2 and talks in a room of a homeserver of this
#   run's own; each side writes a marker of its own. Then every file of the
#   device is read, git objects unpacked (one_store_scan.py).
# intent: red when the hub's text lies anywhere but the hub folder, or a room's
#   text lies in the hub folder, or either marker is not found at all. The run
#   proves its own red: a copy planted on each side must turn the scan red. The
#   Matrix store is opened without a store key on purpose (the app always sets
#   one): encrypted rows would hide a copy from the scan.
# input: see common.sh and k2.sh; BARECHAT_HS_BIN the homeserver (default: the
#   autobuild's matrix-hs); ONESTORE_KEEP=1 keeps the directory.
# output: the table "marker, file, kind, occurrences" and "one_store: OK|FAIL".
# sideEffects: creates and removes its own temp directory; starts a homeserver
#   on 127.0.0.1 and stops that process, by its pid, at exit.
# END_FIXTURE_ONE_STORE
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/k2.sh"
HUB_FIXTURE_CONFIG="onestore"

# The device's console: its whole world is the app directory. Registering only
# makes the account: the console saves no session for it, so it gets no store,
# and the sign-in of the next command is the device's.
one_store_device() {
  local store=(BARECHAT_DB_PATH="$ONE_APP/store")
  if [ "$1" = register ]; then store=(); fi
  ( cd "$ONE_APP/cwd" && env HOME="$ONE_APP/home" TMPDIR="$ONE_APP/tmp" XDG_DATA_HOME="$ONE_APP/xdg" \
      XDG_CACHE_HOME="$ONE_APP/cache" XDG_CONFIG_HOME="$ONE_APP/config" \
      "${store[@]}" BC_HUB_DIR="$ONE_APP/hub" "$BC_CONSOLE_BIN" "$@" )
}

# One console command on the device: its answer line in ONE_ANSWER, a refusal
# named with the step.
one_store_ask() {
  if ! ONE_ANSWER="$(one_store_device "$@" 2> "$HUB_FIXTURE_DIR/console.log")" \
     || [[ "$ONE_ANSWER" == *'"ok":false'* ]]; then
    echo "onestore fixture: the console refused $1 ${2:-}: $ONE_ANSWER $(tail -n 3 "$HUB_FIXTURE_DIR/console.log")" >&2
    exit 1
  fi
}

one_store_has() {  # <text> - the last answer must hold it
  case "$ONE_ANSWER" in
    *"$1"*) ;;
    *) echo "onestore fixture: the device did not read back $1: ${ONE_ANSWER:0:600}" >&2; exit 1 ;;
  esac
}

# START_ONE_STORE_SERVER
# contract:
#   input: BARECHAT_HS_BIN.
#   output: BARECHAT_HS, a homeserver with a fresh data directory.
# sideEffects: starts it; the exit trap stops that pid.
one_store_server() {
  local bin="${BARECHAT_HS_BIN:-/var/lib/barechat-autobuild/bin/matrix-hs}" port="" tries=0
  if [ ! -x "$bin" ]; then
    echo "onestore fixture: no homeserver binary (set BARECHAT_HS_BIN): $bin" >&2
    exit 2
  fi
  mkdir -p "$HUB_FIXTURE_DIR/hs"
  MATRIX_HS_LISTEN="127.0.0.1:0" MATRIX_HS_DATA_DIR="$HUB_FIXTURE_DIR/hs" MATRIX_HS_SERVER_NAME="localhost" \
    MATRIX_HS_REGISTRATION=open \
    "$bin" > "$HUB_FIXTURE_DIR/hs.log" 2>&1 < /dev/null &
  ONE_HS=$!
  trap 'rc=$?; kill "$ONE_HS" 2>/dev/null || true; wait "$ONE_HS" 2>/dev/null || true; hub_fixture_teardown "$rc"' EXIT INT TERM
  while [ "$tries" -lt 300 ] && kill -0 "$ONE_HS" 2>/dev/null; do
    port="$(ss -Hltnp 2>/dev/null | awk -v p="pid=$ONE_HS," 'index($0, p) { n = split($4, a, ":"); print a[n]; exit }')"
    if [ -n "$port" ] && curl --noproxy '*' -fsS -o /dev/null "http://127.0.0.1:$port/_matrix/client/versions" 2>/dev/null; then
      export BARECHAT_HS="http://127.0.0.1:$port"
      return 0
    fi
    sleep 0.1
    tries=$((tries + 1))
  done
  echo "onestore fixture: the homeserver did not start: $(tail -n 2 "$HUB_FIXTURE_DIR/hs.log")" >&2
  exit 1
}
# END_ONE_STORE_SERVER

# START_ONE_STORE_ROOM
# contract:
#   input: BARECHAT_HS, ONE_ROOM_MARK.
#   output: a room on the device holding the marked message, read back by a new
#     process after it.
one_store_room() {
  local user="one$$" pass="onestore-$$-$RANDOM" room
  one_store_ask register "$user" "$pass"
  one_store_ask create-room "$user" "$pass" "one store"
  room="$(printf '%s' "$ONE_ANSWER" | python3 -c 'import json, sys; print(json.load(sys.stdin)["room_id"])')"
  one_store_ask send "$user" "$pass" "$room" "$ONE_ROOM_MARK"
  one_store_ask sync "$user" "$pass"
  one_store_ask timeline "$user" "$pass" "$room" 20
  one_store_has "$ONE_ROOM_MARK"
}
# END_ONE_STORE_ROOM

# START_ONE_STORE_HUB
# contract:
#   input: the joined device hub, ONE_HUB_MARK.
#   output: the device viewed the room of the marked task, changed the task,
#     reported on it, synced both ways and read it again in a new process.
one_store_hub() {
  local hub_room="!hub-one-store:hubd" id
  one_store_ask hub-local rooms
  one_store_ask hub-local view "$hub_room"
  one_store_has "$ONE_HUB_MARK"
  one_store_ask hub-local call task_list '{}'
  id="$(printf '%s' "$ONE_ANSWER" | python3 -c 'import json, sys
print(next(t["id"] for t in json.load(sys.stdin)["result"]["items"] if sys.argv[1] in json.dumps(t)))' "$ONE_HUB_MARK")"
  one_store_ask hub-local call task_set \
    "{\"id\":\"$id\",\"title\":\"$ONE_HUB_MARK changed on the device\",\"status\":\"done\"}"
  one_store_ask hub-local call report \
    "{\"project\":\"one-store\",\"agent\":\"device\",\"kind\":\"note\",\"text\":\"$ONE_HUB_MARK note\"}"
  one_store_ask hub-local sync
  one_store_has '"state":"synced"'
  # the hub side takes what the device sent and writes once more
  k2_git clone -q "$K2_REPO" "$HUB_FIXTURE_STORE_DIR"
  k2_git -C "$HUB_FIXTURE_STORE_DIR" fetch -q origin '+refs/nodes/*:refs/remotes/nodes/*'
  local ref
  for ref in $(k2_git -C "$HUB_FIXTURE_STORE_DIR" for-each-ref --format='%(refname)' refs/remotes/nodes); do
    k2_git -C "$HUB_FIXTURE_STORE_DIR" merge -q --no-edit "$ref"
  done
  printf '%s hub side\n' "$ONE_HUB_MARK" >> "$HUB_FIXTURE_STORE_DIR/projects/one-store.md"
  k2_git -C "$HUB_FIXTURE_STORE_DIR" commit -qam "hub side"
  k2_git -C "$HUB_FIXTURE_STORE_DIR" push -q origin main
  one_store_ask hub-local sync
  one_store_has '"state":"synced"'
  one_store_ask hub-local view "$hub_room"
  one_store_has "$ONE_HUB_MARK changed"
}
# END_ONE_STORE_HUB

# START_ONE_STORE_PROOF
# contract:
#   input: the device directory after a green scan.
#   output: nothing when each planted copy turns the scan red and names the
#     place; exit 1 otherwise. The planted copies are removed again.
one_store_proof() {
  local plant mark where out
  for plant in "$ONE_APP/cache/planted:$ONE_HUB_MARK:cache/planted" "$ONE_APP/hub/planted:$ONE_ROOM_MARK:hub/planted" \
               "git:$ONE_ROOM_MARK:hub/.git/objects"; do
    IFS=: read -r where mark out <<< "$plant"
    if [ "$where" = git ]; then
      where="$ONE_APP/hub/.git/objects/$(printf '%s\n' "$mark" | git --git-dir "$ONE_APP/hub/.git" hash-object -w --stdin | sed 's|^..|&/|')"
    else
      mkdir -p "$(dirname "$where")"
      printf '%s\n' "$mark" > "$where"
    fi
    if python3 "$ONE_SCAN" "$ONE_APP" "$ONE_APP/hub" "$ONE_HUB_MARK" "$ONE_ROOM_MARK" > "$HUB_FIXTURE_DIR/proof.log" \
       || ! grep -q "^red: .*: $out " "$HUB_FIXTURE_DIR/proof.log"; then
      echo "onestore negative: a copy planted in $out did not turn the scan red" >&2
      exit 1
    fi
    rm -f -- "$where"
    echo "onestore negative: red as expected: $(grep -m1 "^red: .*: $out " "$HUB_FIXTURE_DIR/proof.log" | cut -c6-)"
  done
}
# END_ONE_STORE_PROOF

one_store_main() {
  hub_fixture_setup
  hub_fixture_require_console
  ONE_APP="$HUB_FIXTURE_DIR/app"
  ONE_SCAN="$HUB_FIXTURE_SCENARIO_DIR/one_store_scan.py"
  ONE_HUB_MARK="hubmark$$x$RANDOM$RANDOM"
  ONE_ROOM_MARK="roommark$$x$RANDOM$RANDOM"
  K2_SEED_HUB="$HUB_FIXTURE_DIR/seed"
  HUB_FIXTURE_STORE_DIR="$HUB_FIXTURE_DIR/check"
  mkdir -p "$K2_SEED_HUB" "$HUB_FIXTURE_DIR/device" "$ONE_APP"/{cwd,home,tmp,cache,config,xdg}

  printf '%s' "$HUB_FIXTURE_SEED_NODE" > "$K2_SEED_HUB.node"
  export BC_HUB_DIR="$K2_SEED_HUB"
  hub_fixture_call task_add title "$ONE_HUB_MARK" project one-store >/dev/null
  k2_publish

  export BC_HUB_DIR="$ONE_APP/hub"
  printf '%s' "$HUB_FIXTURE_CLIENT_NODE" > "$BC_HUB_DIR.node"
  k2_join

  one_store_server
  one_store_room
  one_store_hub

  python3 "$ONE_SCAN" "$ONE_APP" "$ONE_APP/hub" "$ONE_HUB_MARK" "$ONE_ROOM_MARK"
  one_store_proof
  echo "onestore: green - the hub's text is only in the hub folder, a room's only outside it"
  if hub_fixture_keep; then echo "onestore fixture kept: $HUB_FIXTURE_DIR"; fi
}

one_store_main
