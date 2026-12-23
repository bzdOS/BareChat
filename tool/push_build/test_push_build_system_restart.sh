#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_RESTART_TEST
# purpose: Check that an Android step which failed while the guest's own system restarted is "not
#   checked" (YELLOW), and that a failure of the app on a system that stayed up is still red. A fake
#   adb answers with the framework identity kept in a file.
# context: Usage: tool/push_build/test_push_build_system_restart.sh [script] (falsify: pass the trunk script)
# END_PUSH_BUILD_RESTART_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0; names=""
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); names="$names [$1]"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

say() { :; }
for f in scn_skips skip_uncovered verdict3 framework_sample framework_watch_start framework_watch_stop framework_restarted; do
  eval "$(sed -n "/^$f()/,/^}/p" "$SCRIPT")"
done
eval "$(sed -n '/^clean_step() /p; /^required_set() /p; /^now() /p' "$SCRIPT")"

cat > "$T/adb" <<'ADB'
#!/bin/sh
[ -s "$FAKE_ID" ] || { echo "adb: device offline" >&2; exit 1; }
printf 'framework=%s\r\n' "$(cat "$FAKE_ID")"
ADB
chmod +x "$T/adb"
export FAKE_ID="$T/id"
PB_ADB="$T/adb"; DEVICE=fake:5555; WT="$T"; PB_SKIP_COVERED="$HERE/skip_covered.tsv"

new_run() { # name
  D="$T/$1"; mkdir -p "$D/headless"; : > "$D/scenario.log"
  printf 'LINUX OK step=- rc=0\n' > "$D/linux.line"
  printf 'WINDOWS OK step=- rc=0\n' > "$D/windows.line"
  printf 'HEADLESS OK step=- rc=0\n' > "$D/headless.line"
  echo '1000:7' > "$FAKE_ID"
}
step() { printf '%s\n' "$1" >> "$D/scenario.log"; framework_sample "$D"; }
judge() { verdict3 1234567890abcdef "$D" tk-0001 FAIL 1 agent_restart; }

# the system restarts while the step that fails is running
new_run restart; framework_sample "$D"; step 'OK login ms=1'
: > "$FAKE_ID"; framework_sample "$D"          # the device does not answer: no row
echo ':7' > "$FAKE_ID"; framework_sample "$D"  # between two system servers
echo '2000:8' > "$FAKE_ID"; framework_sample "$D"
step 'FAIL agent_restart the app did not come back ms=5'
judge
chk "restart in the failed step: not checked" "$RUN_V $RUN_ST" "YELLOW android:system restarted"
chk "restart in the failed step: the row says why" "$(sed -n 1p "$D/verdict3")" \
  "ANDROID BUSY step=agent_restart rc=1 system restarted: system_server 1000:7 -> :7"
chk "a silent device adds no row" "$(wc -l < "$D/framework-watch.tsv")" 5

# the same failure on a system that stayed up is the app's
new_run app; framework_sample "$D"; step 'OK login ms=1'; step 'FAIL agent_restart the app did not come back ms=5'
judge
chk "app failure, live system: red" "$RUN_V $RUN_ST" "FAIL android:agent_restart"

# a restart before or after the failed step does not excuse it
new_run early; framework_sample "$D"; echo '2000:8' > "$FAKE_ID"; framework_sample "$D"
step 'OK login ms=1'; step 'OK chats ms=1'; step 'FAIL agent_restart broken ms=5'
judge
chk "restart during an earlier step: red" "$RUN_V $RUN_ST" "FAIL android:agent_restart"
new_run late; framework_sample "$D"; step 'FAIL agent_restart broken ms=5'; step 'OK chats ms=1'
echo '2000:8' > "$FAKE_ID"; step 'OK logout ms=1'
judge
chk "restart after the failed step: red" "$RUN_V $RUN_ST" "FAIL android:agent_restart"

# the background watcher sees a restart on its own and stops with the scenario
new_run watcher; PB_FW_POLL=0.1; framework_watch_start "$D"; pid="${FW_WATCH_PID:-}"
sleep 0.3; echo '2000:8' > "$FAKE_ID"; sleep 0.5
printf 'FAIL agent_restart gone ms=5\n' >> "$D/scenario.log"
framework_watch_stop
chk "watcher: the restart is found" "$(framework_restarted "$D")" "system_server 1000:7 -> 2000:8"
kill -0 "$pid" 2>/dev/null; chk "watcher: stopped" "$?" 1

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total:$names"; exit 1
