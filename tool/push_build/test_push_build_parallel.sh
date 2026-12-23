#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_PARALLEL_TEST
# purpose: Check that push_build.sh builds several master tips side by side in slots.
# intent: Fakes only, no real build, no real mount. Covers: a) a newer tip starts while the
#   older run has no verdict yet; b) the older run finishing last leaves master/ (verdict3, SHA)
#   on the newer one while the older one stays in the journal and in its run-<sha12>/;
#   c) two Windows stages and two Android scenarios never overlap (they wait, and the log says
#   "waited <n>s for <lane>"); d) PB_SLOTS=1 builds one at a time and mounts nothing; e) the
#   dispatcher exits when idle, a run directory with a running marker is not pruned;
#   f) overlay slots: mount at acquire, unmount + upper removed at release also for a failing
#   run, no build-base refresh while a slot is mounted, missing fuse-overlayfs = slot 1 only.
#   fuse-overlayfs and fusermount3 are PATH stubs (cp -a lower into the mount dir, calls logged).
# context: Usage: tool/push_build/test_push_build_parallel.sh [script]   (a falsification
#   passes the original, serial script)
# END_PUSH_BUILD_PARALLEL_TEST
set -u
# the test starts a newer tip while an older run waits for a lane; supersede is covered by test_push_build_supersede.sh
export PB_SUPERSEDE=0
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
waitfor() { local i; for i in $(seq 1 900); do eval "$1" && return 0; sleep 0.2; done; return 1; }
waits() { waitfor "grep -q 'tip ${1:0:12} waits' $S/tick.log"; }   # the dispatcher saw that tip and could not start it
evpos() { grep -n -m1 -x -F "$1" "$T/ev" 2>/dev/null | cut -d: -f1; }   # line number of an event, empty if none

C="$T/canon.git"
git -c init.defaultBranch=master init -q --bare "$C"
GE="GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t"
newc() { # a commit adding one file on top of master (or a root one); prints its sha
  local p t n b ix="$T/ix"
  b="$(printf '%s' "$RANDOM$RANDOM" | git -C "$C" hash-object -w --stdin)"
  rm -f "$ix"
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then GIT_INDEX_FILE="$ix" git -C "$C" read-tree "$p"; fi
  GIT_INDEX_FILE="$ix" git -C "$C" update-index --add --cacheinfo "100644,$b,${1:-f$RANDOM.txt}"
  t="$(GIT_INDEX_FILE="$ix" git -C "$C" write-tree)"
  if [ -n "${p:-}" ]; then n="$(env $GE git -C "$C" commit-tree "$t" -p "$p" -m "c $RANDOM")"; else n="$(env $GE git -C "$C" commit-tree "$t" -m root)"; fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}

# ---- stubs -------------------------------------------------------------------------------------
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
# pipeline: logs S/E events; holds while $T/hold.<sha> exists; fails while $T/fail.<sha> exists
cat > "$T/pipe.sh" <<EOF
#!/bin/sh
echo "S \$(echo \$1 | cut -c1-12)" >> "$T/ev"
while [ -e "$T/hold.\$1" ]; do sleep 0.1; done
echo "STAGE stub \$1"
echo "E \$(echo \$1 | cut -c1-12)" >> "$T/ev"
[ ! -e "$T/fail.\$1" ]
EOF
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
mkdir -p "$T/stubs"
cat > "$T/stubs/fuse-overlayfs" <<EOF
#!/bin/sh
# emulates a mount: copies lowerdir into the mount point; records the call
o="\$2"; mnt="\$3"; lower="\${o#lowerdir=}"; lower="\${lower%%,*}"
up="\${o#*upperdir=}"; up="\${up%%,*}"
[ -d "\$up" ] || { echo "stub: upperdir missing" >&2; exit 1; }
[ -e "$T/mount_fail" ] && { echo "fuse: mount refused (test)" >&2; exit 1; }
cp -a "\$lower"/. "\$mnt"/
echo "mount \$(basename \$mnt) upper=\$(basename \$(dirname \$up))" >> "$T/ev"
EOF
cat > "$T/stubs/fusermount3" <<EOF
#!/bin/sh
for a; do mnt="\$a"; done
echo "umount \$(basename \$mnt) upper_exists=\$([ -d "\$(dirname \$mnt)/../x" ] && echo ?)" >> /dev/null
echo "umount \$(basename \$mnt)" >> "$T/ev"
find "\$mnt" -mindepth 1 -delete 2>/dev/null
exit 0
EOF
cat > "$T/stubs/rsync" <<EOF
#!/bin/sh
echo "rsync" >> "$T/ev"
exec /usr/bin/rsync "\$@"
EOF
chmod +x "$T"/stubs/* "$T/hubcap.sh" "$T/pipe.sh"
# a PATH without fuse-overlayfs / fusermount3: symlink farm of the real tools
mkdir -p "$T/nofuse"
# one ln per source directory (a process per file is minutes on a loaded host); /usr/local/bin second, it wins
ln -sf -t "$T/nofuse" /usr/bin/* 2>/dev/null; ln -sf -t "$T/nofuse" /usr/local/bin/* 2>/dev/null
rm -f "$T/nofuse/fuse-overlayfs" "$T/nofuse/fusermount3" "$T/nofuse/fusermount"
REALPATH="$PATH"

export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok" PB_POLL_SEC=1 PB_PIPELINE_CMD="bash $T/pipe.sh"
unset PB_WINDOWS PB_LINUX

# fresh state for one scenario: $S, build tree $WTD, optional frozen base
setup() { # name [base]
  S="$T/state-$1"; WTD="$T/wt-$1"; export PB_STATE="$S" PB_BUILD_TREE="$WTD"
  rm -rf "$S" "$WTD" "$WTD"-2 "$WTD"-3 "$C/worktrees"; : > "$T/ev"; rm -f "$T"/hold.* "$T"/fail.* "$T/mount_fail"
  mkdir -p "$S"
  if [ "${2:-}" = base ]; then mkdir -p "$S/build-base"; echo warm > "$S/build-base/warm.txt"; : > "$S/build-base/.base-ready"; git -C "$C" rev-parse refs/heads/master > "$S/build-base/.base-sha"; echo 3 > "$S/build-base/.base-format"; fi
  PATH="$STUBPATH" bash "$SCRIPT" > /dev/null 2>&1   # baseline tick: records the current tip, builds nothing
}
STUBPATH="$T/stubs:$REALPATH"
J() { echo "$S/journal.tsv"; }
dispatcher() { PATH="${1:-$STUBPATH}" bash "$SCRIPT" > "$T/disp.out" 2>&1 & DP=$!; }

newc a0.txt > /dev/null

# ================= a + b: B starts while A has no verdict; A finishes last =====================
setup ab base
A="$(newc)"; touch "$T/hold.$A"
dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"; chk "a: A started" "$([ -n "$(evpos "S ${A:0:12}")" ] && echo y)" y
B="$(newc)"
waitfor "[ -n \"\$(evpos 'S ${B:0:12}')\" ]"
chk "a: B started before A's verdict" "$([ -n "$(evpos "S ${B:0:12}")" ] && [ -z "$(evpos "E ${A:0:12}")" ] && echo y)" y
chk "a: A has no journal line yet" "$(grep -c "$A" "$(J)")" 0
chk "a: B runs in its own overlay slot (mounted)" "$([ -n "$(evpos 'mount wt-ab-2 upper=slot-2')" ] && echo y)" y
waitfor "[ -n \"\$(evpos 'E ${B:0:12}')\" ]"; waitfor "grep -q '$B' $(J)"
chk "b: B has its verdict while A is still held" "$(grep -c "$B.*OK" "$(J)")" 1
chk "b: B published first" "$(cat "$S/master/SHA")" "$B"
rm -f "$T/hold.$A"
wait "$DP"
chk "b: A is in the journal" "$(awk -F'\t' -v s="$A" '$2==s && $4=="OK"' "$(J)" | wc -l)" 1
chk "b: master/SHA is still B" "$(cat "$S/master/SHA")" "$B"
chk "b: master/run.log is B's (verdict3 has no sha: the stage line does)" "$(grep -c "STAGE stub $B" "$S/master/run.log")" 1
chk "b: master/run.log is not A's" "$(grep -c "STAGE stub $A" "$S/master/run.log")" 0
chk "b: master/verdict3 exists" "$(ls "$S/master/verdict3" 2>/dev/null | wc -l)" 1
chk "b: A keeps its run-<sha12>/" "$(ls "$S/run-${A:0:12}/run.log" 2>/dev/null | wc -l)" 1
chk "b: B has its run-<sha12>/" "$(ls "$S/run-${B:0:12}/run.log" 2>/dev/null | wc -l)" 1
chk "b: A's verdict file is in its own run dir" "$(ls "$S/run-${A:0:12}/verdict3" 2>/dev/null | wc -l)" 1
chk "b: no running marker left" "$(ls "$S/running" 2>/dev/null | wc -l)" 0
chk "b: dispatcher ended" "$(kill -0 "$DP" 2>/dev/null && echo alive || echo gone)" gone

# ================= f: overlay lifecycle ========================================================
chk "f: slot 2 unmounted after its run" "$([ -n "$(evpos 'umount wt-ab-2')" ] && echo y)" y
chk "f: unmount after mount" "$([ "$(evpos 'umount wt-ab-2')" -gt "$(evpos 'mount wt-ab-2 upper=slot-2')" ] && echo y)" y
chk "f: upper removed after the run" "$(ls -d "$S"/slot-2/upper 2>/dev/null | wc -l)" 0
chk "f: work removed after the run" "$(ls -d "$S"/slot-2/work 2>/dev/null | wc -l)" 0
chk "f: build-base is untouched" "$(cat "$S/build-base/warm.txt")" warm
chk "f: no slot registered in the canon's git dir" "$(ls "$C/worktrees" 2>/dev/null | grep -c slot-)" 0
chk "f: the slot's own git dir removed after the run" "$(ls -d "$S"/slot-2/git 2>/dev/null | wc -l)" 0

# failing run in slot 2: unmount and upper removal on failure as well
setup fail base
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
B="$(newc)"; touch "$T/fail.$B"
waitfor "[ -n \"\$(evpos 'E ${B:0:12}')\" ]"; rm -f "$T/hold.$A"; wait "$DP"
chk "f: failing run recorded FAIL" "$(awk -F'\t' -v s="$B" '$2==s && $4=="FAIL"' "$(J)" | wc -l)" 1
chk "f: failing run: mounted" "$([ -n "$(evpos 'mount wt-fail-2 upper=slot-2')" ] && echo y)" y
chk "f: failing run: unmounted" "$([ -n "$(evpos 'umount wt-fail-2')" ] && echo y)" y
chk "f: failing run: upper removed" "$(ls -d "$S"/slot-2/upper 2>/dev/null | wc -l)" 0

# a mount that fails: one line "slot 2 unavailable: ...", slot 1 carries on, nothing mounted
setup mfail base
touch "$T/mount_fail"; A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
B="$(newc)"; waits "$B"; rm -f "$T/hold.$A"; wait "$DP"
chk "f: failed mount: logged as unavailable with the reason" "$(grep -c 'slot 2 unavailable: mount failed' "$S/tick.log" 2>/dev/null)" 1
chk "f: failed mount: both shas still built through slot 1" "$(awk -F'\t' -v a="$A" -v b="$B" '($2==a||$2==b)&&$4=="OK"' "$(J)" | wc -l)" 2
chk "f: failed mount: upper removed" "$(ls -d "$S"/slot-2/upper 2>/dev/null | wc -l)" 0

# missing fuse-overlayfs: only slot 1; B waits for A (serial)
setup nofuse base
A="$(newc)"; touch "$T/hold.$A"; dispatcher "$T/nofuse"
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
B="$(newc)"; waits "$B"
chk "f: no fuse: B does not start while A holds slot 1" "$([ -z "$(evpos "S ${B:0:12}")" ] && echo y)" y
rm -f "$T/hold.$A"; wait "$DP"
chk "f: no fuse: B built after A" "$([ "$(evpos "S ${B:0:12}")" -gt "$(evpos "E ${A:0:12}")" ] && echo y)" y
chk "f: no fuse: nothing was mounted" "$(grep -c '^mount ' "$T/ev")" 0
chk "f: no fuse: reason logged once" "$(grep -c 'slot 2 unavailable: fuse-overlayfs is not installed' "$S/tick.log")" 1

# base-build missing: slots k>=2 are unavailable even with the tools
setup nobase
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"; B="$(newc)"; waits "$B"
chk "f: no build-base: B waits for slot 1" "$([ -z "$(evpos "S ${B:0:12}")" ] && echo y)" y
chk "f: no build-base: reason logged" "$(grep -c 'slot 2 unavailable: build-base does not exist' "$S/tick.log")" 1
rm -f "$T/hold.$A"; wait "$DP"; chk "f: no build-base: nothing mounted" "$(grep -c '^mount ' "$T/ev")" 0

# base of an older format (format 2 here: .dart_tool/hooks_runner of slot 1 inside; format 1 had gradle/cmake outputs): no mount on it, refreshed after slot 1
setup oldfmt base
echo 2 > "$S/build-base/.base-format"; mkdir -p "$S/build-base/build/linux"; echo stale > "$S/build-base/build/linux/CMakeCache.txt"
mkdir -p "$S/build-base/.dart_tool/hooks_runner/shared/x/build"; echo stale > "$S/build-base/.dart_tool/hooks_runner/shared/x/build/CMakeCache.txt"
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"; B="$(newc)"; waits "$B"
chk "f: old base format: B waits for slot 1" "$([ -z "$(evpos "S ${B:0:12}")" ] && echo y)" y
chk "f: old base format: reason logged" "$(grep -c 'slot 2 unavailable: build-base predates format 3' "$S/tick.log")" 1
rm -f "$T/hold.$A"; wait "$DP"
chk "f: old base format: nothing mounted" "$(grep -c '^mount ' "$T/ev")" 0
chk "f: old base format: refreshed to format 3" "$(cat "$S/build-base/.base-format" 2>/dev/null)" 3
chk "f: old base format: stale cmake output gone" "$(ls "$S/build-base/build/linux" 2>/dev/null | wc -l)" 0
chk "f: old base format: stale hooks_runner gone" "$(ls -d "$S/build-base/.dart_tool/hooks_runner" 2>/dev/null | wc -l)" 0

# base of the current format that still carries build/rust_builder (refreshed before build/ stopped being inherited): no mount, refreshed
setup rustbase base
mkdir -p "$S/build-base/build/rust_builder/intermediates"; echo stale > "$S/build-base/build/rust_builder/intermediates/stale"
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"; B="$(newc)"; waits "$B"
chk "f: base with build/: B waits for slot 1" "$([ -z "$(evpos "S ${B:0:12}")" ] && echo y)" y
chk "f: base with build/: reason logged" "$(grep -c 'slot 2 unavailable: build-base carries build/ outputs' "$S/tick.log")" 1
rm -f "$T/hold.$A"; wait "$DP"
chk "f: base with build/: nothing mounted" "$(grep -c '^mount ' "$T/ev")" 0
chk "f: base with build/: refreshed, build/rust_builder gone" "$(ls -d "$S/build-base/build/rust_builder" 2>/dev/null | wc -l)$(grep -c 'build-base: refreshed' "$S/tick.log")" 01

# base refresh: only when nothing is mounted (after the dispatcher), never between a mount and its unmount
setup refresh base
# slot 1 tree with gradle/cmake output dirs, cargo output, and ordinary dirs; the base gets a stale gradle dir under the mount
# (a base with build/ content before the mount is refused: see "base with build/" above)
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"; B="$(newc)"
waitfor "[ -n \"\$(evpos 'mount wt-refresh-2 upper=slot-2')\" ]"
: > "$S/base-refresh-wanted"; echo newer > "$WTD/warm2.txt"
mkdir -p "$WTD/build/app/outputs" "$WTD/build/linux" "$WTD/build/rust_builder" "$WTD/.dart_tool" "$WTD/src" "$S/build-base/build/app"; echo old > "$S/build-base/build/app/old"
mkdir -p "$WTD/.dart_tool/hooks_runner/shared/x/build"; echo c > "$WTD/.dart_tool/hooks_runner/shared/x/build/CMakeCache.txt"; echo '{}' > "$WTD/.dart_tool/package_config.json"
mkdir -p "$S/build-base/build/rust_builder/intermediates"; echo stale > "$S/build-base/build/rust_builder/intermediates/stale"
mkdir -p "$S/build-base/.dart_tool/hooks_runner/shared/old"; echo s > "$S/build-base/.dart_tool/hooks_runner/shared/old/s"
echo x > "$WTD/build/app/outputs/x"; echo y > "$WTD/build/linux/y"; echo z > "$WTD/build/rust_builder/z"; echo a > "$WTD/.dart_tool/a"; echo b > "$WTD/src/b"
rm -f "$T/hold.$A"; wait "$DP"
chk "f: refresh did run once everything was released" "$([ -n "$(evpos rsync)" ] && echo y)" y
chk "f: refresh only after the unmount" "$([ "$(evpos rsync)" -gt "$(evpos 'umount wt-refresh-2')" ] && echo y)" y
chk "f: base got the slot-1 tree" "$(cat "$S/build-base/warm2.txt" 2>/dev/null)" newer
chk "f: base keeps .dart_tool, src" "$(cat "$S/build-base/.dart_tool/a" "$S/build-base/src/b" 2>/dev/null | tr '\n' ' ')" "a b "
chk "f: base has no build/rust_builder (slot-1 one not inherited, stale one in the base removed)" "$(ls -d "$S/build-base/build/rust_builder" 2>/dev/null | wc -l)" 0
chk "f: base has no build/app, no build/linux (gradle/cmake outputs, incl. a stale one)" "$(ls -d "$S/build-base/build/app" "$S/build-base/build/linux" 2>/dev/null | wc -l)" 0
chk "f: base has package_config.json but no .dart_tool/hooks_runner (incl. a stale one)" "$(ls "$S/build-base/.dart_tool/package_config.json" 2>/dev/null | wc -l)$(ls -d "$S/build-base/.dart_tool/hooks_runner" 2>/dev/null | wc -l)" 10
chk "f: base .git is not copied" "$(ls -d "$S/build-base/.git" 2>/dev/null | wc -l)" 0
chk "f: base sha is slot 1's HEAD" "$(cat "$S/build-base/.base-sha")" "$(git -C "$WTD" rev-parse HEAD)"
chk "f: refresh flag cleared" "$(ls "$S/base-refresh-wanted" 2>/dev/null | wc -l)" 0

# stale mount of an earlier dispatcher: cleaned at start
setup stale base
mkdir -p "$S/slot-2/upper" "$S/slot-2/work" "$WTD-2"; echo junk > "$S/slot-2/upper/junk"; echo "999999" > "$S/slot-2/mounted"; echo junk > "$WTD-2/junk"
newc > /dev/null; dispatcher; wait "$DP"
chk "f: stale: unmounted at dispatcher start" "$([ -n "$(evpos 'umount wt-stale-2')" ] && echo y)" y
chk "f: stale: upper cleared" "$(ls -d "$S"/slot-2/upper 2>/dev/null | wc -l)" 0

# slot whose lock is held (an in-flight run, e.g. after an exec handover): its overlay is not stale, not unmounted
setup lockedslot base
mkdir -p "$S/slot-2/upper" "$S/slot-2/work" "$WTD-2"; echo keep > "$S/slot-2/upper/keep"; echo "999999" > "$S/slot-2/mounted"
( exec 8> "$S/slot-2.lock"; flock 8; : > "$T/slotlocked"; while [ -e "$T/slotlocked" ]; do sleep 0.1; done ) 9>&- & SLH=$!
waitfor "[ -e $T/slotlocked ]"
PATH="$STUBPATH" bash "$SCRIPT" > /dev/null 2>&1
chk "f: locked slot: not unmounted" "$(grep -c '^umount wt-lockedslot-2' "$T/ev")" 0
chk "f: locked slot: upper kept" "$(cat "$S/slot-2/upper/keep" 2>/dev/null)" keep
chk "f: locked slot: not logged as stale" "$(grep -c 'slot 2: stale mount' "$S/tick.log" 2>/dev/null)" 0
rm -f "$T/slotlocked"; wait "$SLH"
PATH="$STUBPATH" bash "$SCRIPT" > /dev/null 2>&1
chk "f: lock released: the stale slot is cleaned" "$(ls -d "$S"/slot-2/upper 2>/dev/null | wc -l)" 0
chk "f: lock released: unmounted" "$([ -n "$(evpos 'umount wt-lockedslot-2')" ] && echo y)" y

# build-base without .base-format and no run in flight: refreshed at tick start, before the first START
setup tickref base
rm -f "$S/build-base/.base-format"
git -C "$C" worktree add -q --detach "$WTD" "$(git -C "$C" rev-parse refs/heads/master)"; echo fromslot1 > "$WTD/slot1.txt"
A="$(newc)"; PATH="$STUBPATH" bash "$SCRIPT" > /dev/null 2>&1
lr="$(grep -n 'build-base: refreshed' "$S/tick.log" | head -1 | cut -d: -f1)"; ls_="$(grep -n ' START ' "$S/tick.log" | head -1 | cut -d: -f1)"
chk "g0: refreshed at tick start, logged" "$(grep -c 'build-base: refreshed from .* (at tick start)' "$S/tick.log")" 1
chk "g0: refresh logged before the first START" "$([ -n "$lr" ] && [ -n "$ls_" ] && [ "$lr" -lt "$ls_" ] && echo y)" y
chk "g0: base is format 3 now and carries slot 1's tree" "$(cat "$S/build-base/.base-format" 2>/dev/null)$(cat "$S/build-base/slot1.txt" 2>/dev/null)" 3fromslot1
chk "g0: the tip was built" "$(awk -F'\t' -v s="$A" '$2==s && $4=="OK"' "$(J)" | wc -l)" 1

# ================= d: PB_SLOTS=1 ================================================================
setup one base
export PB_SLOTS=1
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"; B="$(newc)"; waits "$B"
chk "d: slots=1: B does not start while A runs" "$([ -z "$(evpos "S ${B:0:12}")" ] && echo y)" y
rm -f "$T/hold.$A"; wait "$DP"
chk "d: slots=1: B built after A ended" "$([ "$(evpos "S ${B:0:12}")" -gt "$(evpos "E ${A:0:12}")" ] && echo y)" y
chk "d: slots=1: both OK in the journal" "$(awk -F'\t' -v a="$A" -v b="$B" '($2==a||$2==b)&&$4=="OK"' "$(J)" | wc -l)" 2
chk "d: slots=1: nothing mounted" "$(grep -c '^mount ' "$T/ev")" 0
chk "d: slots=1: master is B" "$(cat "$S/master/SHA")" "$B"
# the stock case, tick after tick: one new tip, one build, same files as before
M="$(newc)"; PATH="$STUBPATH" bash "$SCRIPT" > /dev/null 2>&1
chk "d: slots=1: plain tick builds the tip once" "$(grep -c "^S ${M:0:12}" "$T/ev")" 1
chk "d: slots=1: master/run.log and verdict3 exist" "$(ls "$S/master/run.log" "$S/master/verdict3" 2>/dev/null | wc -l)" 2
PATH="$STUBPATH" bash "$SCRIPT" > /dev/null 2>&1
chk "d: slots=1: same tip is not built again" "$(grep -c "^S ${M:0:12}" "$T/ev")" 1
unset PB_SLOTS

# ================= e: idle exit, running marker, prune =========================================
setup idle base
# a tip poll of an hour: a dispatcher that waits a tick before leaving is killed by the timeout
PB_POLL_SEC=3600 PATH="$STUBPATH" timeout 120 bash "$SCRIPT" > /dev/null 2>&1; rc=$?
chk "e: idle dispatcher exits by itself, without waiting for a tip poll" "$rc" 0
mkdir -p "$S/running" "$S/run-aaaaaaaaaaaa" "$S/run-bbbbbbbbbbbb" "$S/run-cccccccccccc"
for d in a b c; do echo x > "$S/run-$(printf "$d%.0s" $(seq 12))/f"; done
sleep 1 & LIVE=$!; echo "$LIVE" > "$S/running/aaaaaaaaaaaa0000000000000000000000000000"
newc > /dev/null; PB_RUN_KEEP=0 PATH="$STUBPATH" bash "$SCRIPT" > /dev/null 2>&1
kill $LIVE 2>/dev/null
chk "e: run dir with a running marker is not pruned (the builder is alive)" "$(ls "$S/run-aaaaaaaaaaaa/f" 2>/dev/null | wc -l)" 1
chk "e: older run dir without marker is pruned" "$(ls -d "$S/run-bbbbbbbbbbbb" 2>/dev/null | wc -l)" 0
chk "e: build-base is not pruned" "$(cat "$S/build-base/warm.txt")" warm
chk "e: the tick built the tip too" "$(ls -d "$S"/run-[0-9a-f]*/ 2>/dev/null | wc -l)" 2
# a run dir that outlives rm -rf (a mount left inside by a killed run) is "PRUNE failed", never "removed"
mkdir -p "$S/run-dddddddddddd"; echo x > "$S/run-dddddddddddd/f"; touch -d '2001-01-01' "$S/run-dddddddddddd"
printf '#!/bin/sh\ncase "$*" in *run-dddddddddddd*) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v rm)" > "$T/stubs/rm"; chmod +x "$T/stubs/rm"
newc > /dev/null; PB_RUN_KEEP=0 PATH="$STUBPATH" bash "$SCRIPT" > /dev/null 2>&1
rm -f "$T/stubs/rm"
chk "e: undeletable run dir is logged as failed" "$(grep -c 'PRUNE failed run-dddddddddddd: still present' "$S/tick.log")" 1
chk "e: undeletable run dir is never logged as removed" "$(grep -c 'PRUNE removed run-dddddddddddd' "$S/tick.log")" 0

# ================= g, h, i: build-base refreshed inside the slot-1 run ==========================
# pipeline that also records the android build like the real one does (that is what asks for a refresh)
cat > "$T/pipe2.sh" <<EOF
#!/bin/sh
echo "S \$(echo \$1 | cut -c1-12)" >> "$T/ev"
while [ -e "$T/hold.\$1" ]; do sleep 0.1; done
echo "STAGE stub \$1"
echo "E \$(echo \$1 | cut -c1-12)" >> "$T/ev"
[ -e "$T/fail.\$1" ] && exit 1
echo "\$1" > "\$PB_STATE/built.android"
EOF
export PB_SLOTS=3 PB_PIPELINE_CMD="bash $T/pipe2.sh"
# (g) no build-base, tips keep coming: the first OK slot-1 run makes build-base while the dispatcher is still busy
setup g
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
B="$(newc)"; touch "$T/hold.$B"
waitfor "grep -q 'tip ${B:0:12} waits' $S/tick.log"
chk "g: before any build-base B waits for slot 1" "$([ -z "$(evpos "S ${B:0:12}")" ] && echo y)" y
chk "g: no build-base yet" "$(ls "$S/build-base/.base-ready" 2>/dev/null | wc -l)" 0
rm -f "$T/hold.$A"
waitfor "[ -n \"\$(evpos 'S ${B:0:12}')\" ]"
chk "g: dispatcher is still running (B in progress)" "$(kill -0 "$DP" 2>/dev/null && echo alive || echo gone)" alive
chk "g: build-base is ready although the dispatcher never went idle" "$([ -f "$S/build-base/.base-ready" ] && echo y)" y
chk "g: refresh happened before B started" "$([ "$(evpos rsync)" -lt "$(evpos "S ${B:0:12}")" ] && echo y)" y
chk "g: refresh logged as in slot-1 run" "$(grep -c 'build-base: refreshed from .* at .* (in slot-1 run)' "$S/tick.log")" 1
chk "g: flag cleared" "$(ls "$S/base-refresh-wanted" 2>/dev/null | wc -l)" 0
C3="$(newc)"; touch "$T/hold.$C3"
waitfor "[ -n \"\$(evpos 'S ${C3:0:12}')\" ]"
chk "g: next tip goes to slot 2 (overlay mounted)" "$([ -n "$(evpos 'mount wt-g-2 upper=slot-2')" ] && echo y)" y
chk "g: next tip did not wait for a slot" "$(grep -c "tip ${C3:0:12} waits" "$S/tick.log")" 0
rm -f "$T/hold.$B" "$T/hold.$C3"; wait "$DP"
chk "g: all three OK" "$(awk -F'\t' -v a="$A" -v b="$B" -v c="$C3" '($2==a||$2==b||$2==c)&&$4=="OK"' "$(J)" | wc -l)" 3

# (h) an overlay slot is mounted at refresh time: skipped, flag kept, base unchanged; idle step is the second chance
setup h base
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
B="$(newc)"; touch "$T/hold.$B"
waitfor "[ -n \"\$(evpos 'mount wt-h-2 upper=slot-2')\" ]"
rm -f "$T/hold.$A"
waitfor "grep -q 'refresh skipped in slot-1 run, an overlay slot is mounted' $S/tick.log"
chk "h: in-run refresh skipped with the log line" "$(grep -c 'build-base: refresh skipped in slot-1 run, an overlay slot is mounted' "$S/tick.log")" 1
chk "h: no rsync ran" "$(grep -c '^rsync$' "$T/ev")" 0
chk "h: flag kept" "$(ls "$S/base-refresh-wanted" 2>/dev/null | wc -l)" 1
chk "h: base unchanged" "$(ls "$S/build-base" | tr '\n' ' ')" "warm.txt "
chk "h: base sha unchanged" "$(cat "$S/build-base/.base-sha")" "$(git -C "$C" rev-parse "${A}^")"
rm -f "$T/hold.$B"; wait "$DP"
chk "h: idle step refreshed once the overlay was gone" "$([ -n "$(evpos rsync)" ] && [ "$(evpos rsync)" -gt "$(evpos 'umount wt-h-2')" ] && echo y)" y
chk "h: flag cleared by the idle step" "$(ls "$S/base-refresh-wanted" 2>/dev/null | wc -l)" 0

# (i) refresh lock held: slot >=2 is not handed out (overlay_ready says why), slot 1 still is
setup i base
: > "$T/lockhold"; rm -f "$T/locked"
( exec 8> "$S/base-refresh.lock"; flock 8; : > "$T/locked"; while [ -e "$T/lockhold" ]; do sleep 0.1; done ) 9>&- & LH=$!
waitfor "[ -e $T/locked ]"
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
chk "i: slot 1 is handed out while the refresh lock is held" "$([ -n "$(evpos "S ${A:0:12}")" ] && echo y)" y
B="$(newc)"; touch "$T/hold.$B"
waitfor "grep -q 'slot 2 unavailable: build-base is being refreshed' $S/tick.log"
chk "i: reason logged by pick_slot" "$(grep -c 'slot 2 unavailable: build-base is being refreshed' "$S/tick.log")" 1
chk "i: B is not given slot 2 (no mount)" "$(grep -c '^mount ' "$T/ev")" 0
chk "i: B has not started" "$([ -z "$(evpos "S ${B:0:12}")" ] && echo y)" y
rm -f "$T/lockhold"; wait "$LH"
waitfor "[ -n \"\$(evpos 'mount wt-i-2 upper=slot-2')\" ]"
chk "i: after the lock is released B gets slot 2" "$([ -n "$(evpos 'mount wt-i-2 upper=slot-2')" ] && echo y)" y
rm -f "$T/hold.$A" "$T/hold.$B"; wait "$DP"
unset PB_SLOTS; export PB_PIPELINE_CMD="bash $T/pipe.sh"

# ================= c: lanes never overlap ======================================================
unset PB_PIPELINE_CMD
export PB_WINDOWS=1 PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x PB_WIN_HOMESERVER=http://hs.example
# the run checks the device's screen before the scenario: this adb names the expected one
printf '#!/bin/sh\ncase "$*" in *"shell wm size"*) echo "Physical size: 400x898" ;; *"shell wm density"*) echo "Physical density: 156" ;; esac\n' > "$T/adb.sh"; chmod +x "$T/adb.sh"; export PB_ADB="$T/adb.sh"
printf 'x\n' > "$T/stand.acc"; export STAND_ACCOUNTS_FILE="$T/stand.acc"
# each stage takes a mkdir lock of its own while it runs: a second one at the same time is a violation
# The stub does not sleep for a fixed time: it blocks on a gate file until the test has SEEN the other run
# waiting for this lane, so the overlap does not depend on scheduler timing (host load).
lane_stub() { # file lane gate-ignored body
  cat > "$1" <<EOF
if ! mkdir "$T/in.$2" 2>/dev/null; then echo "$2 overlap" >> "$T/viol"; fi
until [ -e "$T/release.$2" ]; do sleep 0.2; done
$4
rmdir "$T/in.$2" 2>/dev/null
EOF
}
printf 'echo ping\n' > "$T/ping.sh"; printf 'true\n' > "$T/ret.sh"
printf 'echo "OK guest_release: sha=abc zip=z sha256=00"\n' > "$T/winbuild.sh"
lane_stub "$T/winscn.sh" win - 'echo "SCENARIO: OK steps=7/7"'
printf 'echo apk > "$3/app-x86_64-release.apk"\necho apk > "$3/app-arm64-v8a-release.apk"\n' > "$T/abuild.sh"
lane_stub "$T/ascn.sh" scn - 'true'
export PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_EXIT_GUARD_CMD=true PB_WIN_SCENARIO_CMD="bash $T/winscn.sh" PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/ascn.sh"
printf 'echo "$1 $2" >> /dev/null\n' > /dev/null
setup lanes base; rm -f "$T/viol" "$T"/release.*
# lane_waiters <lock file>: lane_acquire's holder helper is one `bash -c` that carries the lock file path in its
# arguments; the holder and every waiter are such a process, so >=2 of them = a run is blocked on the lane.
# The [x] bracket keeps this grep from matching its own command line.
lane_waiters() { ps -eo args= | grep -c "bash -c .*[${1:0:1}]${1:1}"; }
A="$(newc lib/a.dart)"; dispatcher
waitfor "[ -d $S/running ] && [ -n \"\$(ls $S/running 2>/dev/null)\" ]"; sleep 1
B="$(newc lib/b.dart)"
# (device lane first: a run takes the device for its scenario before the guest) release a lane only after the second run has been seen blocked on it (then 3 s more: the "waited >=2s" line needs it)
( for lane in scn win; do
    case $lane in win) lf="$S/windows-guest.lock";; scn) lf="$T/dev.lock";; esac
    waitfor "[ \"\$(lane_waiters $lf)\" -ge 2 ]" && sleep 3
    : > "$T/release.$lane"
  done ) & REL=$!
wait "$DP"; wait "$REL"
chk "c: both runs reached a verdict" "$(awk -F'\t' -v a="$A" -v b="$B" '($2==a||$2==b)' "$(J)" | wc -l)" 2
chk "c: Windows stages never overlapped, nor Android scenarios" "$(cat "$T/viol" 2>/dev/null | tr '\n' ' ')" ""
chk "c: both runs went through the guest lane" "$(grep -c 'windows-guest: waited' "$S/tick.log")" 2
chk "c: a run waited >=2s for the guest and its stage log says so" "$([ "$(cat "$S"/run-*/windows/lane.log 2>/dev/null | grep -c 'STAGE windows waited [2-9][0-9]*s for windows-guest')" -ge 1 ] && echo y)" y
chk "c: a run waited >=2s for the device and its log says so" "$([ "$(cat "$S"/run-*/run.log 2>/dev/null | grep -c 'STAGE scenario waited [1-9][0-9]*s for android-device')" -ge 1 ] && echo y)" y
chk "c: the waiting run was not failed by the wait" "$(awk -F'\t' '$4=="OK"' "$(J)" | wc -l)" "$(awk -F'\t' -v a="$A" -v b="$B" '($2==a||$2==b)' "$(J)" | wc -l)"

if [ "$fail" = 0 ]; then echo "test_push_build_parallel: $total/$total ok"; else echo "test_push_build_parallel: $((total-fail))/$total ok, $fail FAILED:$names"; exit 1; fi
