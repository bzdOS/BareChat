#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_ANDROID_SCREEN_RESET_TEST
# purpose: Check the pre-scenario screen-state reset: under the device lock, before the ANDROID
#   scenario runs, the lane wakes the device, dismisses a non-secure keyguard and collapses an open
#   notification shade / quick settings. A locked or shaded screen left by a past run must not cover
#   the app while the login step waits (16.12 red login on a reused build: the foreground was
#   com.android.systemui keyguard/notification_panel the whole time). Cleanup/reset failure is
#   non-fatal, like the other device prepare steps.
# intent: Also covers the screen size and density check before them (device_display_ensure): the stand's
#   override kept, a missing one set, a leftover removed, a write that does not take and a mute adb refused.
#   Covers: the three screen commands are issued through PB_ADB after adb prepare/connect and
#   before the scenario; the STAGE line is printed; the run verdict stays OK; ordering is
#   PREPARE CONNECT -> SCREEN_WAKE/UNLOCK/COLLAPSE -> SCENARIO. Stubs only: no device.
# context: Usage: tool/push_build/test_push_build_android_screen_reset.sh [script]
# END_ANDROID_SCREEN_RESET_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
root="$(git -C "$C" hash-object -t tree -w /dev/null)"
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  git -C "$C" commit-tree "$root" -m root | { read -r n; git -C "$C" update-ref refs/heads/master "$n"; }

printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"; chmod +x "$T/hubcap.sh"
printf '#!/bin/sh\nmkdir -p "$3"; printf apk > "$3/app-x86_64-release.apk"\n' > "$T/abuild.sh"; chmod +x "$T/abuild.sh"
printf '#!/bin/sh\nprintf "SCENARIO CALLED\\n" >> "%s/markers"\nprintf "SCENARIO: OK steps=1/1\\n"\n' "$T" > "$T/scn.sh"; chmod +x "$T/scn.sh"
: > "$T/stand.acc"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"

# fake adb: logs every call; records prepare/screen/teardown markers for ordering.
cat > "$T/adb.sh" <<'ADB'
#!/bin/sh
printf '%s\n' "$*" >> "$LOG"
case "$*" in
  "start-server") echo PREPARE >> "$MARK"; exit 0 ;;
  connect\ *) echo CONNECT >> "$MARK"; exit 0 ;;
  *"disconnect"*) echo TEARDOWN_DISCONNECT >> "$MARK"; exit 0 ;;
  "kill-server") echo TEARDOWN_KILL >> "$MARK"; exit 0 ;;
  *"input keyevent KEYCODE_WAKEUP"*) echo SCREEN_WAKE >> "$MARK"; exit 0 ;;
  *"wm dismiss-keyguard"*) echo SCREEN_UNLOCK >> "$MARK"; exit 0 ;;
  *"cmd statusbar collapse"*) echo SCREEN_COLLAPSE >> "$MARK"; exit 0 ;;
  *"shell pm list packages"*) printf 'package:im.barechat\n' ;;
  # the screen is state: $SCR.<size|density>.phys, .over (absent = no override); $SCR.stuck = writes do nothing
  *"shell wm size"*|*"shell wm density"*)
    what=size; case "$*" in *"wm density"*) what=density ;; esac
    val="${*##*wm $what}"; val="${val# }"
    case "$val" in
      "") [ -e "$SCR.mute" ] && exit 1
          echo "Physical $what: $(cat "$SCR.$what.phys" 2>/dev/null || { [ $what = size ] && echo 400x898 || echo 156; })"
          [ -e "$SCR.$what.over" ] && echo "Override $what: $(cat "$SCR.$what.over")" ;;
      reset) [ -e "$SCR.stuck" ] || rm -f "$SCR.$what.over" ;;
      *) [ -e "$SCR.stuck" ] || printf '%s\n' "$val" > "$SCR.$what.over" ;;
    esac ;;
  *"shell rm -f"*) echo FIXTURES_DROP >> "$MARK" ;;
esac
exit 0
ADB
chmod +x "$T/adb.sh"

: > "$T/prebuilt"; chmod +x "$T/prebuilt"
run() { env -u PB_PIPELINE_CMD PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 \
  PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_HUB_CMD="bash $T/hubcap.sh" \
  PB_MEMINFO="$T/mem.ok" PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/scn.sh" \
  PB_ADB="$T/adb.sh" LOG="$T/adb.log" SCR="$T/scr" MARK="$T/markers" SRV="$T/adb.server" PB_DEVICE=emu PB_DEVICE_LOCK="$T/dev.lock" \
  PB_HOMESERVER=http://stand.invalid PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x \
  PB_CONSOLE_BIN="$T/prebuilt" PB_STAND_ACCOUNTS_FILE="$T/stand.acc" "$@" bash "$SCRIPT"; }

# baseline tick (no new sha): no run
run
chk "baseline: no run recorded" "$(grep -c 'STAGE scenario' "$S/journal.tsv" 2>/dev/null)" 0

# a new master tip triggers one ANDROID lane
tip="$(git -C "$C" rev-parse refs/heads/master)"
ntree="$(git -C "$C" rev-parse "$tip^{tree}")"
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  git -C "$C" commit-tree "$ntree" -p "$tip" -m "second tk-4321" | { read -r n; git -C "$C" update-ref refs/heads/master "$n"; }
S1="$(git -C "$C" rev-parse refs/heads/master)"
: > "$T/adb.log"; : > "$T/markers"
run

chk "run: android verdict OK" "$(awk -F'\t' -v s="$S1" '$2==s{print $4}' "$S/journal.tsv")" OK
chk "screen: wakeup issued" "$(grep -c 'input keyevent KEYCODE_WAKEUP' "$T/adb.log")" 1
chk "screen: dismiss-keyguard issued" "$(grep -c 'wm dismiss-keyguard' "$T/adb.log")" 1
chk "screen: collapse issued" "$(grep -c 'cmd statusbar collapse' "$T/adb.log")" 1
ord="$(tr '\n' ' ' < "$T/markers" | sed 's/  */ /g;s/ $//')"
chk "order: prepare, screen reset, then scenario" \
  "$(printf '%s' "$ord" | grep -o 'PREPARE CONNECT SCREEN_WAKE SCREEN_UNLOCK SCREEN_COLLAPSE SCENARIO CALLED' | wc -l | tr -d ' ')" 1

# The screen the scenario sees. One run per case: the device's physical values and overrides are set,
# master moves, and the writes to the screen plus the verdict are read back.
screen_case() { # name phys_size over_size phys_density over_density [marker: stuck|mute]
  local f
  rm -f "$T"/scr.*
  printf '%s\n' "$2" > "$T/scr.size.phys"; printf '%s\n' "$4" > "$T/scr.density.phys"
  [ "$3" = - ] || printf '%s\n' "$3" > "$T/scr.size.over"
  [ "$5" = - ] || printf '%s\n' "$5" > "$T/scr.density.over"
  [ -z "${6:-}" ] || : > "$T/scr.$6"
  f="$(git -C "$C" rev-parse refs/heads/master)"
  GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
    git -C "$C" commit-tree "$ntree" -p "$f" -m "$1 tk-4321" | { read -r n; git -C "$C" update-ref refs/heads/master "$n"; }
  CASE="$(git -C "$C" rev-parse refs/heads/master)"
  : > "$T/adb.log"; : > "$T/markers"
  run > "$T/case.out" 2>&1
  WRITES="$(sed -n 's/^-s emu shell wm \(size\|density\) \(..*\)$/\1=\2/p' "$T/adb.log" | tr '\n' ' ')"; WRITES="${WRITES% }"
  SEEN="$(for w in size density; do cat "$T/scr.$w.over" 2>/dev/null || cat "$T/scr.$w.phys"; done | tr '\n' ' ')"; SEEN="${SEEN% }"
  VERDICT="$(awk -F'\t' -v s="$CASE" '$2==s{print $4}' "$S/journal.tsv")"
  SCN="$(grep -c 'SCENARIO CALLED' "$T/markers")"
}

# 23.12: a rebuilt stand image is 240 physical and the stand sets 156 itself; the override must stay
screen_case rebuilt 400x898 - 240 156
chk "240 with the stand's override: nothing is written" "$WRITES" ""
chk "240 with the stand's override: verdict" "$VERDICT:$SCN:$SEEN" "OK:1:400x898 156"
screen_case bare 400x898 - 240 -
chk "240 bare: the expected density is set" "$WRITES" "density=156"
chk "240 bare: verdict" "$VERDICT:$SCN:$SEEN" "OK:1:400x898 156"
screen_case forced 400x898 1280x800 156 160
chk "156 physical with overrides: they are removed" "$WRITES" "size=reset density=reset"
chk "156 physical with overrides: verdict" "$VERDICT:$SCN:$SEEN" "OK:1:400x898 156"
screen_case foreign 1080x2400 720x1280 156 -
chk "foreign size: the expected one is set" "$WRITES" "size=400x898"
chk "foreign size: verdict" "$VERDICT:$SCN:$SEEN" "OK:1:400x898 156"
screen_case stuck 400x898 - 240 - stuck
chk "write did not take: red, no scenario" "$VERDICT:$SCN" "FAIL:0"
chk "write did not take: the step says why" \
  "$(grep -rhxF 'STAGE screen FAIL: стенд: экран не тот: density 240 (нужно 156)' "$S" "$T/case.out" | head -1 | grep -c .)" 1
chk "write did not take: the journal names the step" "$(awk -F'\t' -v s="$CASE" '$2==s{print $8}' "$S/journal.tsv")" "step=screen"
chk "write did not take: adb is still torn down" "$(grep -c '^kill-server$' "$T/adb.log")" 1
screen_case mute 400x898 - 156 - mute
chk "device does not answer wm: red, no scenario" "$VERDICT:$SCN" "FAIL:0"

echo "push_build android screen reset: $((total-fail))/$total passed"
[ "$fail" = 0 ]
