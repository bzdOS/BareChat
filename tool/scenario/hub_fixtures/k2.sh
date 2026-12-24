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
#   After that run, two devices of one hub go through a week without the
#   network, an unconnected edit of one task, clocks an hour apart and a full
#   disk (k2_two_devices). Last, a newer plugin package reaches one open hub
#   through git and changes its view (k2_hub_view_cases).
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

# The hub side of the exchange, as the node does it with what devices sent:
# every refs/nodes/* merged into main in a clone of the repository.
k2_hub_merge() {  # <clone dir>
  local ref
  if [ ! -d "$1/.git" ]; then k2_git clone -q "$K2_REPO" "$1"; fi
  k2_git -C "$1" fetch -q origin '+refs/nodes/*:refs/remotes/nodes/*'
  for ref in $(k2_git -C "$1" for-each-ref --format='%(refname)' refs/remotes/nodes); do
    k2_git -C "$1" merge -q --no-edit "$ref"
  done
  k2_git -C "$1" push -q origin main
}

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
  local answer state="" main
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
  k2_hub_merge "$HUB_FIXTURE_STORE_DIR"
  printf '%s' "$HUB_FIXTURE_SEED_NODE" > "$HUB_FIXTURE_STORE_DIR.node"
  if [ -n "$state" ]; then printf '%s\n' "$state" > "$HUB_FIXTURE_STORE_DIR/.sync-status"; fi
}
# END_K2_EXCHANGE

# START_K2_LIFE
# purpose: what two devices of one hub go through: a week without the network,
#   both editing one task unconnected, clocks an hour apart, a full disk.
#   Each runs the real console; only the clock and the size limit are changed
#   from outside.
# input: a console binary and a C compiler (the moved clock); the devices reach
#   the repository by its path.
# output: one "k2 two devices: <case>: OK|FAIL" line per case; exit 1 when any
#   case failed.
# sideEffects: a repository and two device hubs of its own in the fixture dir.
K2_A="bc-kdevicea"
K2_B="bc-kdeviceb"
K2_HOUR=3600
K2_DAY=86400

# The clock of one console run, moved by K2_CLOCK_OFFSET seconds.
k2_clock() {
  K2_CLOCK_SO="$K2_LIFE/clock.so"
  "${CC:-cc}" -shared -fPIC -o "$K2_CLOCK_SO" -x c - <<'C'
#define _GNU_SOURCE
#include <stdlib.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>
int clock_gettime(clockid_t id, struct timespec *out) {
  int rc = (int)syscall(SYS_clock_gettime, id, out);
  const char *offset = getenv("K2_CLOCK_OFFSET");
  if (rc == 0 && offset && id == CLOCK_REALTIME) out->tv_sec += atol(offset);
  return rc;
}
C
}

# One console command of a device ("seed" is the node's own hub).
k2_on() {  # <a|b|seed> <clock offset, s> <hub-local args>...
  local device="$1" offset="$2"
  shift 2
  BC_HUB_DIR="$K2_LIFE/$device/hub" K2_CLOCK_OFFSET="$offset" LD_PRELOAD="$K2_CLOCK_SO" \
    "$BC_CONSOLE_BIN" hub-local "$@"
}

k2_call() {  # <device> <offset> <tool> <key> <value>... -> the answer line
  local device="$1" offset="$2" tool="$3"
  shift 3
  k2_on "$device" "$offset" call "$tool" "$(python3 -c \
    'import json, sys; print(json.dumps(dict(zip(sys.argv[1::2], sys.argv[2::2]))))' "$@")"
}

k2_add() {  # <device> <offset> <title> -> the new task's id
  k2_result id "$(k2_call "$1" "$2" task_add title "$3" project life)"
}

# The device's sync, which must succeed and be accepted.
k2_sync() {  # <device>
  local answer
  answer="$(k2_on "$1" 0 sync)"
  if [ "$(k2_result state "$answer")" != "synced" ] || [ "$(k2_result verdict.ok "$answer")" != "true" ]; then
    echo "k2 fixture: the sync of device $1 did not succeed: $answer" >&2
    exit 1
  fi
}

# Every device sends, the hub merges, every device takes.
k2_converge() {  # <device that sends first> <the other>
  k2_sync "$1"
  k2_sync "$2"
  k2_hub_merge "$K2_LIFE/merge"
  k2_sync "$1"
  k2_sync "$2"
}

k2_tasks() {  # <device> -> one "title|priority|closed" line per task, sorted
  k2_on "$1" 0 call task_list '{}' | python3 -c 'import json, sys
for c in json.load(sys.stdin)["result"]["items"]:
    print("%s|%s|%s" % (c["title"], c.get("priority", "-"), "closed" if c["closed"] else "open"))' | LC_ALL=C sort
}

k2_expect() {  # <what> <device> <line its task list must hold>
  local tasks
  tasks="$(k2_tasks "$2")"
  if ! grep -qxF -- "$3" <<<"$tasks"; then
    echo "k2 two devices: $1: device $2 lacks '${3:0:200}'; it has:" >&2
    printf '%s\n' "$tasks" | cut -c1-200 >&2
    K2_CASE_OK=0
  fi
}

k2_both() {  # <what> <line> - both devices hold it
  k2_expect "$1" a "$2"
  k2_expect "$1" b "$2"
}

k2_same() {  # <what> - the two devices show one list
  if [ "$(k2_tasks a)" != "$(k2_tasks b)" ]; then
    echo "k2 two devices: $1: the devices show different tasks" >&2
    diff <(k2_tasks a) <(k2_tasks b) | cut -c1-200 >&2 || true
    K2_CASE_OK=0
  fi
}

k2_verdict() {  # <case>
  if [ "$K2_CASE_OK" = 1 ]; then
    echo "k2 two devices: $1: OK"
  else
    echo "k2 two devices: $1: FAIL"
    K2_FAILED=1
  fi
  K2_CASE_OK=1
}

# The hub both devices join: its tasks were made more than a week ago.
k2_life_setup() {
  local answer device node
  K2_LIFE="$HUB_FIXTURE_DIR/${1:-life}"
  K2_REPO="$K2_LIFE/hub.git"
  mkdir -p "$K2_LIFE/seed/hub" "$K2_LIFE/a" "$K2_LIFE/b"
  k2_clock
  printf '%s' "$HUB_FIXTURE_SEED_NODE" > "$K2_LIFE/seed/hub.node"
  K2_WEEK_TASK="$(k2_add seed "-$((8 * K2_DAY))" "week task")"
  K2_SHARED_TASK="$(k2_add seed "-$((8 * K2_DAY))" "shared task")"
  k2_git init -q -b main "$K2_LIFE/seed/hub"
  printf 'presence/\n' >> "$K2_LIFE/seed/hub/.git/info/exclude"
  k2_git -C "$K2_LIFE/seed/hub" add -A
  k2_git -C "$K2_LIFE/seed/hub" commit -q -m "k2 node hub"
  k2_git clone -q --bare "$K2_LIFE/seed/hub" "$K2_REPO"
  for device in a b; do
    node="$K2_A"
    [ "$device" = a ] || node="$K2_B"
    printf '%s' "$node" > "$K2_LIFE/$device/hub.node"
    printf '{"url": "%s", "node": "%s"}' "$K2_REPO" "$node" > "$K2_LIFE/$device/join.json"
    answer="$(k2_on "$device" 0 join "@$K2_LIFE/$device/join.json")"
    if [ "$(k2_result state "$answer")" != "synced" ]; then
      echo "k2 fixture: device $device did not join: $answer" >&2
      exit 1
    fi
  done
}

# Device a is a week without the network; b works and syncs meanwhile.
k2_case_week_offline() {
  local week="-$((7 * K2_DAY))"
  k2_call a "$week" task_set id "$K2_WEEK_TASK" title "week task, a a week ago" priority low >/dev/null
  k2_add a "$week" "made by a offline" >/dev/null
  k2_call b 0 task_set id "$K2_WEEK_TASK" title "week task, b today" >/dev/null
  k2_add b 0 "made by b meanwhile" >/dev/null
  k2_sync b
  k2_hub_merge "$K2_LIFE/merge"
  k2_converge a b
  # The later title, and the field only a touched.
  k2_both "a week offline" "week task, b today|low|open"
  k2_both "a week offline" "made by a offline|-|open"
  k2_both "a week offline" "made by b meanwhile|-|open"
  k2_same "a week offline"
  k2_verdict "a week offline"
}

# Both edit one task unconnected; the later edit reaches the hub first.
k2_case_both_edit() {
  local text
  k2_call a -600 task_set id "$K2_SHARED_TASK" title "shared, a earlier" priority high >/dev/null
  k2_call b 0 task_set id "$K2_SHARED_TASK" title "shared, b later" >/dev/null
  k2_converge b a
  k2_both "both edit one task" "shared, b later|high|open"
  k2_same "both edit one task"
  # The title that lost stays in the hub's history of the task.
  for text in "shared, a earlier" "shared, b later"; do
    if ! grep -qF -- "$text" "$K2_LIFE"/merge/tasks.*.events.jsonl; then
      echo "k2 two devices: both edit one task: the hub has no record of '$text'" >&2
      K2_CASE_OK=0
    fi
  done
  k2_verdict "both edit one task"
}

# b's clock is an hour behind: what it does to a task a has just made.
k2_case_clock_behind() {
  local id
  id="$(k2_add a 0 "slow clock task")"
  k2_converge a b
  k2_call b "-$K2_HOUR" task_set id "$id" status done >/dev/null
  k2_converge b a
  k2_both "clock an hour behind" "slow clock task|-|closed"
  k2_same "clock an hour behind"
  k2_verdict "clock an hour behind"
}

# b's clock is an hour ahead: a field only b touched and one a set after it both
# stay, and where both set one field the devices still show one value.
k2_case_clock_ahead() {
  local id
  id="$(k2_add a 0 "fast clock task")"
  k2_converge a b
  k2_call b "$K2_HOUR" task_set id "$id" priority low title "fast clock task, b" >/dev/null
  k2_call a 0 task_set id "$id" title "fast clock task, a after b" >/dev/null
  k2_converge a b
  k2_same "clock an hour ahead"
  if [ "$(k2_tasks a | grep -c '^fast clock task, [ab].*|low|open$')" != 1 ]; then
    echo "k2 two devices: clock an hour ahead: b's priority or the title is gone:" >&2
    k2_tasks a | cut -c1-200 >&2
    K2_CASE_OK=0
  fi
  k2_verdict "clock an hour ahead"
}

# A console run that the disk cannot take: the size limit of its process cuts
# every write past it, as a full disk does (part of the bytes land, the rest is
# refused).
k2_full_disk() {  # <limit, KiB> <command>...
  local limit="$1"
  shift
  ( trap '' XFSZ; ulimit -f "$limit"; "$@" )
}

# A call of device a's that does not fit must answer that it failed.
k2_refused_call() {  # <limit> <tool> <key> <value>...
  local limit="$1"
  shift
  if k2_full_disk "$limit" k2_call a 0 "$@" >/dev/null 2>&1; then
    echo "k2 two devices: full disk: $1 did not fit and was reported as done" >&2
    K2_CASE_OK=0
  fi
}

# So must a sync of device a's.
k2_refused_sync() {  # <limit>
  local answer
  answer="$(k2_full_disk "$1" k2_on a 0 sync 2>/dev/null)" || return 0
  if [ "$(k2_result state "$answer")" = "synced" ] && [ "$(k2_result verdict.ok "$answer")" = "true" ]; then
    echo "k2 two devices: full disk: a sync that could not write its files answered synced" >&2
    K2_CASE_OK=0
  fi
}

# Every line of every log under a directory is one whole record.
k2_whole_records() {  # <dir>
  python3 -c 'import glob, json, os, sys
broken = []
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*.jsonl"))):
    for number, line in enumerate(open(path, errors="replace"), 1):
        try:
            json.loads(line)
        except ValueError:
            broken.append("%s:%d" % (os.path.relpath(path, sys.argv[2]), number))
if broken:
    sys.exit("k2 two devices: full disk: not a whole record: " + ", ".join(broken))' \
    "$1" "$K2_LIFE" || K2_CASE_OK=0
}

# Room again: with nothing repaired by hand the devices and the hub agree.
k2_repaired() {
  k2_converge a b
  k2_same "full disk"
  k2_whole_records "$K2_LIFE/a/hub"
  k2_whole_records "$K2_LIFE/b/hub"
  k2_whole_records "$K2_LIFE/merge"
  git -C "$K2_LIFE/a/hub" -c safe.directory='*' fsck --full >/dev/null || K2_CASE_OK=0
}

# The disk fills in the middle of one line of a task log.
k2_case_full_disk_line() {
  local id long log
  long="$(printf 'x%.0s' $(seq 1 1500))"
  id="$(k2_add a 0 "disk task")"
  k2_converge a b
  log="$K2_LIFE/a/hub/tasks.$K2_A.events.jsonl"
  k2_refused_call $(($(wc -c < "$log") / 1024 + 1)) task_set id "$id" title "$long"
  k2_expect "full disk" a "disk task|-|open"
  # Room again: the next write is kept.
  k2_call a 0 task_set id "$id" priority high >/dev/null
  k2_expect "full disk" a "disk task|high|open"
  # A sync with no room at all fails and loses nothing.
  k2_refused_sync 0
  k2_repaired
  k2_both "full disk" "disk task|high|open"
}

# No room for the card of a new project, which is written whole.
k2_case_full_disk_card() {
  local card
  card="$K2_LIFE/a/hub/projects/fresh.md"
  k2_refused_call 0 task_add title "card task" project fresh
  k2_call a 0 task_add title "card task" project fresh >/dev/null
  if [ "$(cat "$card")" != "# Fresh" ]; then
    echo "k2 two devices: full disk: the project card holds '$(cat "$card")' after room was freed" >&2
    K2_CASE_OK=0
  fi
  k2_repaired
  k2_both "full disk" "card task|-|open"
}

# No room to rewrite a record that is replaced whole: the one before it stays.
k2_case_full_disk_rewrite() {
  k2_call a 0 presence status "written before" >/dev/null
  k2_refused_call 0 presence status "did not fit"
  if [[ "$(k2_call a 0 presence)" != *"written before"* ]]; then
    echo "k2 two devices: full disk: the presence row written before is gone" >&2
    K2_CASE_OK=0
  fi
}

# The disk fills while what b sent is being received: random text, so that the
# pack is larger than the room.
k2_case_full_disk_pack() {
  local n
  for n in 1 2 3 4; do
    k2_add b 0 "pack $n $(head -c 9000 /dev/urandom | base64 -w0)" >/dev/null
  done
  k2_sync b
  k2_hub_merge "$K2_LIFE/merge"
  k2_refused_sync 16
  k2_repaired
}

# The disk fills while what was received is being written into the files: text
# that packs small, so that only the file is larger than the room.
k2_case_full_disk_checkout() {
  local n long
  long="$(printf 'x%.0s' $(seq 1 30000))"
  for n in 1 2 3; do
    k2_add b 0 "checkout $n $long" >/dev/null
  done
  k2_sync b
  k2_hub_merge "$K2_LIFE/merge"
  k2_refused_sync 16
  k2_repaired
  if ! cmp -s "$K2_LIFE/b/hub/tasks.$K2_B.events.jsonl" "$K2_LIFE/merge/tasks.$K2_B.events.jsonl"; then
    echo "k2 two devices: full disk: the hub's copy of b's task log is not the one b wrote" >&2
    K2_CASE_OK=0
  fi
}

# Each full-disk case has a hub of its own, so that what one leaves behind does
# not reach the next.
k2_full_disk_cases() {
  local case
  for case in line card rewrite pack checkout; do
    if (
      k2_life_setup "disk-$case"
      K2_CASE_OK=1
      "k2_case_full_disk_$case"
      [ "$K2_CASE_OK" = 1 ]
    ); then
      echo "k2 two devices: full disk, $case: OK"
    else
      echo "k2 two devices: full disk, $case: FAIL"
      K2_FAILED=1
    fi
  done
}

k2_two_devices() {
  K2_CASE_OK=1
  K2_FAILED=0
  k2_life_setup
  k2_case_week_offline
  k2_case_both_edit
  k2_case_clock_behind
  k2_case_clock_ahead
  k2_full_disk_cases
  [ "$K2_FAILED" = 0 ]
}
# END_K2_LIFE

# START_K2_VIEW
# purpose: the view and the actions of the hub change without a new build: a
#   newer plugin package arrives in the hub through git and the same console
#   binary draws it.
# input: one console binary, one hub, one device of it. The package is the
#   built-in one with a higher version and one more widget, so the difference is
#   a widget type the built-in view never has.
# output: one "k2 hub view: <case>: OK|FAIL" line per case.
# sideEffects: a repository and a device hub of its own in the fixture dir.
K2_PLUGIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)/native/barechat_core/vendor/hubd-plugin"
K2_VIEW_ROOM='!hub-life:hubd'

# The hub side takes what the devices sent, adds a change and publishes main.
k2_publish_change() {  # <message>
  k2_git -C "$K2_LIFE/merge" add -A
  k2_git -C "$K2_LIFE/merge" commit -q -m "$1"
  k2_git -C "$K2_LIFE/merge" push -q origin main
}

# A package of this version in the hub; <tail> is added to the built-in's code.
k2_publish_package() {  # <version> <tail of hub.lua>
  local to="$K2_LIFE/merge/plugins/hub"
  mkdir -p "$to"
  # The first version line is the package's own; [min_widget_set] below has one too.
  sed "0,/^version = /s/^version = \".*\"\$/version = \"$1\"/" "$K2_PLUGIN/manifest.toml" > "$to/manifest.toml"
  if ! grep -qx "version = \"$1\"" "$to/manifest.toml"; then
    echo "k2 fixture: the built-in manifest has no version line to raise" >&2
    exit 1
  fi
  { cat "$K2_PLUGIN/hub.lua"; printf '\n%s\n' "$2"; } > "$to/hub.lua"
  { cat "$K2_PLUGIN/widgets.md"; printf -- '- `MetricSpark` — metric\n'; } > "$to/widgets.md"
  k2_publish_change "hub plugin $1"
}

# One command to the device's open hub; the answer is its one line.
k2_ask() {  # <command line>
  local answer
  printf '%s\n' "$1" >&"$K2_TO_HUB"
  if ! IFS= read -r -t 120 answer <&"$K2_FROM_HUB"; then
    echo "k2 fixture: the open hub did not answer '$1'" >&2
    exit 1
  fi
  printf '%s' "$answer"
}

k2_view() { k2_ask "view $K2_VIEW_ROOM" | python3 -c 'import json, sys
print(json.dumps(json.load(sys.stdin)["result"], sort_keys=True))'; }

k2_has_widget() {  # <view> <type>
  printf '%s' "$1" | python3 -c 'import json, sys
sys.exit(sys.argv[1] not in [w["type"] for w in json.load(sys.stdin)["widgets"]])' "$2"
}

# The device syncs; what runs afterwards and why, as `status` says it.
k2_plugin_after_sync() {
  local answer
  answer="$(k2_ask sync)"
  if [ "$(k2_result state "$answer")" != "synced" ]; then
    echo "k2 fixture: the device's sync did not succeed: $answer" >&2
    exit 1
  fi
  k2_ask status
}

k2_view_wants() {  # <what> <status line> <from> <version>
  local from version
  from="$(k2_result plugin.from "$2")"
  version="$(k2_result plugin.version "$2")"
  if [ "$from" != "$3" ] || [ "$version" != "$4" ]; then
    echo "k2 hub view: $1: status.plugin is from='$from' version='$version', expected from='$3' version='$4'" >&2
    K2_CASE_OK=0
  fi
}

k2_view_verdict() {  # <case>
  if [ "$K2_CASE_OK" = 1 ]; then
    echo "k2 hub view: $1: OK"
  else
    echo "k2 hub view: $1: FAIL"
    K2_FAILED=1
  fi
  K2_CASE_OK=1
}

k2_hub_view_cases() {
  local built view status reason sum app
  # the versions follow the built-in package, so that raising it needs no edit
  app="$(sed -n 's/^version = "\([0-9]*\)"$/\1/p' "$K2_PLUGIN/manifest.toml")"
  sum="$(sha256sum < "$BC_CONSOLE_BIN")"
  k2_life_setup view
  K2_CASE_OK=1
  k2_hub_merge "$K2_LIFE/merge"
  coproc K2_SERVE { BC_HUB_DIR="$K2_LIFE/a/hub" "$BC_CONSOLE_BIN" hub-local serve; }
  local serve="$K2_SERVE_PID"
  # A coproc's own descriptors are closed in subshells; copies are not.
  exec {K2_TO_HUB}>&"${K2_SERVE[1]}" {K2_FROM_HUB}<&"${K2_SERVE[0]}"
  eval "exec ${K2_SERVE[1]}>&-"
  k2_plugin_after_sync >/dev/null
  built="$(k2_view)"

  # The hub changes, but holds no package.
  printf 'notes\n' > "$K2_LIFE/merge/notes.md"
  k2_publish_change "k2 notes"
  status="$(k2_plugin_after_sync)"
  k2_view_wants "no package" "$status" app "$app"
  if [ "$(k2_view)" != "$built" ] || [ -n "$(k2_result plugin.reason "$status")" ]; then
    echo "k2 hub view: no package: the view or the reason changed: $status" >&2
    K2_CASE_OK=0
  fi
  k2_view_verdict "no package, the view stays"

  k2_publish_package $((app + 1)) 'local built = hub_widget_view
function hub_widget_view(room_id)
  local view = built(room_id)
  view.widgets[#view.widgets + 1] =
    { type = "MetricSpark", role = "metric", data = { values = { 1, 3, 2 }, label = "package" } }
  return view
end'
  status="$(k2_plugin_after_sync)"
  view="$(k2_view)"
  k2_view_wants "newer package" "$status" hub $((app + 1))
  if k2_has_widget "$built" MetricSpark || ! k2_has_widget "$view" MetricSpark; then
    echo "k2 hub view: newer package: the view does not show the package's widget: ${view:0:400}" >&2
    K2_CASE_OK=0
  fi
  if [ "$(sha256sum < "$BC_CONSOLE_BIN")" != "$sum" ]; then
    echo "k2 hub view: newer package: the console binary changed during the case" >&2
    K2_CASE_OK=0
  fi
  k2_view_verdict "newer package from git, same binary"

  # A package with an error in its code: what ran before keeps running.
  k2_publish_package $((app + 2)) 'this is not lua ('
  status="$(k2_plugin_after_sync)"
  reason="$(k2_result plugin.reason "$status")"
  k2_view_wants "broken package" "$status" hub $((app + 1))
  if [ "$(k2_view)" != "$view" ] || [[ "$reason" != *"version $((app + 2))"* ]]; then
    echo "k2 hub view: broken package: the view changed or the reason does not name it: '$reason'" >&2
    K2_CASE_OK=0
  fi
  k2_view_verdict "broken package, the view stays and the reason is named"

  exec {K2_TO_HUB}>&- {K2_FROM_HUB}<&-
  wait "$serve"
}
# END_K2_VIEW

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
  k2_two_devices
  k2_hub_view_cases
  [ "$K2_FAILED" = 0 ]
}

# Sourced by one_store.sh for the steps above; run only when executed.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then k2_main; fi
