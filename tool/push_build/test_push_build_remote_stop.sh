#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_PUSH_BUILD_REMOTE_STOP
# purpose: A Linux lane killed by push_build (superseded or stopped run) takes its run on the spare node with it.
# intent: The fake ssh behaves as ssh does: the remote command lives in a session of its own, outside the client's
#   process tree, and only its stdin reaches it, at EOF when the client is gone. The test kills the client's whole
#   process tree (what kill_tree does) in the middle of a step and requires that node_run.sh ends, the step's unit
#   is stopped and the node's run lock is free. systemd-run and systemctl are stubs: no unit, no node is touched.
# context: Usage: bash tool/push_build/test_push_build_remote_stop.sh; prints `TEST: OK n/n` or `TEST: FAIL ...`.
# END_TEST_PUSH_BUILD_REMOTE_STOP
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
T="$(mktemp -d)"
ours() { local f; for f in "$T"/*.pid; do [ -f "$f" ] && kill -KILL -- "-$(cat "$f")" 2>/dev/null; done; }
trap 'ours; rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
gone() { [ ! -e "/proc/$1" ] || grep -q '^State:[[:space:]]*Z' "/proc/$1/status" 2>/dev/null; }
wait_for() { local i; for i in $(seq 100); do "$@" && return 0; sleep 0.1; done; return 1; }

R="$T/repo"; node="$T/node"; mkdir -p "$R/tool/scenario" "$node/runs"
cp "$root"/tool/scenario/{node_cmd.sh,node_run.sh,run_unit.sh,a11y_bus.sh} "$R/tool/scenario/"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git -c init.defaultBranch=master init -q "$R"; git -C "$R" add -A; git -C "$R" commit -q -m a
full="$(git -C "$R" rev-parse HEAD)"; s8="${full:0:8}"
src="$node/src/wl-scn-src-$s8/tool"; mkdir -p "$node/store/$s8" "$src/linux" "$src/scenario"
cp "$R"/tool/scenario/*.sh "$src/scenario/"
# the step: says it has started, then runs long; `a11y_bus.sh` is replaced by a plain pass-through
printf '%s\n' '#!/usr/bin/env bash' 'exec "$@"' > "$src/scenario/a11y_bus.sh"
printf '%s\n' 'echo $BASHPID > "$STEP_STARTED"' 'sleep "${STEP_SECONDS:-60}"' 'echo "SCENARIO: OK table=/nonexistent/steps.tsv"' > "$src/linux/wl_scenario.sh"
# systemd-run: the unit is a session of its own, its pid kept under the unit's name; systemctl stop ends it
cat > "$T/sdrun" <<'EOS'
#!/usr/bin/env bash
u=unnamed; for a in "$@"; do case "$a" in --unit=*) u="${a#--unit=}" ;; esac; done
while [ "$1" != bash ]; do shift; done
setsid "$@" & p=$!
echo "$p" > "$UNITS/$u.pid"
wait "$p"
EOS
cat > "$T/sctl" <<'EOS'
#!/usr/bin/env bash
for a in "$@"; do case "$a" in *.service) for f in "$UNITS"/${a%.service}.pid; do [ -f "$f" ] && kill -TERM -- "-$(cat "$f")" 2>/dev/null; done ;; esac; done
exit 0
EOS
# ssh: the command starts in a new session, detached from the client's tree, reading a pipe the client feeds
cat > "$T/fakessh" <<'EOS'
#!/usr/bin/env bash
case "$1" in "test -d"*) exec sh -c "$1" ;; esac
p="$T/ssh.$$"; mkfifo "$p.in"
( setsid sh -c 'echo $$ > "$1.pid"; sh -c "$2" < "$1.in"; echo $? > "$1.rc"' _ "$p" "$1" & )
cat > "$p.in" <&0 &
feed=$!
while [ ! -e "$p.rc" ]; do sleep 0.1; done
kill "$feed" 2>/dev/null
exit "$(cat "$p.rc")"
EOS
chmod +x "$T/sdrun" "$T/sctl"; : > "$T/env"
export T UNITS="$T" STEP_STARTED="$T/started" TMPDIR="$T"
export SPARE_SSH="bash $T/fakessh" SPARE_STORE="$node/store" SPARE_SRC_ROOT="$node/src" SPARE_RUNS="$node/runs"
export FR_ENV_FILE="$T/env"
printf '%s\n' "export FR_SYSTEMD_RUN='$T/sdrun' FR_SYSTEMCTL='$T/sctl' FR_CANARY='$T/no-canary' FR_TEMP_CMD='echo 40' FR_SAMPLE=1 \
STEP_STARTED='$T/started' UNITS='$T' TMPDIR='$T' SPARE_PIN_FILE='$T/no-pins' STEP_SECONDS=\"\${STEP_SECONDS:-60}\"" > "$T/env"
locked() { ! flock -n "$node/runs/.run.lock" true; }
tree() { local p c; for p in "$@"; do echo "$p"; for c in $(pgrep -P "$p" 2>/dev/null); do tree "$c"; done; done; }

# a run that nobody kills ends green: an open, silent stdin does not stop it
echo 'export STEP_SECONDS=2' >> "$T/env"
out="$(timeout 60 bash "$R/tool/scenario/node_cmd.sh" run "$full" 2>"$T/cmd.err" </dev/null)"; rc=$?
[ "$rc" = 0 ] || sed 's/^/node_cmd: /' "$T/cmd.err" >&2
chk "an undisturbed run ends green even with the caller's stdin at /dev/null" "$rc:${out%% table=*}" "0:GATE=1 REPEAT=20 SCENARIO=OK"

echo 'export STEP_SECONDS=60' >> "$T/env"; rm -f "$T/started"
bash "$R/tool/scenario/node_cmd.sh" run "$full" >/dev/null 2>&1 </dev/null & client=$!
wait_for test -s "$T/started"; chk "the step started on the node" "$?" 0
step="$(cat "$T/started" 2>/dev/null)"
chk "the run holds the node's lock" "$(locked && echo y)" y
kill -TERM $(tree "$client") 2>/dev/null; wait "$client" 2>/dev/null
wait_for gone "${step:-0}"; chk "the killed lane's step on the node is stopped" "$?" 0
wait_for eval '! locked'; chk "the node's run lock is free for the next run" "$?" 0

if [ -n "$fails" ]; then echo "TEST: FAIL $(wc -w <<<"$fails") of $total:$fails"; exit 1; fi
echo "TEST: OK $total/$total"
