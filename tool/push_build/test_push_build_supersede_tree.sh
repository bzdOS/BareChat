#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_SUPERSEDE_TREE_TEST
# purpose: Check that a superseded run's whole process tree is gone before the next run starts, and that
#   the Linux lane does not build when the run's prepare failed.
# intent: Fakes only (stub Android build, stub Linux build, temp canon repo and state). (a) the stub Android
#   build marks cores done, starts a grandchild that keeps writing (a fake prepare child) and sleeps; the
#   Linux build moves master, so the run is superseded while the grandchild lives; the next run's build stub
#   records whether the grandchild is still alive. (b) the stub Android build prints "STAGE prepare FAIL"
#   and returns 99 without cores.done: the Linux build must not run and the verdict names prepare.
#   (c) as (a) with a grandchild that ignores TERM and is orphaned when its parent dies of it: it is killed
#   before the next run. (d) every run hands the scenario the same lock file next to the device lock.
# context: Usage: tool/push_build/test_push_build_supersede_tree.sh [script]
# END_PUSH_BUILD_SUPERSEDE_TREE_TEST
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
# Android build stub. $T/spawn present: cores done, a grandchild writer (pid in wpid) and a long sleep.
# $T/pfail present: a prepare failure. Otherwise it records whether the writer of the earlier run is alive.
cat > "$T/abuild.sh" <<ABEOF
echo "abuild \$1" >> "$T/alog"
if [ -s "$T/wpid" ] && kill -0 "\$(cat "$T/wpid")" 2>/dev/null; then echo "\$1" >> "$T/alive"; fi
if [ -e "$T/pfail" ]; then echo "STAGE prepare FAIL"; exit 99; fi
if [ -e "$T/spawn" ]; then
  rm -f "$T/spawn"; : > "\$3/cores.done"
  ( [ ! -e "$T/stubborn" ] || trap '' TERM; echo \$BASHPID > "$T/wpid"; while :; do echo w >> "$T/writes"; sleep 0.05; done ) &
  sleep 60
fi
echo apk > "\$3/app-x86_64-release.apk"; echo apk > "\$3/app-arm64-v8a-release.apk"
ABEOF
printf 'echo "ascn $1" >> "%s/alog"\necho "$SCENARIO_DEVICE_LOCK" >> "%s/scnlock"\n' "$T" "$T" > "$T/ascn.sh"
# Linux build stub: moves master once when $T/move exists; logs every call
printf 'echo lbuild >> "%s/llog"\nif [ -e "%s/move" ]; then rm -f "%s/move"; bash "%s/mv.sh" > "%s/moved"; fi\n' "$T" "$T" "$T" "$T" "$T" > "$T/lbuild.sh"
printf 'echo "$1" >> "%s/fedlog"\necho "GATE=1 REPEAT=1 SCENARIO=OK steps=1 table=/x"\n' "$T" > "$T/fed.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
printf 'exec "$@"\n' > "$T/guard.sh"
mkdir -p "$T/pub" "$T/bin"
printf '#!/bin/sh\ncase "$1" in *keepone.py) shift;; *) exec /usr/bin/python3 "$@";; esac\n' > "$T/bin/python3"; chmod +x "$T/bin/python3"
export PATH="$T/bin:$PATH"
export PB_REQUIRED_PLATFORMS=android,linux PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_PUBLISH_ROOT="$T/pub" PB_KEEP_ONE_ROOT="$T/ko" PB_KEEP_ONE_ROLES=x PB_KEEP_ONE_TOOL="$T/keepone.py"
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x
# the run checks the device's screen before the scenario: this adb names the expected one
printf '#!/bin/sh\ncase "$*" in *"shell wm size"*) echo "Physical size: 400x898" ;; *"shell wm density"*) echo "Physical density: 156" ;; esac\n' > "$T/adb.sh"; chmod +x "$T/adb.sh"; export PB_ADB="$T/adb.sh"
export PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/ascn.sh" PB_LINUX=1 PB_WINDOWS=0 PB_POLL=1
export PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh"
J="$S/journal.tsv"
rows() { cut -f2,4 "$J" | grep -c "^$1	$2" || true; }

newc >/dev/null; bash "$SCRIPT" >/dev/null 2>&1   # baseline

# (a) superseded while a grandchild of the Android pipeline still writes
M1="$(newc)"; : > "$T/spawn"; : > "$T/move"; rm -f "$T/alive" "$T/writes"
bash "$SCRIPT" >/dev/null 2>&1
chk "(a) the old run was given up" "$(rows "$M1" SUPERSEDED)" 1
chk "(a) the writer existed" "$([ -s "$T/writes" ] && echo yes || echo no)" yes
chk "(a) the next run started (old, tip)" "$(grep -c "^abuild " "$T/alog")" 2
chk "(a) the grandchild was gone when the next run's build started" "$(cat "$T/alive" 2>/dev/null | wc -l)" 0
sz="$(wc -c < "$T/writes")"; sleep 0.5
chk "(a) the writer writes nothing after the run" "$(wc -c < "$T/writes")" "$sz"

# (b) prepare fails: the Linux lane does not build, the verdict names prepare
: > "$T/pfail"; rm -f "$T/llog" "$T/hub"
M2="$(newc)"; bash "$SCRIPT" >/dev/null 2>&1
chk "(b) the Linux build did not run" "$(cat "$T/llog" 2>/dev/null | wc -l)" 0
chk "(b) the Linux node was not used" "$(grep -c "$M2" "$T/fedlog" 2>/dev/null)" 0
chk "(b) FAIL row" "$(rows "$M2" FAIL)" 1
chk "(b) the verdict names prepare for android and linux" "$(grep -c 'android:prepare,linux:prepare' "$T/hub")" 1

# (c) the same, the grandchild ignores TERM: the walk from the roots loses it once its parent is dead
M3="$(newc)"; rm -f "$T/pfail" "$T/alive" "$T/writes" "$T/wpid" "$T/alog"; : > "$T/spawn"; : > "$T/move"; : > "$T/stubborn"
PB_KILL_GRACE=2 bash "$SCRIPT" >/dev/null 2>&1
chk "(c) the old run was given up" "$(rows "$M3" SUPERSEDED)" 1
chk "(c) the writer existed" "$([ -s "$T/writes" ] && echo yes || echo no)" yes
chk "(c) the next run started (old, tip)" "$(grep -c "^abuild " "$T/alog")" 2
chk "(c) the grandchild was gone when the next run's build started" "$(cat "$T/alive" 2>/dev/null | wc -l)" 0
sz="$(wc -c < "$T/writes")"; sleep 0.5
chk "(c) the writer writes nothing after the run" "$(wc -c < "$T/writes")" "$sz"

# (d) the scenario's lock is one file for all runs, so a scenario that outlived its run blocks the next one
chk "(d) the scenario lock of every run" "$(sort -u "$T/scnlock")" "$T/dev.lock.scenario"

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total"; exit 1
