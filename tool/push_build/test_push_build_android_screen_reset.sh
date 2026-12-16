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
# intent: Covers: the three screen commands are issued through PB_ADB after adb prepare/connect and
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
  *"shell wm size"*) echo "Physical size: 400x898" ;;
  *"shell wm density"*) echo "Physical density: 156" ;;
  *"shell rm -f"*) echo FIXTURES_DROP >> "$MARK" ;;
esac
exit 0
ADB
chmod +x "$T/adb.sh"

: > "$T/prebuilt"; chmod +x "$T/prebuilt"
run() { env -u PB_PIPELINE_CMD PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 \
  PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_HUB_CMD="bash $T/hubcap.sh" \
  PB_MEMINFO="$T/mem.ok" PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/scn.sh" \
  PB_ADB="$T/adb.sh" LOG="$T/adb.log" MARK="$T/markers" SRV="$T/adb.server" PB_DEVICE=emu PB_DEVICE_LOCK="$T/dev.lock" \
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

echo "push_build android screen reset: $((total-fail))/$total passed"
[ "$fail" = 0 ]
