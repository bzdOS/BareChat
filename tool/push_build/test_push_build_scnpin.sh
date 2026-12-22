#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_SCNPIN_TEST
# purpose: Check the Windows FAIL evidence pin of push_build.sh ($STATE/pinned-scn.txt,
#   $STATE/pinned-runs/windows-<label>).
# intent: Covers: a Windows FAIL pins the scenario run directories of the master run; the next
#   verdict of the same branch saves them to pinned-runs instead of deleting them; a green run
#   pins nothing; the cap PB_SCN_PIN_MAX drops the oldest pin and its saved run; a label whose
#   pin is lifted (a closed verdict-red task) is deleted by the next replacement again; the
#   windows line and the verdict name the final master path, not the pre-move .run path; the
#   save is journaled (scn-pin-save) so the moved path is findable after the fact.
# context: Usage: tool/push_build/test_push_build_scnpin.sh [script]   (a falsification passes a
#   mutated copy). All platform commands are stubs; no device, node or guest is touched.
# END_PUSH_BUILD_SCNPIN_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d /var/tmp/scnpin.XXXXXX)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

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
# the android pipeline stub also leaves its scenario run directory behind, as the real one does
cat > "$T/pipe.sh" <<EOF
#!/bin/sh
label="run-release-\$(date -u +%H%M%S)-\$\$"
mkdir -p "\$3/scn/\$label"
printf 'step\tresult\tframe\nlogin\tOK\t-\n' > "\$3/scn/\$label/steps.tsv"
: > "\$3/cores.done"
echo "STAGE stub \$1"
exit "\$(cat "$T/android_rc" 2>/dev/null || echo 0)"
EOF
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '[ ! -f "%s/lbuild_fail" ]\n' "$T" > "$T/lbuild.sh"
printf '[ -f "%s/guard_rc" ] && exit "$(cat "%s/guard_rc")"\nexec "$@"\n' "$T" "$T" > "$T/guard.sh"
printf 'case "$1" in run) echo "GATE=0 REPEAT=1 SCENARIO=OK steps=9 table=/x/scn-20260101-101010/steps.tsv";; esac\nexit 0\n' > "$T/fed.sh"
printf '[ ! -f "%s/ping_fail" ] || { echo "no answer"; exit 1; }\n' "$T" > "$T/ping.sh"
printf 'exit 0\n' > "$T/ret.sh"
printf 'echo "OK guest_release: sha=abc"\n' > "$T/winbuild.sh"
# the stand scenario stub: one run directory under STAND_OUT, its steps.tsv, then its line
cat > "$T/winscn.sh" <<EOF
#!/bin/sh
label="\$(date -u +%Y%m%dT%H%M%SZ)-\$\$"
mkdir -p "\$STAND_OUT/\$label"
mode="\$(cat "$T/scn_mode" 2>/dev/null || echo ok)"
if [ "\$mode" = fail ]; then
  printf 'step\tresult\tframe\nlogin\tFAIL\t-\n' > "\$STAND_OUT/\$label/steps.tsv"
  echo "SCENARIO: FAIL step=reconnect password not typed table=\$STAND_OUT/\$label/steps.tsv"
  exit 1
fi
printf 'step\tresult\tframe\nlogin\tOK\t-\n' > "\$STAND_OUT/\$label/steps.tsv"
echo "SCENARIO: OK steps=7/7"
EOF
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok"
export PB_LINUX=1 PB_LINUX_BUILD_CMD="bash $T/lbuild.sh" PB_LINUX_GUARD_CMD="bash $T/guard.sh" PB_SPARE_CMD="bash $T/fed.sh"
printf 'x\n' > "$T/stand.acc"; export STAND_ACCOUNTS_FILE="$T/stand.acc"   # the Windows step needs a readable stand accounts file
export PB_WINDOWS=1 PB_WIN_PING_CMD="bash $T/ping.sh" PB_WIN_AGENT_RESTART_CMD=true PB_WIN_RETENTION_CMD="bash $T/ret.sh" PB_WIN_WIPE_CMD=true PB_WIN_BUNDLE_CHECK_CMD=true PB_WIN_BUILD_CMD="bash $T/winbuild.sh" PB_WIN_EXIT_GUARD_CMD=true PB_WIN_SCENARIO_CMD="bash $T/winscn.sh"
reset() { rm -rf "$S/pinned-scn.txt" "$S/pinned-runs" "$T/scn_mode" "$T/hub" "$T/android_rc"; mkdir -p "$S"; : > "$S/tick.log"; }
pin() { cat "$S/pinned-scn.txt" 2>/dev/null || printf ''; }
pins() { pin | grep -c "^$1 " || true; }
saved() { ls "$S/pinned-runs" 2>/dev/null | grep -c "^$1-" || true; }
row1() { sed -n 1p "$S/master/verdict3" | cut -d' ' -f1,2; }
row3() { sed -n 3p "$S/master/verdict3" | cut -d' ' -f1,2; }
ared() { printf 7 > "$T/android_rc"; }
agreen() { rm -f "$T/android_rc"; }
wred() { echo fail > "$T/scn_mode"; }
wgreen() { rm -f "$T/scn_mode"; }

newm >/dev/null; bash "$SCRIPT"   # baseline

# tick 1: android red + windows red — both platforms pin their scenario run directories
reset; ared; wred; newm >/dev/null; bash "$SCRIPT"
chk "red/red: one pin per platform" "$(pin | wc -l)" 2
chk "red/red: android pin line" "$(pins android)" 1
chk "red/red: windows pin line" "$(pins windows)" 1
alabel="$(pin | grep '^android ' | cut -d' ' -f2)"
wlabel="$(pin | grep '^windows ' | cut -d' ' -f2)"
chk "red/red: android dir pinned in place" "$([ -f "$S/master/scn/$alabel/steps.tsv" ] && echo yes || echo no)" "yes"
chk "red/red: windows dir pinned in place" "$([ -f "$S/master/windows/scn/$wlabel/steps.tsv" ] && echo yes || echo no)" "yes"
chk "red/red: pin noted in tick.log" "$(grep -c "PIN scn windows $wlabel" "$S/tick.log")" 1
chk "red/red: windows line names the master path" "$(grep -c "table=$S/master/windows/scn/$wlabel/steps.tsv" "$S/master/windows.line")" 1
chk "red/red: no .run path left in the windows line" "$(grep -c '\.run/' "$S/master/windows.line")" 0
chk "red/red: verdict3 names the master path" "$(grep -c "table=$S/master/windows/scn/$wlabel/steps.tsv" "$S/master/verdict3")" 1
chk "red/red: android row red" "$(row1)" "ANDROID FAIL"

# tick 2: red again on both — each platform's first run is saved, the new runs join the pins
ared; wred; newm >/dev/null; bash "$SCRIPT"
chk "save both: android run survived" "$([ -f "$S/pinned-runs/android-$alabel/steps.tsv" ] && echo yes || echo no)" "yes"
chk "save both: windows run survived" "$(cat "$S/pinned-runs/windows-$wlabel/steps.tsv" | sed -n 2p | cut -f2)" "FAIL"
chk "save both: old runs left the branch dir" "$([ -e "$S/master/scn/$alabel" ] || [ -e "$S/master/windows/scn/$wlabel" ] && echo there || echo gone)" "gone"
chk "save both: four pin lines" "$(pin | wc -l)" 4
chk "save both: pin save journaled" "$(grep -c "scn-pin-save	windows-$wlabel" "$S/journal.tsv")" 1

# tick 3: android green, windows still red — android's pins lift, windows' stay
agreen; wred; newm >/dev/null; bash "$SCRIPT"
chk "android lift: android lines cleared" "$(pins android)" 0
chk "android lift: android saved run kept (grace)" "$(saved android)" 2
chk "android lift: android saved run marked lifted" "$([ -f "$S/pinned-runs/android-$alabel/.lifted" ] && echo yes || echo no)" "yes"
chk "android lift: windows saved runs not marked" "$(ls "$S"/pinned-runs/windows-*/.lifted 2>/dev/null | wc -l)" 0
chk "android lift: windows pins untouched" "$(pins windows)" 3
chk "android lift: windows saved runs untouched" "$(saved windows)" 2
chk "android lift: lift noted in tick.log" "$(grep -c 'android OK .*, [0-9]* saved run' "$S/tick.log")" 1
chk "android lift: android row green" "$(row1)" "ANDROID OK"

# tick 4: all green — windows' pins lift too, nothing left
wgreen; newm >/dev/null; bash "$SCRIPT"
chk "all green: pins empty" "$(pin | wc -l)" 0
chk "all green: saved runs kept for the grace" "$(saved windows)" 3
chk "all green: saved runs marked lifted" "$(ls "$S"/pinned-runs/windows-*/.lifted 2>/dev/null | wc -l)" 3
chk "all green: lift noted as marked" "$(grep -c 'windows OK .*saved run(s) marked lifted' "$S/tick.log")" 1
# grace: one lifted run older than 72h goes at the next pass, the younger one stays
oldrun="$(ls -d "$S"/pinned-runs/windows-* | head -n 1)"; youngrun="$(ls -d "$S"/pinned-runs/windows-* | tail -n 1)"
echo $(( $(date +%s) - 73*3600 )) > "$oldrun/.lifted"; echo $(( $(date +%s) - 71*3600 )) > "$youngrun/.lifted"
newm >/dev/null; bash "$SCRIPT"
chk "grace: lifted run older than 72h removed" "$([ -e "$oldrun" ] && echo there || echo gone)" "gone"
chk "grace: lifted run younger than 72h stays" "$([ -e "$youngrun" ] && echo there || echo gone)" "there"
PB_SCN_PIN_GRACE_H=1 bash "$SCRIPT" >/dev/null 2>&1; newm >/dev/null; PB_SCN_PIN_GRACE_H=1 bash "$SCRIPT"
chk "grace: env override shortens it (71h > 1h)" "$([ -e "$youngrun" ] && echo there || echo gone)" "gone"
chk "all green: windows row green" "$(row3)" "WINDOWS OK"
wred() { echo fail > "$T/scn_mode"; }

# ticks 5-7 (fresh state): three windows reds with cap PB_SCN_PIN_MAX=1 — each replacement
# saves the previous run, each new pin drops the oldest pin and its saved run
reset; export PB_SCN_PIN_MAX=1
wred; newm >/dev/null; bash "$SCRIPT"
label5="$(pin | grep '^windows ' | cut -d' ' -f2)"
chk "cap: one pin line after the first red" "$(pin | wc -l)" 1
wred; newm >/dev/null; bash "$SCRIPT"
chk "cap: previous run saved before the trim" "$(grep -c "saved as pinned-runs/windows-$label5" "$S/tick.log")" 1
chk "cap: previous run's saved copy dropped by the cap" "$(saved windows)" 0
label6="$(pin | grep '^windows ' | cut -d' ' -f2)"
chk "cap: the kept pin is the newest run" "$([ -f "$S/master/windows/scn/$label6/steps.tsv" ] && echo yes || echo no)" "yes"
wred; newm >/dev/null; bash "$SCRIPT"; unset PB_SCN_PIN_MAX
label7="$(pin | grep '^windows ' | cut -d' ' -f2)"
chk "cap: still one pin line" "$(pin | wc -l)" 1
chk "cap: the newest run is pinned in place" "$([ -f "$S/master/windows/scn/$label7/steps.tsv" ] && echo yes || echo no)" "yes"
chk "cap: no saved runs left" "$(saved windows)" 0

# lifted runs go first when the cap forces eviction (fresh state, cap 2): two lifted saved runs
# (old, older) and one fresh windows red; the pinned run must survive, the oldest lift goes
reset; mkdir -p "$S/pinned-runs/windows-l1" "$S/pinned-runs/windows-l2"
echo $(( $(date +%s) - 10*3600 )) > "$S/pinned-runs/windows-l1/.lifted"; echo $(( $(date +%s) - 20*3600 )) > "$S/pinned-runs/windows-l2/.lifted"
export PB_SCN_PIN_MAX=2; wred; newm >/dev/null; bash "$SCRIPT"; unset PB_SCN_PIN_MAX
chk "cap lifted: oldest lifted run evicted" "$([ -e "$S/pinned-runs/windows-l2" ] && echo there || echo gone)" "gone"
chk "cap lifted: younger lifted run kept" "$([ -e "$S/pinned-runs/windows-l1" ] && echo there || echo gone)" "there"
chk "cap lifted: the pinned run is still pinned" "$(pins windows)" 1
wred; newm >/dev/null; PB_SCN_PIN_MAX=2 bash "$SCRIPT"
chk "cap lifted: second pass drops the other lifted run, keeps the saved pinned one" "$(ls -d "$S"/pinned-runs/windows-* | grep -vc 'windows-l[12]$')" 1
chk "cap lifted: lifted run gone after the second pass" "$([ -e "$S/pinned-runs/windows-l1" ] && echo there || echo gone)" "gone"

# the FAIL verdict names the surviving path
reset; ared; wred; newm >/dev/null; bash "$SCRIPT"
elabel="$(pin | grep '^windows ' | cut -d' ' -f2)"; eal="$(pin | grep '^android ' | cut -d' ' -f2)"
chk "evidence: windows.line carries evidence=" "$(grep -c "WINDOWS FAIL.* evidence=pinned-runs/windows-$elabel\$" "$S/master/windows.line")" 1
chk "evidence: verdict3 windows row carries evidence=" "$(grep -c "^WINDOWS FAIL.* evidence=pinned-runs/windows-$elabel\$" "$S/master/verdict3")" 1
chk "evidence: verdict3 android row carries evidence=" "$(grep -c "^ANDROID FAIL.* evidence=pinned-runs/android-$eal\$" "$S/master/verdict3")" 1
agreen; wgreen; newm >/dev/null; bash "$SCRIPT"
chk "evidence: an OK row has none" "$(grep -c 'evidence=' "$S/master/verdict3")" 0

# tick 8: the pin is lifted by hand (a closed verdict-red task) — the run is deleted by the
# next replacement again; an android red in the same tick pins independently
: > "$S/pinned-scn.txt"; ared; wgreen; newm >/dev/null; bash "$SCRIPT"
chk "unpinned: windows run is deleted again" "$([ -e "$S/pinned-runs/windows-$label7" ] && echo there || echo gone)" "gone"
chk "unpinned: android pins on its own" "$(pins android)" 1
chk "unpinned: windows lifted by its OK" "$(pins windows)" 0

# scope: scn_pin_add past the cap must not leak its variables into the caller (drop, src, f, label, n)
(
  eval "$(awk '/^scn_pin_(src|add)\(\)/{p=1} p{print} p&&/^}/{p=0}' "$SCRIPT")"
  say() { :; }
  STATE="$T/leakstate"; SCN_PIN_MAX=1; mkdir -p "$STATE" "$T/leakdir/scn/aaa" "$T/leakdir/scn/bbb"
  printf 'android old1\nandroid old2\n' > "$STATE/pinned-scn.txt"
  drop=sentinel; src=sentinel; f=sentinel; label=sentinel; n=sentinel
  scn_pin_add "$T/leakdir" android 0123456789abcdef
  printf '%s\n' "$drop $src $f $label $n" > "$T/leak.out"
)
chk "scope: scn_pin_add leaves the caller's variables alone" "$(cat "$T/leak.out")" "sentinel sentinel sentinel sentinel sentinel"

printf '%s\n' "scnpin: $((total - fail))/$total ok${names:+ — failed:$names}"
[ "$fail" = 0 ]
