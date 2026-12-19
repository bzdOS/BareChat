#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_NODE_RUN
# purpose: Test of run_unit.sh, node_run.sh, node_cmd.sh and a11y_bus.sh: the Linux scenario runner of the spare node.
# intent: The one rule: when a run's step ends, nothing the step started is left alive, while the shared test
#   server stays up. Offline part (always): run_unit.sh starts a service, not a scope, as the caller's user, with the
#   fleet's limits, carries the caller's environment into a clean service environment, deletes the environment file and
#   returns the command's exit status; node_run.sh keeps the old contract (refuses on the canary, on heat and under a
#   held run lock, writes GREEN only for a green scenario, ends with the GATE/REPEAT/SCENARIO line, keeps only the
#   newest SPARE_KEEP_RUNS runs on the node plus the pinned ones); node_cmd.sh run
#   starts it over SPARE_SSH and relays the GATE line; every D-Bus session of a step finds an accessibility bus of its
#   own through its session bus (two sessions of one step, as app instances A and B, never share one), served while the
#   session runs and gone after the step, and a bus the caller set is kept. Real part (needs `systemd-run` to start services for this user
#   without a prompt; set REQUIRE_SYSTEMD=1 to make its absence a failure instead of a printed skip): a daemon that a step
#   leaves behind is dead when the step's unit ends, a step that stops the shared server and restarts it in its own unit
#   leaves the server answering after the run (with the node's start.sh, which keeps its pid file in <dir>/run and
#   gives up on its short wait before the server binds), and the old `--scope` launch does leave the daemon (the
#   control that proves the check can fail). With AT-SPI installed: inside a user unit the stock accessibility bus
#   cannot start its registry (the control) and a11y_bus.sh's can. Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# context: FED_MUTATE=scope launches run_unit.sh's command in a scope again (the leak): the real part must turn red.
#   FED_MUTATE=system drops --user (the service would go to the system manager, which needs a polkit rule that
#   lets it become root): the offline part must turn red. FED_MUTATE=noa11y runs a step without a11y_bus.sh: the
#   offline part must turn red. FED_MUTATE=shared exports one accessibility bus for the whole step again (every app
#   instance and portal on one registry): the offline part must turn red. FED_MUTATE=fresh runs on the shared server
#   again (no server of the run's own): the offline part must turn red. FED_MUTATE=pidfile finds the server by TESTHS_DATA/hs.pid again: the real part must
#   turn red.
# END_TEST_NODE_RUN
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; hsunit="run-barechat-hs-test-$$"
cleanup() {
  systemctl stop "$hsunit.service" >/dev/null 2>&1
  [ ! -f "$T/hs/run/hs.pid" ] || kill "$(cat "$T/hs/run/hs.pid")" 2>/dev/null
  [ ! -f "$T/orphan.pid" ] || kill "$(cat "$T/orphan.pid")" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || fails="$fails ${1// /_}"; [ "$2" = "$3" ] || printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }
alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null && echo y || echo n; }

# the copy under test, with the deliberate defect of FED_MUTATE applied
C="$T/copy"; mkdir -p "$C"; cp "$here"/run_unit.sh "$here"/node_run.sh "$here"/node_cmd.sh "$here"/a11y_bus.sh "$here"/a11y_session_bus.py "$here"/fresh_accounts.py "$C/"
case "${FED_MUTATE:-}" in
  scope) sed -i 's|^"\${FR_SYSTEMD_RUN:-systemd-run}" "\${opts\[@\]}"|"${FR_SYSTEMD_RUN:-systemd-run}" --scope --quiet|' "$C/run_unit.sh" ;;
  system) sed -i 's|opts+=(--user --working-directory|opts+=(--working-directory|' "$C/run_unit.sh" ;;
  noa11y) sed -i 's| -- bash "\$here/a11y_bus.sh" bash "\$@"| -- bash "$@"|' "$C/node_run.sh" ;;
  shared) sed -i 's|^"\$@"$|export AT_SPI_BUS_ADDRESS="unix:path=$d/one"; "$@"|' "$C/a11y_bus.sh" ;;
  fresh) sed -i 's|"\${WL_FRESH_HS:-1}" = 1|"${WL_FRESH_HS:-0}" = 1|' "$C/node_run.sh" ;;
  pidfile) sed -i 's|^      pid="\$(ss -Hltnp.*|      pid="$(cat "$TESTHS_DATA/hs.pid" 2>/dev/null)"|' "$C/node_run.sh" ;;
esac
# the offline part needs no AT-SPI on the test host: the plain session bus configuration stands in (the real one is
# checked in the real part)
export FR_A11Y_CONF=/usr/share/dbus-1/session.conf

# ---- offline: systemd-run is a stub that records its arguments and starts the command in a clean environment, as a service does
cat > "$T/sdrun" <<'EOS'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SD_ARGS"
while [ "$1" != bash ]; do shift; done
exec env -i PATH=/usr/bin:/bin "$@"
EOS
chmod +x "$T/sdrun"
printf '%s\n' '#!/usr/bin/env bash' 'echo "${LINGER:-yes}"' > "$T/lctl"; chmod +x "$T/lctl"
export SD_ARGS="$T/sd.args" TMPDIR="$T" FR_LOGINCTL="$T/lctl"
RU="bash $C/run_unit.sh"
out="$(ZZ_VALUE='a b"c' FR_SYSTEMD_RUN="$T/sdrun" $RU -- bash -c 'echo "[$ZZ_VALUE]"')"
chk "run_unit carries the caller's environment into the service" "$out" '[a b"c]'
args="$(cat "$SD_ARGS")"
chk "run_unit starts a service and waits for it" "$(case " $args " in *"--wait"*"--pipe"*) echo y;; *) echo n;; esac)" y
chk "run_unit does not use a scope" "$(case "$args" in *--scope*) echo y;; *) echo n;; esac)" n
chk "run_unit puts the service in the caller's own user manager" "$(case " $args " in *" --user "*) echo y;; *) echo n;; esac)" y
chk "run_unit names no other user: the service runs as the caller" "$(case "$args" in *--uid*|*--gid*) echo y;; *) echo n;; esac)" n
chk "run_unit starts in the caller's directory" "$(case "$args" in *"--working-directory=$PWD "*) echo y;; *) echo n;; esac)" y
chk "run_unit sets the fleet limits" "$(case "$args" in *"MemoryMax=6G"*"Nice=19"*) echo y;; *) echo n;; esac)" y
chk "run_unit collects the unit afterwards" "$(case "$args" in *--collect*) echo y;; *) echo n;; esac)" y
chk "run_unit leaves no environment file behind" "$(ls "$T" | grep -c '^run_unit-env')" 0
FR_SYSTEMD_RUN="$T/sdrun" $RU -- bash -c 'exit 3'; chk "run_unit returns the command's exit status" "$?" 3
FR_SYSTEMD_RUN="$T/sdrun" $RU --unit barechat-x -- true 2>/dev/null; chk "run_unit refuses a unit name outside run-*" "$?" 2
: > "$SD_ARGS"; FR_SYSTEMD_RUN="$T/sdrun" $RU --unit run-x --detach --mem 2G -- true
args="$(cat "$SD_ARGS")"
chk "a detached unit does not wait" "$(case "$args" in *--wait*) echo y;; *) echo n;; esac)" n
chk "a detached unit has its name and limit" "$(case "$args" in *"MemoryMax=2G"*"--unit=run-x"*) echo y;; *) echo n;; esac)" y
: > "$SD_ARGS"; LINGER=no FR_SYSTEMD_RUN="$T/sdrun" $RU --unit run-x --detach -- true 2>/dev/null; chk "a detached user service is refused where the user has no lingering" "$?" 1
chk "...and nothing was started" "$(wc -c < "$SD_ARGS" | tr -d ' ')" 0
if [ "$(id -u)" = 0 ]; then
  : > "$SD_ARGS"; FR_SYSTEMD_RUN="$T/sdrun" $RU --as nobody -- true; args="$(cat "$SD_ARGS")"
  chk "root's --as goes to the system manager as that user" "$(case " $args " in *" --user "*) echo n;; *"--uid=nobody --gid="*) echo y;; *) echo n;; esac)" y
else
  FR_SYSTEMD_RUN="$T/sdrun" $RU --as root -- true 2>/dev/null; chk "run_unit refuses --as for anybody but root" "$?" 2
fi

# ---- offline: node_run.sh on a fake node
node="$T/node"; s8=0123abcd
mkdir -p "$node/store/$s8" "$node/src/wl-scn-src-$s8/tool/linux" "$node/runs" "$node/src/wl-scn-src-$s8/tool/scenario"
# the fake scenario starts two app sessions (as instances A and B): each records the accessibility bus an app of it
# would use (AT_SPI_BUS_ADDRESS, else org.a11y.Bus.GetAddress of its session bus) and whether that bus answers
cat > "$node/src/wl-scn-src-$s8/tool/linux/wl_scenario.sh" <<'EOS'
#!/usr/bin/env bash
d="$WL_OUT/scn-fake"; mkdir -p "$d"; : > "$d/steps.tsv"
for i in 1 2; do
  dbus-run-session -- bash -c 'a="${AT_SPI_BUS_ADDRESS:-$(dbus-send --session --print-reply=literal --dest=org.a11y.Bus /org/a11y/bus org.a11y.Bus.GetAddress 2>/dev/null | tr -d " ")}"
    echo "$a" > "$1/a11y.addr$2"
    dbus-send --bus="${a:-unix:path=/nonexistent}" --print-reply --dest=org.freedesktop.DBus / org.freedesktop.DBus.ListNames >/dev/null 2>&1 && echo y > "$1/a11y.ok$2"' _ "$d" "$i" 2>/dev/null
done
if [ -f "$FAKE_RED" ]; then echo "SCENARIO: FAIL step=x table=$d/steps.tsv"; exit 1; fi
echo "SCENARIO: OK table=$d/steps.tsv"
EOS
export SPARE_STORE="$node/store" SPARE_SRC_ROOT="$node/src" SPARE_RUNS="$node/runs" SPARE_PIN_FILE="$T/no-pins" FR_SYSTEMD_RUN="$T/sdrun" \
  FR_SAMPLE=1 FR_CANARY="$T/no-canary" FR_TEMP_CMD="echo 40" FAKE_RED="$T/red" WL_GATES=1 WL_R_N=3
NR="bash $C/node_run.sh"
out="$($NR $s8 2>/dev/null)"; rc=$?
chk "node_run green rc" "$rc" 0
chk "node_run ends with the GATE line" "$(printf '%s\n' "$out" | tail -1)" "GATE=1 REPEAT=3 SCENARIO=OK table=$node/runs/scn-fake/steps.tsv"
chk "node_run writes GREEN for a green scenario" "$(cat "$node/store/GREEN" 2>/dev/null)" "$s8"
chk "node_run keeps the run's sampler" "$([ -f "$node/runs/scn-fake/sampler.tsv" ] && echo y)" y
a1="$(cat "$node/runs/scn-fake/a11y.addr1" 2>/dev/null)"; a2="$(cat "$node/runs/scn-fake/a11y.addr2" 2>/dev/null)"
chk "a step's session finds an accessibility bus of its own through its session bus" "$(case "$a1" in unix:path=*/a11y-session-*) echo y;; *) echo n;; esac)" y
chk "...served by a daemon while the session runs" "$(cat "$node/runs/scn-fake/a11y.ok1" 2>/dev/null)" y
chk "...that is gone after the step" "$(dbus-send --bus="${a1:-unix:path=/nonexistent}" --print-reply --dest=org.freedesktop.DBus / org.freedesktop.DBus.ListNames >/dev/null 2>&1 && echo y || echo n)" n
chk "two sessions of one step (app instances A and B) do not share an accessibility bus" "$([ -n "$a1" ] && [ -n "$a2" ] && [ "$a1" != "$a2" ] && echo y || echo n)" y
chk "a11y_bus keeps a bus the caller set" "$(AT_SPI_BUS_ADDRESS=unix:path=/x bash "$C/a11y_bus.sh" bash -c 'echo "$AT_SPI_BUS_ADDRESS"')" unix:path=/x
bash "$C/a11y_bus.sh" bash -c 'exit 4'; chk "a11y_bus returns the command's exit status" "$?" 4
rm -f "$node/store/GREEN"; : > "$T/red"
out="$($NR $s8 2>/dev/null)"; rc=$?
chk "node_run red rc" "$rc" 1
chk "node_run writes no GREEN for a red scenario" "$([ -e "$node/store/GREEN" ] && echo y || echo n)" n
rm -f "$T/red"
: > "$T/canary"; FR_CANARY="$T/canary" $NR $s8 >/dev/null 2>&1; chk "node_run refuses on the power canary" "$?" 2
FR_TEMP_CMD="echo 95" $NR $s8 >/dev/null 2>&1; chk "node_run refuses on heat" "$?" 2
exec 8>"$node/runs/.run.lock"; flock -n 8
$NR $s8 >/dev/null 2>&1; chk "node_run refuses under a held run lock" "$?" 2
exec 8>&-
$NR 1234 >/dev/null 2>&1; chk "node_run refuses a bad sha8" "$?" 2
# retention: seven old runs (one pinned) and the run that ends now; SPARE_KEEP_RUNS=3 leaves the current run, the two
# newest old ones and the pinned one
for i in 1 2 3 4 5 6 7; do mkdir -p "$node/runs/scn-20200101-00000$i"; done
printf 'scn-20200101-000001\n' > "$T/pins"
SPARE_KEEP_RUNS=3 SPARE_PIN_FILE="$T/pins" $NR $s8 >/dev/null 2>&1
chk "node_run keeps only the newest SPARE_KEEP_RUNS runs on the node" "$(ls -1 "$node/runs" | grep '^scn-' | tr '\n' ' ')" \
  "scn-20200101-000001 scn-20200101-000006 scn-20200101-000007 scn-fake "

# ---- offline: each run gets a server of its own (fresh stand section of node_run.sh)
# the fake server: a symlink to python3 (so stop.sh's exe check holds) that sitecustomize turns into a server with the
# registration-token gate of matrix-hs (401 + session, then the token read from the file at request time, truncated)
mkdir -p "$T/fakesite"; ln -s "$(readlink -f "$(command -v python3)")" "$T/fakehs"
cat > "$T/fakesite/sitecustomize.py" <<'EOS'
import os, sys
if os.path.basename(sys.executable) == "fakehs":
    import json, http.server
    host, port = os.environ["MATRIX_HS_LISTEN"].rsplit(":", 1)
    data = os.environ["MATRIX_HS_DATA_DIR"]; tokf = os.environ.get("MATRIX_HS_REGISTRATION_TOKEN_FILE", "")
    class H(http.server.BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def reply(self, code, obj):
            b = json.dumps(obj).encode(); self.send_response(code)
            self.send_header("Content-Type", "application/json"); self.send_header("Content-Length", str(len(b)))
            self.end_headers(); self.wfile.write(b)
        def do_GET(self):
            self.reply(200, {"versions": ["v1.1"]}) if self.path == "/_matrix/client/versions" else self.reply(404, {})
        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
            auth = body.get("auth")
            if not auth: return self.reply(401, {"session": "s1", "flows": [{"stages": ["m.login.registration_token"]}]})
            tok = open(tokf).read().strip() if tokf and os.path.exists(tokf) else ""
            if auth.get("type") != "m.login.registration_token" or not tok or auth.get("token") != tok:
                return self.reply(403, {"errcode": "M_FORBIDDEN"})
            open(tokf, "w").close()
            with open(os.path.join(data, "users.txt"), "a") as f: f.write(body["username"] + "\n")
            self.reply(200, {"user_id": "@" + body["username"] + ":localhost"})
    print("fake matrix-hs listening", flush=True)
    http.server.HTTPServer((host, int(port)), H).serve_forever()
EOS
f8=f00dcafe
mkdir -p "$node/store/$f8" "$node/src/wl-scn-src-$f8/tool/linux/tesths"
cp "$here/../linux/tesths/start.sh" "$here/../linux/tesths/stop.sh" "$node/src/wl-scn-src-$f8/tool/linux/tesths/"
# the fake scenario records what it was given: the server, the accounts, the server's own registrations
cat > "$node/src/wl-scn-src-$f8/tool/linux/wl_scenario.sh" <<'EOS'
#!/usr/bin/env bash
d="$WL_OUT/scn-fresh-$WL_USER_A"; mkdir -p "$d"; : > "$d/steps.tsv"
curl -sf --noproxy '*' "$WL_HS_URL/_matrix/client/versions" >/dev/null && echo y > "$d/hs.ok"
echo "$WL_HS_URL" > "$d/url"; echo "$TESTHS_DATA" > "$d/data"; echo "$WL_USER_A $WL_USER_B" > "$d/users"
grep -c '^bc_lin_[0-9a-f]*=.' "$WL_ACCOUNTS" > "$d/acc.n"; cut -d= -f2- "$WL_ACCOUNTS" > "$d/pw"; grep -c . "$TESTHS_DATA/users.txt" > "$d/reg.n"
echo "SCENARIO: OK table=$d/steps.tsv"
EOS
fresh_run() { WL_FRESH_ROOT="$T" PYTHONPATH="$T/fakesite" TESTHS_BIN="$T/fakehs" WL_SERVER_NAME=localhost WL_HS_WAIT=10 WL_HS_URL=http://127.0.0.1:9 \
  WL_HS_DIR="$T/no-shared" FR_HS_UNIT="$hsunit" $NR $f8 2>"$T/fresh.err"; }
out="$(fresh_run)"; rc=$?
[ "$rc" = 0 ] || sed 's/^/fresh: /' "$T/fresh.err" >&2
chk "fresh: node_run green rc" "$rc" 0
r1="$(ls -d "$node"/runs/scn-fresh-* 2>/dev/null | head -1)"
chk "fresh: the scenario's server answers during the run" "$(cat "$r1/hs.ok" 2>/dev/null)" y
chk "fresh: it is not the shared server of the env file" "$(case "$(cat "$r1/url" 2>/dev/null)" in http://127.0.0.1:9|'') echo n;; *) echo y;; esac)" y
chk "fresh: two accounts in the run's credentials file" "$(cat "$r1/acc.n" 2>/dev/null)" 2
chk "fresh: both registered on the run's server through the token gate" "$(cat "$r1/reg.n" 2>/dev/null)" 2
chk "fresh: the run's server is down after the run" "$(curl -sf --noproxy '*' "$(cat "$r1/url" 2>/dev/null)/_matrix/client/versions" >/dev/null 2>&1 && echo y || echo n)" n
chk "fresh: the run's server directory is gone after the run" "$([ -n "$(cat "$r1/data" 2>/dev/null)" ] && [ ! -e "$(cat "$r1/data")" ] && echo y || echo n)" y
chk "fresh: the server's log stays with the run" "$(grep -c 'fake matrix-hs listening' "$r1/hs.log" 2>/dev/null)" 1
chk "fresh: no password reaches the output" "$(printf '%s\n' "$out" | cat - "$T/fresh.err" | grep -cFf "$r1/pw")" 0
rm -f "$node/runs/.run.lock"; fresh_run >/dev/null; r2="$(ls -d "$node"/runs/scn-fresh-* | grep -v "^$r1\$" | head -1)"
chk "fresh: the next run starts from nothing (new accounts, one registration each)" "$([ -n "$r2" ] && [ "$(cat "$r2/users")" != "$(cat "$r1/users")" ] && cat "$r2/reg.n")" 2
printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$T/badhs"; chmod +x "$T/badhs"
out="$(WL_FRESH_ROOT="$T" TESTHS_BIN="$T/badhs" WL_HS_WAIT=2 $NR $f8 2>/dev/null)"; rc=$?
chk "fresh: a server that cannot start fails the run by name" "$rc:$(case "$out" in *"SCENARIO=FAIL step=fresh_stand"*) echo y;; *) echo n;; esac)" 1:y
chk "fresh: and leaves no server directory" "$(ls -d "$T"/bc-run-hs.* 2>/dev/null | wc -l)" 0

# ---- offline: node_cmd.sh run over a fake ssh
R="$T/repo"; mkdir -p "$R/tool/scenario"; cp "$C"/*.sh "$R/tool/scenario/"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
git -c init.defaultBranch=master init -q "$R"; git -C "$R" add -A; git -C "$R" commit -q -m a
full="$(git -C "$R" rev-parse HEAD)"; n8="${full:0:8}"
mkdir -p "$node/store/$n8" "$node/src/wl-scn-src-$n8/tool/linux" "$node/src/wl-scn-src-$n8/tool/scenario"
cp "$node/src/wl-scn-src-$s8/tool/linux/wl_scenario.sh" "$node/src/wl-scn-src-$n8/tool/linux/"; cp "$C"/run_unit.sh "$C"/node_run.sh "$C"/a11y_bus.sh "$C"/a11y_session_bus.py "$node/src/wl-scn-src-$n8/tool/scenario/"
printf '%s\n' 'exec sh -c "$1"' > "$T/fakessh"
export SPARE_SSH="bash $T/fakessh"
out="$(bash "$R/tool/scenario/node_cmd.sh" run "$full" 2>"$T/cmd.err")"; rc=$?
[ "$rc" = 0 ] || sed 's/^/node_cmd: /' "$T/cmd.err" >&2
chk "node_cmd run rc" "$rc" 0
chk "node_cmd run prints the node's GATE line" "$out" "GATE=1 REPEAT=3 SCENARIO=OK table=$node/runs/scn-fake/steps.tsv"
rm -rf "$node/store/$n8"; bash "$R/tool/scenario/node_cmd.sh" run "$full" >/dev/null 2>&1; chk "node_cmd run refuses a build that is not pushed" "$([ $? != 0 ] && echo y)" y
bash "$R/tool/scenario/node_cmd.sh" bogus >/dev/null 2>&1; chk "node_cmd refuses an unknown verb" "$?" 2

# ---- real systemd
unset FR_SYSTEMD_RUN FR_LOGINCTL
sdok=n; sdwhy="systemd-run is not there"
if command -v systemd-run >/dev/null 2>&1; then
  sdwhy="$(id -un) has no systemd user manager to start a service in"
  export XDG_RUNTIME_DIR="/run/user/$(id -u)" DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
  timeout 30 systemd-run --user --wait --collect --pipe --quiet true >/dev/null 2>&1 && sdok=y
  [ "$("${FR_LOGINCTL:-loginctl}" show-user "$(id -u)" -p Linger --value 2>/dev/null)" = yes ] || { sdok=n; sdwhy="$(id -un) has no lingering (loginctl enable-linger), a detached service would die with the login"; }
fi
if [ "$sdok" = y ]; then
  # a step that leaves a daemon behind (as gvfs leaves wsdd)
  daemon='setsid sleep 600 </dev/null >/dev/null 2>&1 & echo $! > "$1"'
  bash "$C/run_unit.sh" -- bash -c "$daemon" _ "$T/orphan.pid"; chk "real: a step's service ends rc" "$?" 0
  chk "real: the daemon a step left behind is dead when the step ends" "$(alive "$(cat "$T/orphan.pid")")" n
  chk "real: the step runs as the caller, not as root" "$(bash "$C/run_unit.sh" -- id -un)" "$(id -un)"
  chk "real: the step is held to 6 GB" "$(bash "$C/run_unit.sh" -- bash -c 'cat /sys/fs/cgroup$(cut -d: -f3 /proc/self/cgroup)/memory.max')" 6442450944
  # the control: the old scope launch leaves it, so the check above can fail
  systemd-run --scope --quiet bash -c "$daemon" _ "$T/orphan2.pid" 2>/dev/null
  o2="$(cat "$T/orphan2.pid" 2>/dev/null)"
  chk "real control: a scope leaves the daemon alive (the leak this fixes)" "$(alive "$o2")" y
  [ -z "$o2" ] || kill "$o2" 2>/dev/null
  # the shared server: down at the start, brought back by node_run, survives the step that stops and restarts it
  # the server as the spare node has it: start.sh keeps the pid in <dir>/run (not in TESTHS_DATA) and gives up on its
  # short wait (here 1 s) before the server binds (here after 3 s)
  mkdir -p "$T/hs/www/_matrix/client" "$T/hs/data" "$T/hs/run"; : > "$T/hs/www/_matrix/client/versions"
  port="$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')"
  cat > "$T/hs/start.sh" <<EOS
#!/usr/bin/env bash
setsid nohup bash -c 'sleep 3; exec python3 -m http.server $port --bind 127.0.0.1 --directory "$T/hs/www"' >/dev/null 2>&1 </dev/null &
echo \$! > "$T/hs/run/hs.pid"
for _ in \$(seq 10); do curl -sf --noproxy '*' "http://127.0.0.1:$port/_matrix/client/versions" >/dev/null && exit 0; sleep 0.1; done
echo "no answer on $port after 1s" >&2; exit 1
EOS
  chmod +x "$T/hs/start.sh"
  printf '%s\n' '#!/usr/bin/env bash' \
    'd="$WL_OUT/scn-fake"; mkdir -p "$d"; : > "$d/steps.tsv"' \
    'kill "$(cat "$WL_HS_DIR/run/hs.pid")"; sleep 1; "$WL_HS_DIR/start.sh"; sleep 4   # a net_down step and its restart' \
    'setsid sleep 600 </dev/null >/dev/null 2>&1 & echo $! > "$ORPHAN_FILE"' \
    'echo "SCENARIO: OK table=$d/steps.tsv"' > "$node/src/wl-scn-src-$s8/tool/linux/wl_scenario.sh"
  export WL_FRESH_HS=0 WL_HS_URL="http://127.0.0.1:$port" WL_HS_DIR="$T/hs" TESTHS_BIN=/usr/bin/python3 TESTHS_DATA="$T/hs/data" WL_HS_USER="$(id -un)" FR_HS_UNIT="$hsunit" ORPHAN_FILE="$T/orphan.pid" WL_HS_WAIT=5
  rm -f "$T/orphan.pid"
  out="$(timeout 120 bash "$C/node_run.sh" $s8 2>"$T/real.err")"; rc=$?
  [ "$rc" = 0 ] || sed 's/^/node_run: /' "$T/real.err" >&2
  chk "real: node_run green rc" "$rc" 0
  chk "real: the daemon of the scenario's step is dead after the run" "$(alive "$(cat "$T/orphan.pid" 2>/dev/null)")" n
  sleep 7   # past WL_HS_WAIT: a unit that did not find its server has ended by now and taken the server with it
  chk "real: the shared server answers after the run" "$(curl -sf --noproxy '*' "$WL_HS_URL/_matrix/client/versions" >/dev/null && echo y || echo n)" y
  chk "real: the shared server is a unit of its own" "$(systemctl $([ "$(id -u)" = 0 ] || echo --user) is-active "$hsunit.service" 2>/dev/null)" active
  [ "$(grep -c "does not answer" "$T/real.err")" = 0 ] || sed "s/^/node_run: /" "$T/real.err" >&2
  chk "real: the run left no failure text" "$(grep -c 'does not answer' "$T/real.err")" 0
  # the accessibility bus inside a user unit: the stock one cannot start its registry, a11y_bus.sh's can
  probe='import gi; gi.require_version("Atspi","2.0"); from gi.repository import Atspi; print("apps", Atspi.get_desktop(0).get_child_count())'
  if [ -f /usr/share/defaults/at-spi2/accessibility.conf ] && python3 -c 'import gi; gi.require_version("Atspi","2.0")' 2>/dev/null; then
    unset FR_A11Y_CONF AT_SPI_BUS_ADDRESS
    got="$(bash "$C/run_unit.sh" -- timeout 40 dbus-run-session -- python3 -c "$probe" 2>&1)"
    chk "real control: the stock accessibility bus has no registry inside a user unit" "$(case "$got" in *"apps 0"*) echo y;; *) echo n;; esac)" n
    got="$(bash "$C/run_unit.sh" -- bash "$C/a11y_bus.sh" timeout 40 dbus-run-session -- python3 -c "$probe" 2>&1)"
    [ "${got##*$'\n'}" = "apps 0" ] || printf 'a11y: %s\n' "$got" >&2
    chk "real: a11y_bus.sh's bus starts the registry inside a user unit" "$(case "$got" in *"apps 0"*) echo y;; *) echo n;; esac)" y
  else
    echo "SKIP real accessibility part: no AT-SPI here" >&2
  fi
else
  echo "SKIP real systemd part: $sdwhy" >&2
  [ "${REQUIRE_SYSTEMD:-0}" != 1 ] || { total=$((total+1)); fails="$fails real_systemd_part_skipped"; }
fi
if [ -z "$fails" ]; then echo "TEST: OK $total/$total$([ "$sdok" = y ] || echo ' (real systemd part skipped)')"; exit 0; fi
echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1
