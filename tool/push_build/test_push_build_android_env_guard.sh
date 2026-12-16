#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_ANDROID_ENV_GUARD_TEST
# purpose: Check the Android environment guard: before the scenario, under the device lock,
#   every foreign im.barechat.* package is uninstalled (adb by name), im.barechat stays, and
#   each deletion is one journal line.
# intent: Covers: foreign package removed, im.barechat kept, journal writes one line per
#   removal. Stubs only: no device, no network, no build.
# context: Usage: tool/push_build/test_push_build_android_env_guard.sh [script]
# END_ANDROID_ENV_GUARD_TEST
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
printf '#!/bin/sh\nprintf "SCENARIO: OK steps=1/1"\n' > "$T/scn.sh"; chmod +x "$T/scn.sh"
: > "$T/stand.acc"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"

# fake adb: logs every call; reports im.barechat (keep) + two foreign im.barechat.* (remove)
cat > "$T/adb.sh" <<EOS
#!/bin/sh
printf '%s\n' "\$*" >> "$T/adb.log"
case "\$*" in
  *"shell pm list packages"*)
    printf 'package:im.barechat\npackage:im.barechat.shell\npackage:im.barechat.foreign\npackage:com.other.app\n'
    ;;
  *"uninstall"*) echo "Success" ;;
  *"shell wm size"*) echo "Physical size: 400x898" ;;
  *"shell wm density"*) echo "Physical density: 156" ;;
esac
exit 0
EOS
chmod +x "$T/adb.sh"

: > "$T/prebuilt"; chmod +x "$T/prebuilt"
run() { env -u PB_PIPELINE_CMD PB_REQUIRED_PLATFORMS=android PB_DEFAULT_TASK=tk-0001 \
  PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" PB_HUB_CMD="bash $T/hubcap.sh" \
  PB_MEMINFO="$T/mem.ok" PB_ANDROID_BUILD_CMD="bash $T/abuild.sh" PB_SCENARIO_CMD="bash $T/scn.sh" \
  PB_ADB="$T/adb.sh" PB_DEVICE=emu PB_DEVICE_LOCK="$T/dev.lock" PB_HOMESERVER=http://stand.invalid \
  PB_SLOT_NAME=s ANDROID_HOME=x FLUTTER_ROOT=x PB_CONSOLE_BIN="$T/prebuilt" \
  PB_STAND_ACCOUNTS_FILE="$T/stand.acc" bash "$SCRIPT"; }

# first tick on the root tip: baseline only, no run
run
chk "baseline: no run recorded" "$(grep -c 'STAGE scenario' "$S/journal.tsv")" 0
# a new master tip: the tick builds it and runs the scenario (guard under the device lock)
tip="$(git -C "$C" rev-parse refs/heads/master)"
ntree="$(git -C "$C" rev-parse "$tip^{tree}")"
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  git -C "$C" commit-tree "$ntree" -p "$tip" -m "second tk-4321" | { read -r n; git -C "$C" update-ref refs/heads/master "$n"; }
S1="$(git -C "$C" rev-parse refs/heads/master)"
run
chk "run: android verdict OK" "$(awk -F'\t' -v s="$S1" '$2==s{print $4}' "$S/journal.tsv")" OK
chk "guard: foreign shell uninstalled" "$(grep -c 'uninstall im.barechat.shell' "$T/adb.log")" 1
chk "guard: foreign foreign uninstalled" "$(grep -c 'uninstall im.barechat.foreign' "$T/adb.log")" 1
chk "guard: im.barechat itself kept" "$(grep -c 'uninstall im.barechat ' "$T/adb.log")" 0
chk "guard: one journal line per removal" "$(grep -c env-guard "$S/journal.tsv")" 2
chk "guard: journal names the removed packages" "$(grep -c 'removed im.barechat' "$S/journal.tsv")" 2

echo "push_build android env guard: $((total-fail))/$total passed"
[ "$fail" = 0 ]
