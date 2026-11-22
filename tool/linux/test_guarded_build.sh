#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# Offline test for guarded_build.sh with stub ps, uptime and sensors on PATH and a
# stand-in canary file in a temporary directory (never the real one).
# Run: bash tool/linux/test_guarded_build.sh   (GUARD_SCRIPT overrides the script under test)
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script=${GUARD_SCRIPT:-$here/guarded_build.sh}
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir "$t/bin"
cat >"$t/bin/ps" <<'S'
#!/bin/sh
cat "$FAKE_PS"
S
cat >"$t/bin/uptime" <<'S'
#!/bin/sh
echo " 07:00:00 up 1 day, 3 users,  load average: $(cat "$FAKE_LOAD"), 1.00, 1.00"
S
cat >"$t/bin/sensors" <<'S'
#!/bin/sh
echo "Package id 0:  +$(cat "$FAKE_TEMP").0°C  (high = +100.0°C)"
S
chmod +x "$t/bin/ps" "$t/bin/uptime" "$t/bin/sensors"
export FAKE_TEMP="$t/temp"; echo 60 >"$t/temp"; canary="$t/canary" 
export PATH="$t/bin:$PATH" FAKE_PS="$t/ps.txt" FAKE_LOAD="$t/load"
good_ps() {
  { echo "  100 90000 Thu Oct 22 04:00:31 2026 python3 /usr/bin/python3 -u /x/recorder.py"
    echo "  200 90000 Thu Oct 22 04:00:32 2026 mediamtx /x/mediamtx /x/m.yml"
    echo "  300 5 Mon Nov 16 14:53:30 2026 ffmpeg ffmpeg -i a"
    echo "  301 5 Mon Nov 16 14:53:30 2026 ffmpeg ffmpeg -i b"; } >"$FAKE_PS"
}
common=(--nvr-parent recorder.py --nvr-parent mediamtx --min-ffmpeg 2 --poll 1 --wait-max 0 --mem-gb 8 --where test --canary "$canary" --max-temp 80)
run() { GUARD_LOG="$t/log.tsv" bash "$script" "${common[@]}" -- "$@" >"$t/out" 2>&1; echo $?; }
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: want $3 got $2"; cat "$t/out"; fail=1; fi; }
marker="$t/ran"

good_ps; echo 3.0 >"$FAKE_LOAD"; rm -f "$marker"
check "healthy: build runs, green" "$(run touch "$marker")" 0
[ -e "$marker" ] && check "healthy: build ran" 1 1 || check "healthy: build ran" 0 1
grep -q GREEN "$t/out" || { echo "FAIL no GREEN line"; fail=1; }

good_ps; echo 3.0 >"$FAKE_LOAD"; : >"$canary"; rm -f "$marker"
check "canary present: refused" "$(run touch "$marker")" 2
[ -e "$marker" ] && { echo "FAIL build ran with canary present"; fail=1; } || echo "ok   canary: build not started"
rm -f "$canary"
good_ps; echo 85 >"$t/temp"; rm -f "$marker"
check "temp 85: refused" "$(run touch "$marker")" 2
echo 60 >"$t/temp"

good_ps; echo 3.0 >"$FAKE_LOAD"; sed -i '/recorder.py/d' "$FAKE_PS"; rm -f "$marker"
check "NVR parent missing: refused" "$(run touch "$marker")" 2
[ -e "$marker" ] && { echo "FAIL build ran without NVR"; fail=1; } || echo "ok   no NVR: build not started"

good_ps; sed -i '/ffmpeg -i b/d' "$FAKE_PS"; rm -f "$marker"
check "too few ffmpeg: refused" "$(run touch "$marker")" 2

good_ps  # parent restarted during the build: new pid, new start time
check "parent pid changed during build: red" \
  "$(run sed -i 's/^  100 90000 Thu Oct 22 04:00:31/  999 90000 Thu Nov 17 07:00:00/' "$FAKE_PS")" 4
grep -q RED "$t/out" || { echo "FAIL no RED line"; fail=1; }

good_ps
check "build failure: red, rc 3" "$(run false)" 3

# Running build is stopped within one poll of the canary appearing, and continues after.
good_ps; : >"$t/count"
cat >"$t/dummy.sh" <<'D'
#!/bin/bash
# stand-in build: a parent and a child in one group, both counting
( while :; do echo c >>"$1.child"; sleep 0.2; done ) &
for i in $(seq 1 60); do echo p >>"$1"; sleep 0.2; done
kill $! 2>/dev/null
D
rm -f "$t/c" "$t/c.child"
GUARD_LOG="$t/log2.tsv" bash "$script" "${common[@]}" -- bash "$t/dummy.sh" "$t/c" >"$t/out2" 2>&1 &
gp=$!
sleep 1.5; : >"$canary"; sleep 3      # poll 1s: stopped by now
n1=$(wc -l <"$t/c"); k1=$(wc -l <"$t/c.child"); sleep 2; n2=$(wc -l <"$t/c"); k2=$(wc -l <"$t/c.child")
check "canary: parent process stopped" "$n1" "$n2"
check "canary: child process stopped too" "$k1" "$k2"
rm -f "$canary"; sleep 3
n3=$(wc -l <"$t/c")
[ "$n3" -gt "$n2" ] && echo "ok   canary removed: build continues" || { echo "FAIL build did not continue"; fail=1; }
echo 90 >"$t/temp"; sleep 3; n4=$(wc -l <"$t/c"); sleep 2; n5=$(wc -l <"$t/c")
check "temp 90: build stopped" "$n4" "$n5"
echo 60 >"$t/temp"; sleep 3
[ "$(wc -l <"$t/c")" -gt "$n5" ] && echo "ok   temp back: build continues" || { echo "FAIL no continue after temp"; fail=1; }
wait "$gp"; echo "rc=$?" >>"$t/out2"
grep -q GREEN "$t/out2" && echo "ok   stopped/continued build ends green" || { echo "FAIL no GREEN"; cat "$t/out2"; fail=1; }
grep -q "^pause-canary" "$t/log2.tsv" && grep -q "^pause-temp" "$t/log2.tsv" || { echo "FAIL pause lines not journaled"; fail=1; }
exit $fail
