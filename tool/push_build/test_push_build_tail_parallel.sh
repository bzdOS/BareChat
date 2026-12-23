#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_TAIL_PARALLEL_TEST
# purpose: Check that headless, hub fixtures and script tests run beside the platform stages.
# intent: Fakes only (stub Android and Linux builds and scenarios, stub headless gate, temp canon repo and
#   state). (a) they start only after both builds ended and run while both platform scenarios still run;
#   the verdict comes after all of them. (b) a red headless is said while the platforms still run, the
#   verdict waits for them and is FAIL. (c) a run that fails before the cores still runs the three.
#   (d) a superseded run takes the tail lane's process tree with it before the next run builds. (e) so
#   does a killed run.
# context: Usage: tool/push_build/test_push_build_tail_parallel.sh [script]
# END_PUSH_BUILD_TAIL_PARALLEL_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "FAIL: mktemp -d gave no directory"; exit 2; }
trap 'if [ -s "$T/wpid" ]; then kill -9 "$(cat "$T/wpid")" 2>/dev/null; fi; rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2"; else printf 'PASS %s\n' "$1"; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
cat > "$T/mv.sh" <<MVEOF
#!/bin/bash
C="$C"; T="$T"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
b="\$(printf '%s' "\$RANDOM\$RANDOM" | git -C "\$C" hash-object -w --stdin)"
ix="\$T/ix.\$\$"; rm -f "\$ix"
if p="\$(git -C "\$C" rev-parse -q --verify refs/heads/master)"; then
  GIT_INDEX_FILE="\$ix" git -C "\$C" read-tree "\$p"
  GIT_INDEX_FILE="\$ix" git -C "\$C" update-index --add --cacheinfo "100644,\$b,lib/f\$RANDOM.txt"
else
  GIT_INDEX_FILE="\$ix" git -C "\$C" update-index --add --cacheinfo "100644,\$b,lib/r.txt"
  p=""
fi
t="\$(GIT_INDEX_FILE="\$ix" git -C "\$C" write-tree)"
if [ -n "\$p" ]; then n="\$(git -C "\$C" commit-tree "\$t" -p "\$p" -m "c \$RANDOM")"; else n="\$(git -C "\$C" commit-tree "\$t" -m "root")"; fi
rm -f "\$ix"; git -C "\$C" update-ref refs/heads/master "\$n"; printf '%s' "\$n"
MVEOF
newc() { bash "$T/mv.sh"; }
# waits up to 20 s for a file or a pattern: waitfor <command...>
cat > "$T/lib.sh" <<'LIB'
waitfor() { local i; for i in $(seq 1 200); do "$@" >/dev/null 2>&1 && return 0; sleep 0.1; done; return 1; }
LIB
# builds: take a while, then say they ended
cat > "$T/abuild.sh" <<ABEOF
echo "abuild \$1" >> "$T/alog"
if [ -s "$T/wpid" ] && kill -0 "\$(cat "$T/wpid")" 2>/dev/null; then echo "\$1" >> "$T/alive"; fi
[ ! -e "$T/pfail" ] || { echo "STAGE prepare FAIL"; exit 99; }
: > "\$3/cores.done"
sleep 1; echo android >> "$T/built"
echo apk > "\$3/app-x86_64-release.apk"; echo apk > "\$3/app-arm64-v8a-release.apk"
ABEOF
printf 'sleep 2; echo linux >> "%s/built"\n' "$T" > "$T/lbuild.sh"
# headless gate: records what was built at its start; $T/red: fails; $T/hang: a writer grandchild and a long sleep
cat > "$T/gate.sh" <<GEOF
#!/bin/bash
sort "$T/built" 2>/dev/null | tr '\n' ' ' >> "$T/gate_saw"; echo >> "$T/gate_saw"
if [ -e "$T/hang" ]; then
  rm -f "$T/hang"
  ( echo \$BASHPID > "$T/wpid"; while :; do echo w >> "$T/writes"; sleep 0.05; done ) &
  : > "$T/gate_started"; sleep 60
fi
: > "$T/gate_started"
[ ! -e "$T/red" ] || { echo "HEADLESS GATE: app FAIL Some tests failed"; exit 1; }
echo "HEADLESS GATE: OK app=ok core=console:ok"
GEOF
# Android scenario: stays until the gate has started (and, when $T/red, until the red is said)
cat > "$T/ascn.sh" <<SEOF
. "$T/lib.sh"
if [ -e "$T/supersede" ]; then
  rm -f "$T/supersede"; waitfor test -s "$T/writes"
  bash "$T/mv.sh" > "$T/moved"; cp "$T/moved" "\$1/superseded"; sleep 60
fi
if [ -e "$T/kill" ]; then rm -f "$T/kill"; waitfor test -s "$T/writes"; : > "$T/scn_waits"; sleep 60; fi
waitfor test -e "$T/gate_started" && echo beside >> "$T/a_saw"
if [ -e "$T/red" ]; then
  waitfor grep -q 'HEADLESS FAIL' "$T/hub" && echo said >> "$T/red_saw"
  grep -q 'push_build verdict' "$T/hub" || echo no-verdict-yet >> "$T/red_saw"
fi
SEOF
printf '. "%s/lib.sh"\nwaitfor test -e "%s/gate_started" && echo beside >> "%s/l_saw"\necho "GATE=1 REPEAT=1 SCENARIO=OK steps=1 table=/n/scn-x/steps.tsv"\n' "$T" "$T" "$T" > "$T/fed.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
printf 'exec "$@"\n' > "$T/guard.sh"
mkdir -p "$T/pub" "$T/bin"
printf '#!/bin/sh\ncase "$1" in *keepone.py) shift;; *) exec /usr/bin/python3 "$@";; esac\n' > "$T/bin/python3"; chmod +x "$T/bin/python3"
export PATH="$T/bin:$PATH"
export PB_REQUIRED_PLATFORMS=android,linux,headless PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_PUBLISH_ROOT="$T/pub" PB_KEEP_ONE_ROOT="$T/ko" PB_KEEP_ONE_ROLES=x PB_KEEP_ONE_TOOL="$T/keepone.py"
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x
printf '#!/bin/sh\ncase "$*" in *"shell wm size"*) echo "Physical size: 400x898" ;; *"shell wm density"*) echo "Physical density: 156" ;; esac\n' > "$T/adb.sh"; chmod +x "$T/adb.sh"; export PB_ADB="$T/adb.sh"
export PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/ascn.sh" PB_LINUX=1 PB_WINDOWS=0 PB_POLL=1
export PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh"
export PB_HEADLESS_CMD="bash $T/gate.sh" PB_CONSOLE_FROM_SHA=0 PB_HUBFIXTURE=0 PB_SCRIPT_TESTS=0
unset PB_HEADLESS PB_HEADLESS_TIMEOUT BC_CONSOLE_BIN
J="$S/journal.tsv"
rows() { cut -f2,4 "$J" | grep -c "^$1	$2" || true; }
reset() { rm -f "$T/built" "$T/gate_saw" "$T/gate_started" "$T/a_saw" "$T/l_saw" "$T/red_saw" "$T/red" "$T/pfail" "$T/hub" "$T/alive" "$T/writes" "$T/wpid" "$T/alog" "$T/scn_waits"; }
writer_dead() { if [ -s "$T/wpid" ] && kill -0 "$(cat "$T/wpid")" 2>/dev/null; then echo alive; else echo dead; fi; }

newc >/dev/null; bash "$SCRIPT" >/dev/null 2>&1   # baseline

reset; M="$(newc)"; bash "$SCRIPT" >/dev/null 2>&1
chk "(a) the gate started after both builds" "$(cat "$T/gate_saw" 2>/dev/null)" "android linux "
chk "(a) beside the running Android scenario" "$(cat "$T/a_saw" 2>/dev/null)" beside
chk "(a) beside the running Linux scenario" "$(sort -u "$T/l_saw" 2>/dev/null)" beside
chk "(a) the run is green" "$(rows "$M" OK)" 1
chk "(a) the verdict has the headless row" "$(grep -c 'HEADLESS OK' "$S/master/verdict3")" 1

reset; : > "$T/red"; M="$(newc)"; bash "$SCRIPT" >/dev/null 2>&1
chk "(b) the red is said while the platforms run, before the verdict" "$(tr '\n' ' ' < "$T/red_saw" 2>/dev/null)" "said no-verdict-yet "
chk "(b) the run is red" "$(rows "$M" FAIL)" 1
chk "(b) tick.log names it" "$(grep -c "RED master ${M:0:12}: HEADLESS FAIL" "$S/tick.log")" 1

reset; : > "$T/pfail"; M="$(newc)"; bash "$SCRIPT" >/dev/null 2>&1
chk "(c) a failed prepare still runs the gate" "$(wc -l < "$T/gate_saw" 2>/dev/null)" 1
chk "(c) the run is red" "$(rows "$M" FAIL)" 1

reset; : > "$T/hang"; : > "$T/supersede"; M="$(newc)"; t0=$SECONDS
PB_KILL_GRACE=2 bash "$SCRIPT" >/dev/null 2>&1
chk "(d) the old run was given up" "$(rows "$M" SUPERSEDED)" 1
chk "(d) the writer existed" "$([ -s "$T/writes" ] && echo yes || echo no)" yes
chk "(d) the next run started (old, tip)" "$(grep -c "^abuild " "$T/alog")" 2
chk "(d) the gate's grandchild was gone when the next run's build started" "$(cat "$T/alive" 2>/dev/null | wc -l)" 0
chk "(d) no wait for the hanging gate" "$([ $((SECONDS - t0)) -lt 45 ] && echo yes || echo no)" yes

reset; : > "$T/hang"; : > "$T/kill"; M="$(newc)"
PB_KILL_GRACE=2 bash "$SCRIPT" >/dev/null 2>&1 & dp=$!
. "$T/lib.sh"; waitfor test -e "$T/scn_waits"
kill -TERM "$(pgrep -P "$dp" -f "$SCRIPT|run\." | head -1)" 2>/dev/null; kill -TERM "$dp" 2>/dev/null; wait "$dp" 2>/dev/null
waitfor sh -c "! kill -0 $(cat "$T/wpid")"
chk "(e) the writer existed" "$([ -s "$T/writes" ] && echo yes || echo no)" yes
chk "(e) a killed run takes the gate's grandchild" "$(writer_dead)" dead

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total"; exit 1
