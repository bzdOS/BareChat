#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_SELFUPDATE_TEST
# purpose: Check that the push_build dispatcher does not stay on old code while master moves on, and never stalls for it.
# intent: Fakes only (stub pipeline, fuse-overlayfs/fusermount3 PATH stubs, temp STATE and bare CANON, no real build).
#   The script under test is wrapped in two variants (V1, V2 = V1 plus a comment) that log "<pid> <blob>" to
#   $STATE/code.marker at start and export their blob to the pipeline. Covers: a) master gets a commit that
#   changes tool/push_build/push_build.sh while two runs are active (one in an overlay slot): the dispatcher
#   hands over IN THE SAME PROCESS (same pid, exec), the new tip starts at once under the new blob without any
#   run ending, the runs in flight are not killed and keep their slot (overlay not unmounted), the dispatcher
#   lock stays held (a second dispatcher exits at once), the runs hold no fd 9, the dispatcher exits only after
#   all runs are done; x) the new blob cannot be exec'd (not valid bash): one failure line, drain as before, no
#   loop; b) master gets a commit that does not change the script: the new tip starts as before and nothing is
#   logged about code.
# context: Usage: tool/push_build/test_push_build_selfupdate.sh [script]
# END_PUSH_BUILD_SELFUPDATE_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
waitfor() { local i; for i in $(seq 1 900); do eval "$1" && return 0; sleep 0.2; done; return 1; }
evpos() { grep -n -m1 -x -F "$1" "$T/ev" 2>/dev/null | cut -d: -f1; }

C="$T/canon.git"
git -c init.defaultBranch=master init -q --bare "$C"
GE="GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t"
PBPATH=tool/push_build/push_build.sh
newc() { # [path blob]: commit on top of master adding a file (or setting path to blob); prints sha
  local p t n b ix="$T/ix" path="${1:-f$RANDOM.txt}"
  b="${2:-$(printf '%s' "$RANDOM$RANDOM" | git -C "$C" hash-object -w --stdin)}"
  rm -f "$ix"
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then GIT_INDEX_FILE="$ix" git -C "$C" read-tree "$p"; fi
  GIT_INDEX_FILE="$ix" git -C "$C" update-index --add --cacheinfo "100644,$b,$path"
  t="$(GIT_INDEX_FILE="$ix" git -C "$C" write-tree)"
  if [ -n "${p:-}" ]; then n="$(env $GE git -C "$C" commit-tree "$t" -p "$p" -m "c $RANDOM")"; else n="$(env $GE git -C "$C" commit-tree "$t" -m root)"; fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}

printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
cat > "$T/pipe.sh" <<PIPE
#!/bin/sh
s12=\$(echo \$1 | cut -c1-12)
echo "S \$s12" >> "$T/ev"
echo "\${PB_CODE_BLOB:-none}" > "$T/blob.\$s12"
if [ -e /proc/\$\$/fd/9 ]; then echo open > "$T/fd9.\$s12"; else echo closed > "$T/fd9.\$s12"; fi
while [ -e "$T/hold.\$1" ]; do sleep 0.1; done
echo "E \$s12" >> "$T/ev"
PIPE
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
mkdir -p "$T/stubs"
cat > "$T/stubs/fuse-overlayfs" <<STUB
#!/bin/sh
o="\$2"; mnt="\$3"; lower="\${o#lowerdir=}"; lower="\${lower%%,*}"
cp -a "\$lower"/. "\$mnt"/
echo "mount \$(basename \$mnt)" >> "$T/ev"
STUB
cat > "$T/stubs/fusermount3" <<STUB
#!/bin/sh
for a; do mnt="\$a"; done
echo "umount \$(basename \$mnt)" >> "$T/ev"
find "\$mnt" -mindepth 1 -delete 2>/dev/null
exit 0
STUB
chmod +x "$T/hubcap.sh" "$T/pipe.sh" "$T"/stubs/*
export PATH="$T/stubs:$PATH"
export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok" PB_POLL_SEC=1 PB_PIPELINE_CMD="bash $T/pipe.sh" PB_SLOTS=3
unset PB_WINDOWS PB_LINUX

# V1: the script under test plus a start marker (inner copy only) and its blob exported to the pipeline;
# V2: V1 plus a comment = another blob, still the same behaviour
V1="$T/v1.sh"; V2="$T/v2.sh"
awk '{print} /^SELF="\$\(readlink -f "\$0"\)"$/ {print "if [ -n \"${PB_SELF_COPY:-}\" ]; then export PB_CODE_BLOB=\"$(git hash-object \"$SELF\")\"; echo \"$$ $PB_CODE_BLOB\" >> \"$PB_STATE/code.marker\"; fi"}' "$SCRIPT" > "$V1"
{ cat "$V1"; echo "# second blob"; } > "$V2"
chmod +x "$V1" "$V2"
V1BLOB="$(git -C "$C" hash-object -w "$V1")"; V2BLOB="$(git -C "$C" hash-object -w "$V2")"
chk "variants differ and V1 carries the marker line" "$([ "$V1BLOB" != "$V2BLOB" ] && [ "$(grep -c 'code.marker' "$V1")" = 1 ] && echo y)" y

setup() { # name [base]
  S="$T/state-$1"; export PB_STATE="$S" PB_BUILD_TREE="$T/wt-$1"
  rm -rf "$S" "$T/wt-$1" "$T/wt-$1-2" "$T/wt-$1-3" "$C/worktrees"; : > "$T/ev"; rm -f "$T"/hold.* "$T"/blob.* "$T"/fd9.*; mkdir -p "$S"
  if [ "${2:-}" = base ]; then mkdir -p "$S/build-base"; echo warm > "$S/build-base/warm.txt"; : > "$S/build-base/.base-ready"; git -C "$C" rev-parse refs/heads/master > "$S/build-base/.base-sha"; echo 3 > "$S/build-base/.base-format"; fi
  bash "$V1" > /dev/null 2>&1   # baseline tick
  rm -f "$S/code.marker"
}
dispatcher() { bash "$V1" > "$T/disp.out" 2>&1 & DP=$!; }
# canon master carries the script under test, so the dispatcher starts "up to date"
newc "$PBPATH" "$V1BLOB" > /dev/null

# ---- a: master changes the script while runs are active: hand over in the same process -------
setup a base
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
B="$(newc)"; touch "$T/hold.$B"
waitfor "[ -n \"\$(evpos 'mount wt-a-2')\" ] && [ -n \"\$(evpos 'S ${B:0:12}')\" ]"   # the slot is mounted before its pipeline starts
chk "a: A started" "$([ -n "$(evpos "S ${A:0:12}")" ] && echo y)" y
chk "a: B started in the overlay slot, A still running" "$([ -n "$(evpos "S ${B:0:12}")" ] && [ -z "$(evpos "E ${A:0:12}")" ] && echo y)" y
chk "a: one start marker so far" "$(wc -l < "$S/code.marker")" 1
chk "a: precondition: slot 1 has a worktree (a refresh could run)" "$([ -e "$T/wt-a/.git" ] && echo y)" y
: > "$S/base-refresh-wanted"   # the new code's tick start would refresh now if nothing were in flight
C3="$(newc "$PBPATH" "$V2BLOB")"
waitfor "[ -n \"\$(evpos 'S ${C3:0:12}')\" ]"
chk "a: new tip started while A and B are still running" "$([ -n "$(evpos "S ${C3:0:12}")" ] && [ -z "$(evpos "E ${A:0:12}")" ] && [ -z "$(evpos "E ${B:0:12}")" ] && echo y)" y
chk "a: handover line logged once, names old and new blob, counts the runs" "$(grep -c "dispatcher code is behind master (${V1BLOB:0:12} -> ${V2BLOB:0:12}): handing over to the new code, 2 run(s) in flight keep running" "$S/tick.log")" 1
chk "a: tick start of the new code did not refresh the base under the runs in flight" "$(grep -c 'build-base: refresh' "$S/tick.log")" 0
chk "a: base untouched" "$(ls "$S/build-base" | tr '\n' ' ')" "warm.txt "
chk "a: no drain line" "$(grep -c 'draining' "$S/tick.log")" 0
chk "a: two code starts: old blob then new blob" "$(awk '{print $2}' "$S/code.marker" | tr '\n' ' ')" "$V1BLOB $V2BLOB "
chk "a: same dispatcher pid before and after (exec, not a restart)" "$(awk '{print $1}' "$S/code.marker" | sort -u | wc -l)" 1
chk "a: the outer shell (what systemd watches) is still the same one" "$(kill -0 "$DP" 2>/dev/null && echo y)" y
chk "a: A ran under the old blob" "$(cat "$T/blob.${A:0:12}")" "$V1BLOB"
chk "a: B ran under the old blob" "$(cat "$T/blob.${B:0:12}")" "$V1BLOB"
chk "a: the new tip ran under the NEW blob" "$(cat "$T/blob.${C3:0:12}")" "$V2BLOB"
chk "a: old runs hold no dispatcher lock fd" "$(cat "$T/fd9.${A:0:12}" "$T/fd9.${B:0:12}" | tr '\n' ' ')" "closed closed "
chk "a: new run holds no dispatcher lock fd" "$(cat "$T/fd9.${C3:0:12}")" closed
chk "a: the overlay of B was not unmounted by the new code" "$(grep -c '^umount wt-a-2' "$T/ev")" 0
chk "a: the new tip took slot 3" "$([ -n "$(evpos 'mount wt-a-3')" ] && echo y)" y
chk "a: the new code adopted the runs in flight (logged)" "$(grep -c 'dispatcher adopts 2 run(s) in flight' "$S/tick.log")" 1
chk "a: the lock is still held: a second dispatcher exits at once" "$(timeout 15 bash "$V1" > /dev/null 2>&1; echo $?)" 0
chk "a: the second dispatcher started nothing" "$(grep -c '^S ' "$T/ev")" 3
rm -f "$T/hold.$C3"
waitfor "[ -n \"\$(evpos 'E ${C3:0:12}')\" ]"; sleep 2
chk "a: dispatcher alive while A and B are still running" "$(kill -0 "$DP" 2>/dev/null && echo y)" y
rm -f "$T/hold.$B"
waitfor "grep -q '$B.*OK' $S/journal.tsv"; sleep 2
chk "a: B (adopted) finished with its verdict" "$(awk -F'\t' -v s="$B" '$2==s && $4=="OK"' "$S/journal.tsv" | wc -l)" 1
chk "a: dispatcher still alive for A" "$(kill -0 "$DP" 2>/dev/null && echo y)" y
chk "a: A not killed" "$([ -z "$(evpos "E ${A:0:12}")" ] && echo y)" y
rm -f "$T/hold.$A"; wait "$DP"; rc=$?
chk "a: dispatcher exit 0" "$rc" 0
chk "a: A finished with a verdict" "$(awk -F'\t' -v s="$A" '$2==s && $4=="OK"' "$S/journal.tsv" | wc -l)" 1
chk "a: the new tip finished with a verdict" "$(awk -F'\t' -v s="$C3" '$2==s && $4=="OK"' "$S/journal.tsv" | wc -l)" 1
chk "a: no running marker left" "$(ls "$S/running" 2>/dev/null | wc -l)" 0
chk "a: no handover copy left behind" "$(ls "$S"/run.*.sh 2>/dev/null | wc -l)" 0
chk "a: both overlays unmounted at the end" "$(grep -c '^umount wt-a-' "$T/ev")" 2

# ---- x: the new blob cannot be exec'd: drain as before, one failure line, no loop ---------------
newc "$PBPATH" "$V1BLOB" > /dev/null
setup x base
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
BAD="$(printf 'if then fi\n' | git -C "$C" hash-object -w --stdin)"
B="$(newc "$PBPATH" "$BAD")"
waitfor "grep -q 'handover to the new code .* failed' $S/tick.log"
sleep 4
chk "x: failure logged once (no retry loop)" "$(grep -c 'handover to the new code .* failed' "$S/tick.log")" 1
chk "x: falls back to the drain line" "$(grep -c "(${V1BLOB:0:12} -> ${BAD:0:12}): draining, the timer restarts it on the new code" "$S/tick.log")" 1
chk "x: no handover line" "$(grep -c 'handing over to the new code' "$S/tick.log")" 0
chk "x: code started once only (no exec happened)" "$(wc -l < "$S/code.marker")" 1
chk "x: no run for the broken tip, A not killed, dispatcher waits" "$([ -z "$(evpos "S ${B:0:12}")" ] && [ -z "$(evpos "E ${A:0:12}")" ] && kill -0 "$DP" 2>/dev/null && echo y)" y
chk "x: no copy left over" "$(ls "$S"/run.*.h*.sh 2>/dev/null | wc -l)" 0
rm -f "$T/hold.$A"; wait "$DP"; rc=$?
chk "x: dispatcher exit 0" "$rc" 0
chk "x: A finished with a verdict" "$(awk -F'\t' -v s="$A" '$2==s && $4=="OK"' "$S/journal.tsv" | wc -l)" 1
chk "x: broken tip has no run" "$(grep -c "$B" "$S/journal.tsv")" 0

# ---- b: master changes something else: the new tip starts as today -----------------------------
newc "$PBPATH" "$V1BLOB" > /dev/null   # master carries the script under test again
export PB_SLOTS=1
setup b
A="$(newc)"; touch "$T/hold.$A"; dispatcher
waitfor "[ -n \"\$(evpos 'S ${A:0:12}')\" ]"
chk "b: A started" "$([ -n "$(evpos "S ${A:0:12}")" ] && echo y)" y
B="$(newc)"
sleep 3
chk "b: B waits for the single slot while A runs" "$([ -z "$(evpos "S ${B:0:12}")" ] && echo y)" y
rm -f "$T/hold.$A"; wait "$DP"; rc=$?
chk "b: dispatcher exit 0" "$rc" 0
chk "b: B ran after A" "$([ -n "$(evpos "S ${B:0:12}")" ] && echo y)" y
chk "b: B has a verdict" "$(awk -F'\t' -v s="$B" '$2==s && $4=="OK"' "$S/journal.tsv" | wc -l)" 1
chk "b: nothing logged about code" "$(grep -c 'dispatcher code is behind' "$S/tick.log")" 0

if [ "$fail" -eq 0 ]; then echo "PASS: $total checks"; else echo "FAILED: $fail of $total:$names" >&2; exit 1; fi
