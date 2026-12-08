#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_STAND_RERUN_TEST
# purpose: Check the stand-down re-run of push_build.sh with stubs. No stand, guest or device is touched.
# intent: Covers: a FAIL run whose stand samples are mostly bad over a window of PB_STAND_WINDOW_SEC
#   (the whole run when shorter) is journalled FAIL with
#   "stand=down:" and the same sha runs again on a later tick once the gate probe answers 200 (no
#   new commit), reusing its own build; with the gate probe bad it does not run and the log says
#   "waits: stand down"; PB_STAND_RERUN_MAX stand-down rows end the re-runs; with PB_STAND_UP_SEC the
#   re-run waits until the stand has answered 200 that long in a row (a bad probe resets the streak). Falsification: a FAIL with
#   all-200, one isolated bad sample or a short restart (3 bad in a row inside a mostly green run), and
#   an OK run with bad samples, are never marked or re-run; a mostly bad window inside a mostly green
#   run is marked (the window slides, the whole-run share is not the rule).
# context: Usage: tool/push_build/test_push_build_stand_rerun.sh [script]   (defaults to the
#   push_build.sh next to this file; a mutated copy can be passed). One summary line. Every check
#   reads the journal, the stub marker files or the dispatcher log, never the script source.
# END_PUSH_BUILD_STAND_RERUN_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
newm() {
  local p t n
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then
    t="$(git -C "$C" rev-parse "$p^{tree}")"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "m $RANDOM")"
  else
    t="$(git -C "$C" hash-object -t tree -w /dev/null)"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -m root)"
  fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
# android build stub: marks that it ran, writes both APKs
printf 'echo "$1" >> "%s/built"\necho apk > "$3/app-x86_64-release.apk"\necho apk > "$3/app-arm64-v8a-release.apk"\n' "$T" > "$T/abuild.sh"
# scenario stub: sleeps long enough for 2+ watch samples, then fails or passes by the mode file
printf 'sleep "$(cat "%s/scn_sleep" 2>/dev/null || echo 3)"\nif [ "$(cat "%s/scn_mode" 2>/dev/null)" = ok ]; then echo "SCENARIO: OK"; exit 0; fi\necho "SCENARIO: FAIL step=login"; exit 1\n' "$T" "$T" > "$T/ascn.sh"
# watch/gate probe stub: pops the first line of the sequence file while more than one line is left
cat > "$T/watch.sh" <<EOS
#!/bin/sh
f="$T/watch_seq"
l="\$(head -n 1 "\$f")"
[ "\$(wc -l < "\$f")" -le 1 ] || sed -i 1d "\$f"
echo "\$l"
EOS
export PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_DEVICE=dev PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://hs.example PB_CONSOLE_BIN=x PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x
export PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/ascn.sh" PB_LINUX=0 PB_WINDOWS=0
export PB_STAND_WATCH_SEC=1 PB_STAND_WATCH_CMD="sh $T/watch.sh" PB_STAND_RERUN_MAX=2 PB_STAND_UP_SEC=0 PB_PIN_FILE="$T/pins"
unset PB_PIPELINE_CMD PB_WIN_HOMESERVER || true
J="$S/journal.tsv"
rows_of() { awk -F'\t' -v s="$1" '$2==s && $4!="BASELINE"' "$J" 2>/dev/null | wc -l; }
sd_rows() { awk -F'\t' -v s="$1" '$2==s && $4=="FAIL" && index($7,"stand=down:")' "$J" 2>/dev/null | wc -l; }
verdicts() { awk -F'\t' -v s="$1" '$2==s && $4!="BASELINE" {printf "%s ", $4}' "$J" 2>/dev/null; }
seq_set() { printf '%s\n' "$@" > "$T/watch_seq"; }
tick() { rm -f "$S/tick.log"; bash "$SCRIPT"; }
tl() { cat "$S/tick.log" 2>/dev/null; }
builds() { grep -c "^$1\$" "$T/built" 2>/dev/null || true; }

seq_set "200 0.01"; newm >/dev/null; bash "$SCRIPT"   # baseline
mkdir -p "$T/wt"

# a) android fails, every sample 000 -> FAIL with stand=down; next tick, gate 200 -> same sha runs again
echo fail > "$T/scn_mode"; seq_set "000 0"
A="$(newm)"; tick
chk "a: first run is a FAIL row" "$(verdicts "$A")" "FAIL "
chk "a: note marks stand=down" "$(sd_rows "$A")" 1
chk "a: hub line names the stand-down window" "$(grep -c 'Stand down inside the run window' "$T/hub")" 1
chk "a: watch file written" "$([ "$(wc -l < "$S/run-${A:0:12}/stand-watch.tsv")" -ge 2 ] && echo yes || echo no)" yes
seq_set "200 0.01" "000 0"   # gate answers 200, the rerun's own samples are bad again
tick
chk "a: same sha ran again (two rows, no new commit)" "$(rows_of "$A")" 2
chk "a: master tip unchanged" "$(git -C "$C" rev-parse master)" "$A"
# f) the rerun reused the sha's own build
chk "f: build stub called once for the sha" "$(builds "$A")" 1
# c) PB_STAND_RERUN_MAX=2 stand-down rows reached -> no further run
chk "c: two stand-down rows" "$(sd_rows "$A")" 2
seq_set "200 0.01"; tick
chk "c: no third run" "$(rows_of "$A")" 2

# b) gate probe bad on the second tick -> no second run, waits line
seq_set "000 0"; B="$(newm)"; tick
chk "b: first run stand-down" "$(sd_rows "$B")" 1
seq_set "000 0"; tick
chk "b: no second run while the stand is down" "$(rows_of "$B")" 1
chk "b: waits line logged" "$(tl | grep -c "tip ${B:0:12} waits: stand down")" 1
seq_set "200 0.01"; tick
chk "b: stand back -> runs again" "$(rows_of "$B")" 2

# d) falsification: all 200, and one isolated 000 -> plain FAIL, never re-run
seq_set "200 0.01"; D1="$(newm)"; tick
chk "d1: FAIL row" "$(verdicts "$D1")" "FAIL "
chk "d1: no stand=down" "$(sd_rows "$D1")" 0
tick; chk "d1: no re-run" "$(rows_of "$D1")" 1
seq_set "200 0.01" "000 0" "200 0.01"; D2="$(newm)"; tick
chk "d2: FAIL row" "$(verdicts "$D2")" "FAIL "
chk "d2: isolated bad sample is no stand=down" "$(sd_rows "$D2")" 0
seq_set "000 0"; tick; chk "d2: no re-run" "$(rows_of "$D2")" 1

# e) OK run with bad samples -> OK row, no mark, no re-run
echo ok > "$T/scn_mode"; seq_set "000 0"; E="$(newm)"; tick
chk "e: OK row" "$(verdicts "$E")" "OK "
chk "e: no stand=down" "$(sd_rows "$E")" 0
tick; chk "e: no re-run" "$(rows_of "$E")" 1

# g) crash-looping stand: the re-run waits until the stand has answered 200 for PB_STAND_UP_SEC in a row
echo fail > "$T/scn_mode"; seq_set "000 0"; G="$(newm)"; tick
chk "g: first run stand-down" "$(sd_rows "$G")" 1
export PB_STAND_UP_SEC=2
seq_set "200 0.01"; tick
chk "g: first 200 alone does not start the re-run" "$(rows_of "$G")" 1
chk "g: waits line names the up time" "$(tl | grep -c "tip ${G:0:12} waits: stand up ")" 1
seq_set "000 0"; tick
chk "g: a bad probe resets the streak" "$([ -e "$S/stand-up-since" ] && echo kept || echo reset)" reset
seq_set "200 0.01"; tick; sleep 1
chk "g: still waiting inside the window" "$(rows_of "$G")" 1
sleep 2; tick
chk "g: 200 for the whole window -> re-run" "$(rows_of "$G")" 2
export PB_STAND_UP_SEC=0

# watch file facts, read from the data: longest run of non-200 samples, and non-200 share x100 of the whole file
wf_run() { awk -F'\t' '$2!="200"{n++; if(n>m)m=n; next} {n=0} END{print m+0}' "$S/run-${1:0:12}/stand-watch.tsv"; }
wf_pct() { awk -F'\t' '$2!="200"{b++} END{print (NR ? int(100*b/NR) : 0)}' "$S/run-${1:0:12}/stand-watch.tsv"; }

# h) a short stand restart (3 bad samples in a row) inside a mostly green window is no stand down
echo 10 > "$T/scn_sleep"; seq_set "000 0" "000 0" "000 0" "200 0.01"; H="$(newm)"; tick
chk "h: the watch saw the restart (>=2 bad in a row)" "$([ "$(wf_run "$H")" -ge 2 ] && echo yes || echo no)" yes
chk "h: the run is mostly 200" "$([ "$(wf_pct "$H")" -lt 50 ] && echo yes || echo no)" yes
chk "h: FAIL row" "$(verdicts "$H")" "FAIL "
chk "h: short restart is no stand=down" "$(sd_rows "$H")" 0
tick; chk "h: no re-run" "$(rows_of "$H")" 1

# i) degradation: one window of PB_STAND_WINDOW_SEC is mostly bad while the whole run is mostly 200 -> stand=down
export PB_STAND_WINDOW_SEC=4
echo 12 > "$T/scn_sleep"; seq_set "200 0.01" "200 0.01" "200 0.01" "000 0" "000 0" "000 0" "000 0" "200 0.01"; I="$(newm)"; tick
chk "i: the whole run is mostly 200" "$([ "$(wf_pct "$I")" -lt 50 ] && echo yes || echo no)" yes
chk "i: the watch saw a bad window (>=3 bad in a row)" "$([ "$(wf_run "$I")" -ge 3 ] && echo yes || echo no)" yes
chk "i: a mostly bad window is stand=down" "$(sd_rows "$I")" 1
seq_set "200 0.01"; tick
chk "i: stand back -> runs again" "$(rows_of "$I")" 2
unset PB_STAND_WINDOW_SEC; rm -f "$T/scn_sleep"

printf 'TEST: %s %d/%d\n' "$([ "$fail" = 0 ] && echo OK || echo FAIL)" "$((total - fail))" "$total"
[ "$fail" = 0 ]
