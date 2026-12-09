#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_SPARE_NODE
# purpose: Offline test of spare_node.sh and spare_node_run.sh: no ssh, no node. The "node" is a set of
#   temporary directories and SPARE_SSH is a stub that runs the remote command locally.
# intent: Checks that push puts a build with BASE.txt and MANIFEST on the node together with the
#   scenario sources and the launcher, refuses a build whose MANIFEST does not match on the node,
#   refuses a sha that is not HEAD, keeps only the new, the previous and the last green build and
#   prints `removed: name, sha, reason` for the rest, that pull fetches the whole scn directory and
#   keeps the last 5, and that spare_node_run.sh refuses on the canary and on heat, writes GREEN and
#   ends with the GATE/REPEAT/SCENARIO line. Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# context: FED_MUTATE=manifest|retention|prune|run applies one deliberate defect to the copy of
#   spare_node.sh under test (the check removed); the test must then turn red.
# END_TEST_SPARE_NODE
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || fails="$fails ${1// /_}"; [ "$2" = "$3" ] || printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

R="$T/repo"; mkdir -p "$R/tool/linux" "$T/node/store" "$T/node/src" "$T/node/runs" "$T/pull" "$T/bundle/lib"
git -c init.defaultBranch=master init -q "$R"
printf 'name: x\nversion: 1.0.0+1\n' > "$R/pubspec.yaml"
cp "$here"/build.sh "$here"/spare_node.sh "$here"/spare_node_run.sh "$R/tool/linux/"
mkdir -p "$R/scripts"; cp "$here/../../scripts/build_guard.sh" "$R/scripts/"
printf 'scenario\n' > "$R/tool/linux/wl_scenario.sh"
mkdir -p "$R/tool/showcase"; printf 'seed\n' > "$R/tool/showcase/seed.py"
mkdir -p "$R/tool/scenario"; printf 'steps\n' > "$R/tool/scenario/media_steps.json"; printf 'stub\n' > "$R/tool/scenario/agent_stub.py"
mkdir -p "$R/schema"; printf 'tokens\n' > "$R/schema/design_tokens.xml"
mkdir -p "$R/lib/l10n"; printf 'arb-en\n' > "$R/lib/l10n/intl_en.arb"; printf 'arb-ru\n' > "$R/lib/l10n/intl_ru.arb"
printf 'accounts\n' > "$R/scripts/stand_accounts.sh"; printf 'leftover\n' > "$R/scripts/leftover_check.py"
case "${FED_MUTATE:-}" in
  manifest) sed -i '/sha256sum -c --quiet/,/not kept/d' "$R/tool/linux/spare_node.sh" ;;
  retention) sed -i 's|  rm -rf -- "\$store/\$d" "\$srcroot/wl-scn-src-\$d"||' "$R/tool/linux/spare_node.sh" ;;
  run) sed -i '/no GATE= line from the node/d' "$R/tool/linux/spare_node.sh" ;;
  pin) sed -i '/kept (pinned)/d' "$R/tool/linux/spare_node.sh" ;;
  consolerun) sed -i '/WL_CONSOLE_BIN="\$STORE/d' "$R/tool/linux/spare_node_run.sh" ;;
  prune) sed -i 's|rm -rf -- "\${PULL_DIR:?}/\$d"; ||' "$R/tool/linux/spare_node.sh" ;;
esac
printf 'x' > "$T/bundle/lib/libx.so"
# the bundle needs an executable barechat: a copy of a system binary keeps its mode
cp /bin/true "$T/bundle/barechat"
cat > "$T/fakessh" <<EOS
cmd="\$1"
if [ -f "$T/tamper" ] && case "\$cmd" in *"sha256sum -c"*) true;; *) false;; esac; then
  d="\$(printf '%s' "\$cmd" | sed -n "s/^cd '\\([^']*\\)'.*/\\1/p")"; echo junk >> "\$d/lib/libx.so"
fi
# a test may have a run take the node lock right when retention starts
if [ -f "$T/lock_on_retain" ] && case "\$cmd" in *"bash -s"*) true;; *) false;; esac; then
  rm -f "$T/lock_on_retain"; mkdir -p "$T/node/runs"; flock "$T/node/runs/.run.lock" sleep 2 & for _ in \$(seq 60); do flock -n "$T/node/runs/.run.lock" true || break; sleep 0.05; done
fi
# a real ssh does not carry the caller's environment over: only what the remote command line sets arrives
exec env -u WL_MEDIA -u WL_MEDIA_LARGE -u WL_AGENT sh -c "\$cmd"
EOS
export SPARE_SSH="bash $T/fakessh" SPARE_BUNDLE="$T/bundle" SPARE_STORE="$T/node/store" SPARE_SRC_ROOT="$T/node/src" \
  SPARE_RUNS="$T/node/runs" SPARE_PULL_DIR="$T/pull"
F="$R/tool/linux/spare_node.sh"
commit() { printf '%s\n' "$1" > "$R/c.txt"; git -C "$R" add -A; git -C "$R" commit -q -m "$1"; git -C "$R" rev-parse HEAD; }
push() { bash "$F" push "$1" 2>"$T/err"; local r=$?; cat "$T/err" >&2; return $r; }

A="$(commit a)"; A8="${A:0:8}"
out="$(push "$A")"; rc=$?
chk "push A rc" "$rc" 0
chk "build on node" "$([ -f "$T/node/store/$A8/BASE.txt" ] && [ -f "$T/node/store/$A8/MANIFEST.sha256" ] && echo y)" y
chk "BASE.txt has the full sha" "$(grep -c "^commit:  $A" "$T/node/store/$A8/BASE.txt")" 1
chk "scenario sources on node" "$(cat "$T/node/src/wl-scn-src-$A8/tool/linux/wl_scenario.sh" 2>/dev/null)" scenario
chk "design tokens (read by the pixel checks via token_hex.py) are on node" "$(cat "$T/node/src/wl-scn-src-$A8/schema/design_tokens.xml" 2>/dev/null)" tokens
chk "app strings every UI needle is built from (l10n_needle.py reads lib/l10n) are on node" "$(cat "$T/node/src/wl-scn-src-$A8/lib/l10n/intl_en.arb" "$T/node/src/wl-scn-src-$A8/lib/l10n/intl_ru.arb" 2>/dev/null | tr '\n' ' ')" "arb-en arb-ru "
chk "scripts the scenario calls are on node" "$(cat "$T/node/src/wl-scn-src-$A8/scripts/stand_accounts.sh" "$T/node/src/wl-scn-src-$A8/scripts/leftover_check.py" 2>/dev/null | tr '\n' ' ')" "accounts leftover "
# a push does not replace a build while a run holds the node lock
mkdir -p "$T/node/runs"; : > "$T/node/store/$A8/in-use"
flock "$T/node/runs/.run.lock" sleep 2 & holder=$!; for _ in $(seq 60); do flock -n "$T/node/runs/.run.lock" true || break; sleep 0.05; done
SPARE_PUSH_LOCK_WAIT=1 push "$A" >/dev/null 2>&1; chk "push under a held run lock fails" "$([ $? != 0 ] && echo y)" y
chk "the running build stays in place" "$([ -f "$T/node/store/$A8/in-use" ] && echo y)" y
wait $holder; push "$A" >/dev/null 2>&1; chk "push after the run rc" "$?" 0
chk "push after the run replaces the build" "$([ -f "$T/node/store/$A8/in-use" ] && echo y || echo n)" n
chk "shared scenario tables and stubs on node (wl_media.py and the agent steps read ../scenario)" "$(cat "$T/node/src/wl-scn-src-$A8/tool/scenario/media_steps.json" "$T/node/src/wl-scn-src-$A8/tool/scenario/agent_stub.py" 2>/dev/null | tr '\n' ' ')" "steps stub "
chk "showcase sources on node (the lite run seeds from them)" "$(cat "$T/node/src/wl-scn-src-$A8/tool/showcase/seed.py" 2>/dev/null)" seed
chk "launcher installed" "$(cmp -s "$here/spare_node_run.sh" "$T/node/store/spare_node_run.sh" && echo y)" y
printf '%s\n' "$A8" > "$T/node/store/GREEN"
sleep 0.1; B="$(commit b)"; push "$B" >/dev/null
sleep 0.1; C="$(commit c)"; push "$C" >/dev/null
sleep 0.1; D="$(commit d)"; out="$(push "$D")"; B8="${B:0:8}"
chk "removed line names build, sha, reason" "$(printf '%s\n' "$out" | grep -c "^removed: $B8, $B, ")" 1
have="$(cd "$T/node/store" && ls -d */ | tr -d / | sort | tr '\n' ' ')"
want="$(printf '%s\n' "$A8" "${C:0:8}" "${D:0:8}" | sort | tr '\n' ' ')"
chk "node keeps new, previous, last green only" "$have" "$want"
chk "removed build's sources gone" "$([ -d "$T/node/src/wl-scn-src-$B8" ] && echo y || echo n)" n

# a MANIFEST that does not match on the node: refused, nothing kept
: > "$T/tamper"; sleep 0.1; E="$(commit e)"; push "$E" >/dev/null; rc=$?
chk "mismatching MANIFEST: push fails" "$([ "$rc" != 0 ] && echo y)" y
chk "mismatching MANIFEST: build not kept" "$([ -d "$T/node/store/${E:0:8}" ] && echo y || echo n)" n
rm -f "$T/tamper"
# a sha that is not HEAD
push "$A" >/dev/null; rc=$?
chk "sha other than HEAD refused" "$([ "$rc" != 0 ] && echo y)" y

# pull
for i in 1 2 3 4 5 6 7; do d="$T/node/runs/scn-2026010$i-120000"; mkdir -p "$d/run"; echo s > "$d/steps.tsv"; echo app > "$d/app-b.log"; echo in > "$d/run/wl_input.log"; done
for i in 1 2 3 4 5 6 7; do out="$(bash "$F" pull "scn-2026010$i-120000" 2>&1)"; done
chk "pull brings the whole directory" "$(cat "$T/pull/scn-20260107-120000/app-b.log" "$T/pull/scn-20260107-120000/run/wl_input.log" | tr '\n' ' ')" "app in "
chk "pull keeps the last 5" "$(ls "$T/pull" | wc -l)" 5
chk "pull says what it removed" "$(printf '%s\n' "$out" | grep -c '^removed: scn-20260102-120000, ')" 1
bash "$F" pull ../x >/dev/null 2>&1; chk "bad scn-id refused" "$?" 1
bash "$F" pull scn-nope >/dev/null 2>&1; chk "missing run refused" "$?" 1

# pull and pins: a run listed as a whole line in SPARE_PIN_FILE survives the rotation, no pin file keeps the old behaviour
for i in 1 2 3 4 5 6 7 8; do d="$T/node/runs/scn-2026020$i-120000"; mkdir -p "$d"; echo s > "$d/steps.tsv"; done
printf 'scn-20260201-120000\nscn-2026020\n' > "$T/pins.txt"
for i in 1 2 3 4 5 6 7 8; do out="$(SPARE_PULL_DIR="$T/pull-pin" SPARE_PIN_FILE="$T/pins.txt" bash "$F" pull "scn-2026020$i-120000" 2>&1)"; done
chk "pin: pinned old run stays" "$([ -d "$T/pull-pin/scn-20260201-120000" ] && echo y || echo n)" y
chk "pin: unpinned older run removed" "$([ -d "$T/pull-pin/scn-20260202-120000" ] && echo y || echo n)" n
chk "pin: newest 5 plus the pinned one" "$(ls "$T/pull-pin" | wc -l)" 6
for i in 1 2 3 4 5 6 7 8; do out="$(SPARE_PULL_DIR="$T/pull-nopin" SPARE_PIN_FILE="$T/no-such-pins.txt" bash "$F" pull "scn-2026020$i-120000" 2>&1)"; done
chk "no pin file: old run removed" "$([ -d "$T/pull-nopin/scn-20260201-120000" ] && echo y || echo n)" n
chk "no pin file: keeps the last 5" "$(ls "$T/pull-nopin" | wc -l)" 5

# spare_node_run.sh
S8=abcdef01; mkdir -p "$T/node/store/$S8" "$T/node/src/wl-scn-src-$S8/tool/linux"
printf 'echo "SCENARIO: OK steps=3 table=$WL_OUT/scn-x/steps.tsv"\nmkdir -p "$WL_OUT/scn-x"; : > "$WL_OUT/scn-x/steps.tsv"\n' > "$T/node/src/wl-scn-src-$S8/tool/linux/wl_scenario.sh"
printf 'shift 4; exec "$@"\n' > "$T/sdrun"
export FR_SYSTEMD_RUN="bash $T/sdrun" FR_SAMPLE=1 WL_GATES=1 WL_R_N=3
: > "$T/canary"
FR_CANARY="$T/canary" bash "$here/spare_node_run.sh" $S8 >/dev/null 2>&1; chk "canary refuses" "$?" 2
printf 'echo 90\n' > "$T/hot"
FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/hot" bash "$here/spare_node_run.sh" $S8 >/dev/null 2>&1; chk "heat refuses" "$?" 2
printf 'echo 60\n' > "$T/cool"
out="$(FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$here/spare_node_run.sh" $S8 2>&1)"; rc=$?
chk "green run rc" "$rc" 0
chk "last line GATE REPEAT SCENARIO" "$(printf '%s\n' "$out" | tail -1 | sed "s|table=.*||")" "GATE=1 REPEAT=3 SCENARIO=OK steps=3 "
chk "GREEN written" "$(cat "$T/node/store/GREEN")" "$S8"
chk "sampler copied to the run" "$([ -f "$T/node/runs/scn-x/sampler.tsv" ] && echo y)" y
# a plain VAR=value line in FR_ENV_FILE reaches the scenario process
printf 'WL_PROBE=from-env-file\n' > "$T/wl.env"
printf 'echo "probe=${WL_PROBE:-unset}"\n' > "$T/node/src/wl-scn-src-$S8/tool/linux/wl_scenario.sh"
out="$(FR_ENV_FILE="$T/wl.env" FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$here/spare_node_run.sh" $S8 2>&1)"
chk "env file settings reach the scenario" "$(printf '%s\n' "$out" | grep -c '^probe=from-env-file$')" 1
# the scenario must not inherit the run lock fd: a child left behind by the scenario would hold the node lock
printf 'if { true >&9; } 2>/dev/null; then echo fd9=open; else echo fd9=closed; fi\n' > "$T/node/src/wl-scn-src-$S8/tool/linux/wl_scenario.sh"
out="$(FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$here/spare_node_run.sh" $S8 2>&1)"
chk "scenario does not inherit the run lock fd" "$(printf '%s\n' "$out" | grep -c '^fd9=closed$')" 1
printf 'echo "SCENARIO: OK steps=3 table=$WL_OUT/scn-x/steps.tsv"\nmkdir -p "$WL_OUT/scn-x"; : > "$WL_OUT/scn-x/steps.tsv"\n' > "$T/node/src/wl-scn-src-$S8/tool/linux/wl_scenario.sh"
# full mode is gated: unset, empty and an env file without the keys all mean WL_GATES=1 and 20 repeats;
# an explicit value still wins; lite never gates
gfull() { env -u WL_GATES -u WL_R_N "$@" FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$here/spare_node_run.sh" $S8 2>&1 | tail -1 | sed "s|table=.*||"; }
chk "full, nothing set: gated with 20 repeats" "$(gfull)" "GATE=1 REPEAT=20 SCENARIO=OK steps=3 "
chk "full, empty values: gated with 20 repeats" "$(gfull WL_GATES= WL_R_N=)" "GATE=1 REPEAT=20 SCENARIO=OK steps=3 "
printf 'WL_PROBE=x\n' > "$T/nokeys.env"
chk "full, env file without the keys: gated" "$(gfull FR_ENV_FILE="$T/nokeys.env")" "GATE=1 REPEAT=20 SCENARIO=OK steps=3 "
printf 'WL_GATES=0\nWL_R_N=2\n' > "$T/off.env"
chk "full, env file may override" "$(gfull FR_ENV_FILE="$T/off.env")" "GATE=0 REPEAT=2 SCENARIO=OK steps=3 "
chk "explicit SPARE_MODE=full is the same" "$(gfull SPARE_MODE=full)" "GATE=1 REPEAT=20 SCENARIO=OK steps=3 "

# run verb: an already pushed build (D) runs through the node's launcher
cp "$T/node/src/wl-scn-src-$S8/tool/linux/wl_scenario.sh" "$T/node/src/wl-scn-src-${D:0:8}/tool/linux/wl_scenario.sh"
out="$(FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$F" run "$D" 2>/dev/null)"; rc=$?
chk "run verb rc" "$rc" 0
chk "run verb prints the GATE line only" "$(printf '%s\n' "$out" | sed "s|table=.*||")" "GATE=1 REPEAT=3 SCENARIO=OK steps=3 "
chk "run verb: GREEN is the run build" "$(cat "$T/node/store/GREEN")" "${D:0:8}"
out="$(FR_CANARY="$T/canary" bash "$F" run "$D" 2>/dev/null)"; rc=$?
chk "run verb: canary refusal fails with rc 1" "$rc" 1
chk "run verb: canary refusal prints no GATE line" "$out" ""
bash "$F" run "$E" >/dev/null 2>&1; chk "run verb: unpushed build refused" "$([ $? != 0 ] && echo y)" y

# lite mode: console check, the plain GUI scenario once, showcase check; WL_GATES=1 and WL_R_N=3 are still
# exported from above, lite must neither pass the gates on nor repeat
L="$T/node/src/wl-scn-src-$S8/tool/linux"
printf 'echo "gates=${WL_GATES-unset}"\necho "media=${WL_MEDIA-unset}"\necho "agent=${WL_AGENT-unset}"\n[ ! -f "%s/gui_fail" ] || { echo "SCENARIO: FAIL step=login_a table=$WL_OUT/scn-x/steps.tsv"; exit 1; }\necho "SCENARIO: OK steps=3 table=$WL_OUT/scn-x/steps.tsv"\nmkdir -p "$WL_OUT/scn-x"; : > "$WL_OUT/scn-x/steps.tsv"\n' "$T" > "$L/wl_scenario.sh"
printf '[ ! -f "%s/fail_$1" ] || { echo "LITE $1: FAIL stub"; exit 1; }\necho "LITE $1: OK stub"\n' "$T" > "$L/wl_lite_checks.sh"
lite() { FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" SPARE_MODE=lite bash "$here/spare_node_run.sh" $S8 2>&1; }
printf 'old\n' > "$T/node/store/GREEN"
out="$(lite)"; rc=$?
chk "lite green rc" "$rc" 0
chk "lite green: last line" "$(printf '%s\n' "$out" | tail -1 | sed "s|table=[^ ]*||")" "GATE=0 REPEAT=1 SCENARIO=OK steps=3  console=ok gui=ok showcase=ok"
chk "lite runs the plain scenario (gates not passed on)" "$(printf '%s\n' "$out" | grep -c '^gates=unset$')" 1
chk "lite ran all three parts" "$(printf '%s\n' "$out" | grep -c '^LITE ')" 2
chk "lite green: GREEN written" "$(cat "$T/node/store/GREEN")" "$S8"
printf 'old\n' > "$T/node/store/GREEN"; : > "$T/fail_console"
out="$(lite)"; rc=$?; rm -f "$T/fail_console"
chk "lite console fail: rc 1" "$rc" 1
chk "lite console fail: parts named" "$(printf '%s\n' "$out" | tail -1 | sed 's|.*  *\(console=\)|\1|')" "console=FAIL gui=ok showcase=ok"
chk "lite console fail: SCENARIO is FAIL with a table" "$(printf '%s\n' "$out" | tail -1 | grep -c 'SCENARIO=FAIL step=lite_console steps=3 table=')" 1
chk "lite console fail: GREEN untouched" "$(cat "$T/node/store/GREEN")" old
: > "$T/fail_showcase"; out="$(lite)"; rc=$?; rm -f "$T/fail_showcase"
chk "lite showcase fail: rc 1 and part named" "$rc $(printf '%s\n' "$out" | tail -1 | sed 's|.*  *\(console=\)|\1|')" "1 console=ok gui=ok showcase=FAIL"
: > "$T/gui_fail"; out="$(lite)"; rc=$?; rm -f "$T/gui_fail"
chk "lite gui fail: rc 1 and part named" "$rc $(printf '%s\n' "$out" | tail -1 | sed 's|.*  *\(console=\)|\1|')" "1 console=ok gui=FAIL showcase=ok"
chk "lite gui fail: scenario line keeps the gui failure" "$(printf '%s\n' "$out" | tail -1 | grep -c 'SCENARIO=FAIL step=login_a table=')" 1
out="$(FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/hot" SPARE_MODE=lite bash "$here/spare_node_run.sh" $S8 2>&1)"; rc=$?
chk "lite keeps the heat guard" "$rc $(printf '%s\n' "$out" | grep -c '^LITE ')" "2 0"
SPARE_MODE=bogus FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$here/spare_node_run.sh" $S8 >/dev/null 2>&1; chk "bad SPARE_MODE refused" "$?" 2
# the run verb hands the mode to the node's launcher; unset keeps the full scenario
cp "$L/wl_scenario.sh" "$L/wl_lite_checks.sh" "$T/node/src/wl-scn-src-${D:0:8}/tool/linux/"
out="$(SPARE_MODE=lite FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$F" run "$D" 2>/dev/null)"
chk "run verb: SPARE_MODE=lite reaches the launcher" "$(printf '%s\n' "$out" | grep -c 'console=ok gui=ok showcase=ok')" 1
out="$(FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$F" run "$D" 2>/dev/null)"
chk "run verb: no SPARE_MODE keeps the full scenario" "$(printf '%s\n' "$out" | grep -c 'console=')" 0
SPARE_MODE=bogus bash "$F" run "$D" >/dev/null 2>&1; chk "run verb: bad SPARE_MODE refused" "$([ $? != 0 ] && echo y)" y
# WL_MEDIA / WL_MEDIA_LARGE set on this host reach the scenario on the node; unset stays unset
out="$(WL_MEDIA=1 FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$F" run "$D" 2>&1)"
chk "run verb: WL_MEDIA=1 reaches the scenario" "$(printf '%s\n' "$out" | grep -c '^media=1$')" 1
out="$(env -u WL_MEDIA FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$F" run "$D" 2>&1)"
chk "run verb: no WL_MEDIA stays unset on the node" "$(printf '%s\n' "$out" | grep -c '^media=unset$')" 1
out="$(WL_MEDIA=yes bash "$F" run "$D" 2>&1)"; rc=$?
chk "run verb: WL_MEDIA=yes refused naming it" "$([ $rc != 0 ] && echo y) $(printf '%s\n' "$out" | grep -c 'WL_MEDIA must be 0 or 1')" "y 1"
out="$(WL_MEDIA_LARGE=2 bash "$F" run "$D" 2>&1)"; rc=$?
chk "run verb: WL_MEDIA_LARGE=2 refused naming it" "$([ $rc != 0 ] && echo y) $(printf '%s\n' "$out" | grep -c 'WL_MEDIA_LARGE must be 0 or 1')" "y 1"
# WL_AGENT=0 (skip the agent chat steps) set on this host reaches the scenario on the node; unset stays unset
out="$(WL_AGENT=0 FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$F" run "$D" 2>&1)"
chk "run verb: WL_AGENT=0 reaches the scenario" "$(printf '%s\n' "$out" | grep -c '^agent=0$')" 1
out="$(env -u WL_AGENT FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$F" run "$D" 2>&1)"
chk "run verb: no WL_AGENT stays unset on the node" "$(printf '%s\n' "$out" | grep -c '^agent=unset$')" 1
out="$(WL_AGENT=off bash "$F" run "$D" 2>&1)"; rc=$?
chk "run verb: WL_AGENT=off refused naming it" "$([ $rc != 0 ] && echo y) $(printf '%s\n' "$out" | grep -c 'WL_AGENT must be 0 or 1')" "y 1"

# retention waits for a run that took the node lock after the placement: the build it may use stays
O8=0ldb0ld0; mkdir -p "$T/node/store/$O8"; printf 'commit:  %s\n' "${O8}x" > "$T/node/store/$O8/BASE.txt"; touch -d '2020-01-01' "$T/node/store/$O8"
: > "$T/lock_on_retain"
N="$(commit n)"; SPARE_PUSH_LOCK_WAIT=1 push "$N" >/dev/null 2>&1; chk "retention under a held run lock fails the push" "$([ $? != 0 ] && echo y)" y
chk "retention under a held run lock keeps the old build" "$([ -d "$T/node/store/$O8" ] && echo y || echo n)" y
wait; rm -f "$T/lock_on_retain"
# a push leaves another push's staging of the same sha alone
P="$(commit p)"; mkdir -p "$T/node/store/.in-${P:0:8}"; : > "$T/node/store/.in-${P:0:8}/other-push"
push "$P" >/dev/null 2>&1; chk "push with a parallel staging of the same sha rc" "$?" 0
chk "the other push's staging stays" "$([ -f "$T/node/store/.in-${P:0:8}/other-push" ] && echo y || echo n)" y
chk "no staging of this push is left behind" "$(ls -a "$T/node/store" | grep -c "^\.in-${P:0:8}\.")" 0

# the peer console of the media steps: shipped by push into the same MANIFEST-checked placement, handed to the scenario by run
printf '#!/bin/sh\necho fake-console\n' > "$T/fakecon"; chmod 755 "$T/fakecon"
Q="$(commit q)"; Q8="${Q:0:8}"
env -u BC_CONSOLE_BIN -u PB_CONSOLE_BIN bash "$F" push "$Q" >/dev/null 2>&1; chk "push without a console rc" "$?" 0
printf 'echo "console=${WL_CONSOLE_BIN-unset}"\necho "SCENARIO: OK steps=1 table=$WL_OUT/scn-x/steps.tsv"\nmkdir -p "$WL_OUT/scn-x"; : > "$WL_OUT/scn-x/steps.tsv"\n' > "$T/node/src/wl-scn-src-$Q8/tool/linux/wl_scenario.sh"
chk "run: no shipped console leaves WL_CONSOLE_BIN unset" "$(env -u WL_CONSOLE_BIN FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$R/tool/linux/spare_node_run.sh" "$Q8" 2>&1 | grep -c '^console=unset$')" 1
chk "push without a console ships none" "$([ -e "$T/node/store/$Q8/bc_console" ] && echo y || echo n)" n
R2="$(commit r)"; R8="${R2:0:8}"
BC_CONSOLE_BIN="$T/fakecon" push "$R2" >/dev/null; chk "push with BC_CONSOLE_BIN rc" "$?" 0
chk "console is in the node store for the sha" "$(cmp -s "$T/fakecon" "$T/node/store/$R8/bc_console" && [ -x "$T/node/store/$R8/bc_console" ] && echo y)" y
chk "console is covered by the node's manifest" "$(grep -c ' \./bc_console$' "$T/node/store/$R8/MANIFEST.sha256")" 1
chk "manifest check passes with the console" "$(cd "$T/node/store/$R8" && sha256sum -c --quiet MANIFEST.sha256 >/dev/null 2>&1 && echo y)" y
S2="$(commit s)"; S28="${S2:0:8}"
(unset BC_CONSOLE_BIN; export PB_CONSOLE_BIN="$T/fakecon"; push "$S2" >/dev/null); chk "push with PB_CONSOLE_BIN only rc" "$?" 0
chk "PB_CONSOLE_BIN console is in the store" "$([ -x "$T/node/store/$S28/bc_console" ] && echo y)" y
U="$(commit u)"; U8="${U:0:8}"
out="$(BC_CONSOLE_BIN=/nonexistent/bc push "$U" 2>&1)"; rc=$?
chk "BC_CONSOLE_BIN=/nonexistent: push fails naming it" "$([ $rc != 0 ] && echo y) $(printf '%s\n' "$out" | grep -c 'BC_CONSOLE_BIN')" "y 1"
chk "failed console push keeps no build" "$([ -d "$T/node/store/$U8" ] && echo y || echo n)" n
printf 'x' > "$T/notexec"; chmod 644 "$T/notexec"
out="$(BC_CONSOLE_BIN="$T/notexec" push "$U" 2>&1)"; rc=$?
chk "non-executable console: push fails naming it" "$([ $rc != 0 ] && echo y) $(printf '%s\n' "$out" | grep -c 'BC_CONSOLE_BIN')" "y 1"
# run: the scenario sees WL_CONSOLE_BIN
mkdir -p "$T/node/src/wl-scn-src-$R8/tool/linux"
printf 'echo "console=${WL_CONSOLE_BIN-unset}"\necho "SCENARIO: OK steps=1 table=$WL_OUT/scn-x/steps.tsv"\nmkdir -p "$WL_OUT/scn-x"; : > "$WL_OUT/scn-x/steps.tsv"\n' > "$T/node/src/wl-scn-src-$R8/tool/linux/wl_scenario.sh"
rcon() { env -u WL_CONSOLE_BIN "$@" FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$R/tool/linux/spare_node_run.sh" "$R8" 2>&1; }
chk "run: scenario sees WL_CONSOLE_BIN at the shipped file" "$(rcon | grep -c "^console=$T/node/store/$R8/bc_console\$")" 1
printf 'WL_CONSOLE_BIN=/node/own/console\n' > "$T/con.env"
chk "run: shipped console wins over the env file" "$(rcon FR_ENV_FILE="$T/con.env" | grep -c "^console=$T/node/store/$R8/bc_console\$")" 1
chk "run: shipped console wins over the caller" "$(env WL_CONSOLE_BIN=/caller/con FR_CANARY="$T/none" FR_TEMP_CMD="bash $T/cool" bash "$R/tool/linux/spare_node_run.sh" "$R8" 2>&1 | grep -c "^console=$T/node/store/$R8/bc_console\$")" 1
chk "run: WL_CONSOLE_BIN_FORCE=1 keeps the env file console" "$(rcon FR_ENV_FILE="$T/con.env" WL_CONSOLE_BIN_FORCE=1 | grep -c '^console=/node/own/console$')" 1
chk "run: the chosen console is logged with its sha256" "$(rcon | grep -c "^spare_node_run: console $T/node/store/$R8/bc_console sha256=[0-9a-f]\{12\}\$")" 1
if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1
