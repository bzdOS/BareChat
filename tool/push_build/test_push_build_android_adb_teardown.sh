#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_ANDROID_ADB_TEARDOWN_TEST
# purpose: Check the adb-lane lifecycle: a fresh server/connect happens before the ANDROID
#   scenario uses the device, and disconnect+kill-server happen in teardown after the scenario
#   ends (same block as fixtures drop). Cleanup failure must not change the verdict.
# intent: Covers: after teardown no server is left; a repeated start-server brings up a server
#   of the current user; prepare happens before scenario; teardown happens after scenario; and
#   non-fatal cleanup (disconnect/kill-server failing -> run still OK). Stubs only: no device.
# context: Usage: tool/push_build/test_push_build_android_adb_teardown.sh [script]
# END_ANDROID_ADB_TEARDOWN_TEST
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

# fake adb: stateful server model. start-server creates $SRV as "<user>"; kill-server removes it.
# This proves "after teardown no server" and "repeated start raises server of current user".
cat > "$T/adb.sh" <<'ADB'
#!/bin/sh
printf '%s\n' "$*" >> "$LOG"
case "$*" in
  "start-server") printf '%s\n' "$(id -un)" > "$SRV"; echo PREPARE >> "$MARK"; exit ${FAIL_PREPARE:-0} ;;
  connect\ *) echo CONNECT >> "$MARK"; exit 0 ;;
  *"disconnect"*) echo TEARDOWN_DISCONNECT >> "$MARK"; exit ${FAIL_TEARDOWN:-0} ;;
  "kill-server") rm -f "$SRV"; echo TEARDOWN_KILL >> "$MARK"; exit ${FAIL_TEARDOWN:-0} ;;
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

# baseline tick (no run)
run
chk "baseline: no run recorded" "$(grep -c 'STAGE scenario' "$S/journal.tsv" 2>/dev/null)" 0

# a new master tip triggers the ANDROID lane
tip="$(git -C "$C" rev-parse refs/heads/master)"
ntree="$(git -C "$C" rev-parse "$tip^{tree}")"
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  git -C "$C" commit-tree "$ntree" -p "$tip" -m "second tk-4321" | { read -r n; git -C "$C" update-ref refs/heads/master "$n"; }
S1="$(git -C "$C" rev-parse refs/heads/master)"
printf 'stale-root\n' > "$T/adb.server"   # stale server from a previous run/root context
: > "$T/adb.log"; : > "$T/markers"
run
chk "run: android verdict OK" "$(awk -F'\t' -v s="$S1" '$2==s{print $4}' "$S/journal.tsv")" OK
chk "prepare: start-server issued" "$(grep -c '^start-server$' "$T/adb.log")" 1
chk "prepare: connect issued" "$(grep -c '^connect emu$' "$T/adb.log")" 1
chk "teardown: disconnect issued" "$(grep -c 'disconnect$' "$T/adb.log")" 1
chk "teardown: kill-server issued" "$(grep -c '^kill-server$' "$T/adb.log")" 1
chk "teardown: server gone after run" "$([ -e "$T/adb.server" ] && echo present || echo gone)" gone

# repeated start after teardown raises server of current user (idempotent fresh start)
env LOG="$T/adb2.log" MARK="$T/markers2" SRV="$T/adb.server" FAIL_PREPARE=0 FAIL_TEARDOWN=0 "$T/adb.sh" start-server
chk "repeat start: server exists" "$([ -e "$T/adb.server" ] && echo present || echo gone)" present
chk "repeat start: server owned by current user" "$(cat "$T/adb.server")" "$(id -un)"

# ordering: prepare before scenario, teardown after scenario
ord="$(tr '\n' ' ' < "$T/markers" | sed 's/  */ /g;s/ $//')"
chk "order: prepare then scenario" "$(printf '%s' "$ord" | grep -o 'PREPARE CONNECT .*SCENARIO CALLED' | wc -l | tr -d ' ')" 1
chk "order: scenario then teardown" "$(printf '%s' "$ord" | grep -o 'SCENARIO CALLED .*TEARDOWN_DISCONNECT TEARDOWN_KILL' | wc -l | tr -d ' ')" 1

# cleanup failure must not fail the run
ntree2="$(git -C "$C" rev-parse "$(git -C "$C" rev-parse refs/heads/master)^{tree}")"
tip2="$(git -C "$C" rev-parse refs/heads/master)"
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
  git -C "$C" commit-tree "$ntree2" -p "$tip2" -m "third tk-4321" | { read -r n; git -C "$C" update-ref refs/heads/master "$n"; }
S2="$(git -C "$C" rev-parse refs/heads/master)"
: > "$T/adb.log"; : > "$T/markers"; rm -f "$T/adb.server"
run env FAIL_TEARDOWN=1
chk "teardown fail: verdict still OK" "$(awk -F'\t' -v s="$S2" '$2==s{print $4}' "$S/journal.tsv")" OK
chk "teardown fail: disconnect attempted" "$(grep -c 'disconnect$' "$T/adb.log")" 1
chk "teardown fail: kill-server attempted" "$(grep -c '^kill-server$' "$T/adb.log")" 1

echo "push_build android adb teardown: $((total-fail))/$total passed"
[ "$fail" = 0 ]
