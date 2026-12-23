#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_SUPERSEDE_TEST
# purpose: Check that push_build.sh gives up a run of an old master commit before a long step when master moved.
# intent: Fakes only (stub Android build and scenario, temp canon repo and state). The stub build moves master
#   while the run is going; the check point before the android-device lock then gives the run up: SUPERSEDED
#   line in tick.log, a SUPERSEDED journal row (no OK/FAIL row, no hub NOTE, no scenario, run dir removed), and
#   the dispatcher starts the new tip in the same tick. Covers: (a) give up, (b) master unmoved, (c) streak at
#   PB_SUPERSEDE_MAX (not given up, streak reset by the verdict), (d) PB_SUPERSEDE=0, (e) master rewritten
#   (tip not a descendant), (f) the Linux stage's check point (master moves during the Linux build).
# context: Usage: tool/push_build/test_push_build_supersede.sh [script]
# END_PUSH_BUILD_SUPERSEDE_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "FAIL: mktemp -d gave no directory"; exit 2; }
trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2"; else printf 'PASS %s\n' "$1"; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
# mv.sh [root]: a new commit on top of master (or a new unrelated root commit), master moved to it; prints the sha
cat > "$T/mv.sh" <<MVEOF
#!/bin/bash
C="$C"; T="$T"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
b="\$(printf '%s' "\$RANDOM\$RANDOM" | git -C "\$C" hash-object -w --stdin)"
ix="\$T/ix.\$\$"; rm -f "\$ix"
if [ "\${1:-}" != root ] && p="\$(git -C "\$C" rev-parse -q --verify refs/heads/master)"; then
  GIT_INDEX_FILE="\$ix" git -C "\$C" read-tree "\$p"
  GIT_INDEX_FILE="\$ix" git -C "\$C" update-index --add --cacheinfo "100644,\$b,lib/f\$RANDOM.txt"
  t="\$(GIT_INDEX_FILE="\$ix" git -C "\$C" write-tree)"; n="\$(git -C "\$C" commit-tree "\$t" -p "\$p" -m "c \$RANDOM")"
else
  GIT_INDEX_FILE="\$ix" git -C "\$C" update-index --add --cacheinfo "100644,\$b,lib/r.txt"
  t="\$(GIT_INDEX_FILE="\$ix" git -C "\$C" write-tree)"; n="\$(git -C "\$C" commit-tree "\$t" -m "root \$RANDOM")"
fi
rm -f "\$ix"; git -C "\$C" update-ref refs/heads/master "\$n"; printf '%s' "\$n"
MVEOF
newc() { bash "$T/mv.sh" "$@"; }
# Android build stub: logs, and when $T/move holds "child" or "root" moves master once (flag removed first)
cat > "$T/abuild.sh" <<ABEOF
echo "abuild \$1" >> "$T/alog"
if [ -s "$T/move" ]; then k="\$(cat "$T/move")"; rm -f "$T/move"; bash "$T/mv.sh" "\$k" > "$T/moved"; fi
echo apk > "\$3/app-x86_64-release.apk"; echo apk > "\$3/app-arm64-v8a-release.apk"
ABEOF
printf 'echo "ascn $1" >> "%s/alog"\n' "$T" > "$T/ascn.sh"
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
# Linux stubs for (f): the build moves master once; the spare node only logs
printf 'echo lbuild >> "%s/llog"\nif [ -s "%s/move" ]; then k="$(cat "%s/move")"; rm -f "%s/move"; bash "%s/mv.sh" "$k" > "%s/moved"; fi\n' "$T" "$T" "$T" "$T" "$T" "$T" > "$T/lbuild.sh"
printf 'echo "$1" >> "%s/fedlog"\necho "GATE=1 SCENARIO=OK steps=1 table=/x"\n' "$T" > "$T/fed.sh"
printf 'exec "$@"\n' > "$T/guard.sh"
mkdir -p "$T/pub" "$T/bin"
printf '#!/bin/sh\ncase "$1" in *keepone.py) shift; echo "$@" >> "%s/keepone";; *) exec /usr/bin/python3 "$@";; esac\n' "$T" > "$T/bin/python3"; chmod +x "$T/bin/python3"
export PATH="$T/bin:$PATH"
export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_PUBLISH_ROOT="$T/pub" PB_KEEP_ONE_ROOT="$T/ko" PB_KEEP_ONE_ROLES=x PB_KEEP_ONE_TOOL="$T/keepone.py"
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x
# the run checks the device's screen before the scenario: this adb names the expected one
printf '#!/bin/sh\ncase "$*" in *"shell wm size"*) echo "Physical size: 400x898" ;; *"shell wm density"*) echo "Physical density: 156" ;; esac\n' > "$T/adb.sh"; chmod +x "$T/adb.sh"; export PB_ADB="$T/adb.sh"
export PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/ascn.sh" PB_LINUX=0 PB_WINDOWS=0 PB_POLL=1
J="$S/journal.tsv"
tl() { cat "$S/tick.log" 2>/dev/null; }
rows() { cut -f2,4 "$J" | grep -c "^$1	$2" || true; }
clean() { rm -f "$T/alog" "$T/llog" "$T/fedlog" "$T/hub" "$T/move" "$T/moved" "$S/superseded-streak"; : > "$T/alog"; }

newc >/dev/null; clean; bash "$SCRIPT"   # baseline

# (a) master moves while the run builds: the run is given up before the device lock
clean; M1="$(newc)"; echo child > "$T/move"
bash "$SCRIPT"; rc=$?; M2="$(cat "$T/moved")"
chk "(a) exit 0" "$rc" 0
chk "(a) SUPERSEDED line names old and new sha" "$(tl | grep -c "SUPERSEDED master ${M1:0:12} -> ${M2:0:12}: master moved before a long step")" 1
chk "(a) journal: SUPERSEDED row for the old sha" "$(rows "$M1" SUPERSEDED)" 1
chk "(a) journal: no OK/FAIL row for the old sha" "$(rows "$M1" OK)$(rows "$M1" FAIL)" 00
chk "(a) the old sha's scenario never ran" "$(grep -c "ascn .*run-${M1:0:12}" "$T/alog")" 0
chk "(a) no hub note for the old sha" "$(grep -c "${M1:0:12}" "$T/hub" 2>/dev/null)" 0
chk "(a) run dir removed" "$(ls -d "$S/run-${M1:0:12}" 2>/dev/null | wc -l)" 0
chk "(a) the new tip ran in the same tick, verdict OK" "$(rows "$M2" OK)" 1
chk "(a) streak reset by the new tip's verdict" "$(cat "$S/superseded-streak")" 0

# (b) master unchanged
clean; M3="$(newc)"; bash "$SCRIPT"
chk "(b) verdict OK" "$(rows "$M3" OK)" 1
chk "(b) no SUPERSEDED line for it" "$(tl | grep -c "SUPERSEDED master ${M3:0:12}")" 0
chk "(b) scenario ran" "$(grep -c "ascn .*run-${M3:0:12}" "$T/alog")" 1

# (c) streak at the max: not given up, the streak resets after the verdict
clean; mkdir -p "$S"; echo 3 > "$S/superseded-streak"; M4="$(newc)"; echo child > "$T/move"
bash "$SCRIPT"
chk "(c) the moved run reached its verdict" "$(rows "$M4" OK)" 1
chk "(c) no SUPERSEDED row for it" "$(rows "$M4" SUPERSEDED)" 0
chk "(c) streak reset" "$(cat "$S/superseded-streak")" 0
# a streak below the max still gives up
clean; echo 1 > "$S/superseded-streak"; M4b="$(newc)"; echo child > "$T/move"
PB_SUPERSEDE_MAX=2 bash "$SCRIPT"
chk "(c) streak 1 of max 2: given up" "$(rows "$M4b" SUPERSEDED)" 1

# (d) PB_SUPERSEDE=0
clean; M5="$(newc)"; echo child > "$T/move"
PB_SUPERSEDE=0 bash "$SCRIPT"
chk "(d) off: verdict OK, no give-up" "$(rows "$M5" OK):$(rows "$M5" SUPERSEDED)" 1:0

# (e) master rewritten: the tip is not a descendant
clean; M6="$(newc)"; echo root > "$T/move"
bash "$SCRIPT"
chk "(e) not a descendant: verdict OK" "$(rows "$M6" OK):$(rows "$M6" SUPERSEDED)" 1:0

# (f) the Linux stage's check point (before the node lane): master moves during the Linux build
clean; M7="$(newc)"; echo child > "$T/move"
PB_LINUX=1 PB_REQUIRED_PLATFORMS=android,linux PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_SPARE_CMD="bash $T/fed.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" bash "$SCRIPT"
chk "(f) linux: given up" "$(rows "$M7" SUPERSEDED):$(rows "$M7" OK)$(rows "$M7" FAIL)" "1:00"
chk "(f) linux: the node was not used for the old sha" "$(grep -c "$M7" "$T/fedlog" 2>/dev/null)" 0

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total"; exit 1
