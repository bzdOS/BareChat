#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAND_RERUN_TEST_LIB
# purpose: Common setup of the test_push_build_stand_rerun*.sh files: a throwaway canon, the stubs, the
#   check counter and one baseline tick. No stand, guest or device is touched.
# intent: One place for the stubs, so the files that run side by side cannot drift apart.
# context: Sourced, not run. The caller sets HERE to its own directory first; $1, when given, is the
#   push_build.sh under test. finish prints the one summary line and sets the exit status.
# END_STAND_RERUN_TEST_LIB
set -u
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
# the run checks the device's screen before the scenario: this adb names the expected one
printf '#!/bin/sh\ncase "$*" in *"shell wm size"*) echo "Physical size: 400x898" ;; *"shell wm density"*) echo "Physical density: 156" ;; esac\n' > "$T/adb.sh"; chmod +x "$T/adb.sh"; export PB_ADB="$T/adb.sh"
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

# START_FINISH
# purpose: Print the one summary line and set the exit status.
finish() {
  printf 'TEST: %s %d/%d\n' "$([ "$fail" = 0 ] && echo OK || echo FAIL)" "$((total - fail))" "$total"
  [ "$fail" = 0 ]
}
# END_FINISH
