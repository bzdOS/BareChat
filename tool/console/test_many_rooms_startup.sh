#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_MANY_ROOMS_STARTUP
# purpose: Offline test of many_rooms_startup.sh with stub server and measure commands
#   (seams MRS_HS_START, MRS_HS_STOP, MRS_SETUP_CMD, MRS_MEASURE_CMD). No server, no core.
# intent: Checks the MANY_ROOMS line format, the PASS/FAIL rule at its boundaries
#   (sync_to_list_ms < 5000 and (per_room_requests == 0 or max_parallel > 1) and the MANY_ROOMS_TRUTH counts match), the TSV, the password file mode,
#   cleanup on success, failure and KEEP=1, and the request analysis (max overlap).
#   Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: MRS_SCRIPT points at another copy of the script (used to falsify the test).
# END_TEST_MANY_ROOMS_STARTUP
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; script="${MRS_SCRIPT:-$here/many_rooms_startup.sh}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
n=0; bad=""
chk() { local name="$1"; shift; n=$((n + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
fin() { if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi; echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; }

cat >"$tmp/start.sh" <<'S'
#!/usr/bin/env bash
echo start >>"$STUB_LOG"; mkdir -p "$TESTHS_DATA"; echo 4242 >"$TESTHS_DATA/hs.pid"
S
cat >"$tmp/stop.sh" <<'S'
#!/usr/bin/env bash
echo stop >>"$STUB_LOG"
S
cat >"$tmp/measure.sh" <<'S'
#!/usr/bin/env bash
stat -c %a "$PW" >"$STUB_PWMODE"
[ "${STUB_FAIL:-0}" = 1 ] && { echo "boom syt_secretvalue1234" >&2; exit 1; }
printf 'sync_to_list_ms=%s\nprobes_done_ms=%s\nper_room_requests=%s\nmax_parallel=%s\nlogin_ms=7\nmarker_expected=5\nmarker_seen=%s\nenc_expected=100\nenc_seen=%s\n' "$STUB_S2L" "$STUB_PD" "${STUB_PRR:-300}" "$STUB_MP" "${STUB_MSEEN:-5}" "${STUB_ESEEN:-100}" >"$RUN/measure.kv"
S
chmod +x "$tmp"/*.sh
export MRS_HS_START="$tmp/start.sh" MRS_HS_STOP="$tmp/stop.sh" MRS_SETUP_CMD=true MRS_MEASURE_CMD="$tmp/measure.sh"
export STUB_LOG="$tmp/calls" STUB_PWMODE="$tmp/pwmode" N=200

# run <s2l> <max_parallel> -> $tmp/out, $tmp/rc ; fresh base dir each time
run() {
  rm -rf "$tmp/base" "$tmp/calls"; mkdir -p "$tmp/base"
  env MRS_BASE="$tmp/base" STUB_S2L="$1" STUB_PD=2100 STUB_MP="$2" "${@:3}" bash "$script" >"$tmp/out" 2>"$tmp/err"; echo $? >"$tmp/rc"
}
verdict_is() { run "$1" "$2"; grep -q " verdict=$3\$" "$tmp/out" && [ "$(cat "$tmp/rc")" = "$4" ]; }

run 4999 2
chk format grep -Eq '^MANY_ROOMS: N=200 sync_to_list_ms=4999 probes_done_ms=2100 per_room_requests=300 max_parallel=2 verdict=(PASS|FAIL)$' "$tmp/out"
chk two-lines test "$(wc -l <"$tmp/out")" = 2
chk tsv-written test "$(ls "$tmp/base"/many-rooms-282-*.tsv 2>/dev/null | wc -l)" = 1
chk tsv-content grep -q -P '^sync_to_list_ms\t4999$' "$tmp"/base/many-rooms-282-*.tsv
chk tsv-login grep -q -P '^login_ms\t7$' "$tmp"/base/many-rooms-282-*.tsv
chk cleanup-rundir test -z "$(ls -d "$tmp"/base/hs-282-* 2>/dev/null)"
chk server-stopped grep -qx stop "$tmp/calls"
chk pw-mode-0600 grep -qx 600 "$tmp/pwmode"
chk pw-not-in-tsv bash -c '! grep -q "$(cat "$0")" "$1"' "$tmp/pwmode" "$tmp/out"

chk pass-below-bound verdict_is 4999 2 PASS 0
chk fail-at-bound verdict_is 5000 2 FAIL 1
chk fail-above-bound verdict_is 9000 4 FAIL 1
chk fail-serial verdict_is 100 1 FAIL 1
chk fail-zero-parallel verdict_is 100 0 FAIL 1
chk pass-fast-parallel verdict_is 0 2 PASS 0

# zero per-room requests: no parallelism needed
zero_ok() { run 100 0 STUB_PRR=0; grep -q " per_room_requests=0 max_parallel=0 verdict=PASS\$" "$tmp/out" && [ "$(cat "$tmp/rc")" = 0 ]; }
chk pass-zero-requests zero_ok
nonzero_serial() { run 100 1 STUB_PRR=3; grep -q " verdict=FAIL\$" "$tmp/out" && [ "$(cat "$tmp/rc")" = 1 ]; }
chk fail-some-requests-serial nonzero_serial
# truth line, and falsification: one marker missed / one encrypted room missed must fail the run
truth_ok() { run 100 2 STUB_PRR=0; grep -qx 'MANY_ROOMS_TRUTH: marker_expected=5 marker_seen=5 enc_expected=100 enc_seen=100' "$tmp/out"; }
chk truth-line truth_ok
missed_marker() { run 100 2 STUB_PRR=0 STUB_MSEEN=4; grep -q 'marker_seen=4 ' "$tmp/out" && grep -q ' verdict=FAIL$' "$tmp/out" && [ "$(cat "$tmp/rc")" = 1 ]; }
chk fail-missed-marker missed_marker
missed_enc() { run 100 2 STUB_PRR=0 STUB_ESEEN=99; grep -q ' verdict=FAIL$' "$tmp/out" && [ "$(cat "$tmp/rc")" = 1 ]; }
chk fail-missed-encrypted missed_enc

run 100 2 KEEP=1
chk keep-leaves-dir test -n "$(ls -d "$tmp"/base/hs-282-* 2>/dev/null)"
chk keep-still-stops grep -qx stop "$tmp/calls"

run 100 2 STUB_FAIL=1
chk measure-fail-rc test "$(cat "$tmp/rc")" != 0
chk measure-fail-no-line bash -c '! grep -q MANY_ROOMS "$0"' "$tmp/out"
chk measure-fail-cleanup test -z "$(ls -d "$tmp"/base/hs-282-* 2>/dev/null)"
chk measure-fail-stops grep -qx stop "$tmp/calls"
chk measure-fail-masks-token bash -c '! grep -q syt_secretvalue1234 "$0" "$1"' "$tmp/out" "$tmp/err"

# request analysis: start_ms end_ms method status path ; 3 overlapping room requests, 1 later room request, 1 non-room
cat >"$tmp/proxy.log" <<'L'
1000.0 1100.0 GET 200 /_matrix/client/v3/sync?timeout=0
1200.0 1300.0 GET 200 /_matrix/client/v3/rooms/!a:s/state/m.room.encryption/
1250.0 1350.0 GET 404 /_matrix/client/v3/rooms/!b:s/state/im.barechat.space_room/
1280.0 1400.0 GET 200 /_matrix/client/v3/rooms/!c:s/state/m.room.encryption/
1500.0 1510.0 GET 200 /_matrix/client/v3/rooms/!d:s/members
1200.0 1210.0 GET 200 /_matrix/client/v3/keys/query
L
chk analyze-counts bash -c 'bash "$0" --analyze "$1" | grep -q "^per_room_requests=4 max_parallel=3 total_requests=6 "' "$script" "$tmp/proxy.log"
# serial requests (touching intervals do not overlap)
cat >"$tmp/serial.log" <<'L'
1000.0 1100.0 GET 200 /_matrix/client/v3/rooms/!a:s/state/x/
1100.0 1200.0 GET 200 /_matrix/client/v3/rooms/!b:s/state/x/
1200.0 1300.0 GET 200 /_matrix/client/v3/rooms/!c:s/state/x/
L
chk analyze-serial bash -c 'bash "$0" --analyze "$1" | grep -q "^per_room_requests=3 max_parallel=1 "' "$script" "$tmp/serial.log"
# proxy delay: 4 concurrent requests, 100 ms each, must overlap (max_parallel >= 2, total < 4 x 100 ms)
pt_ok() { bash "$script" --proxy-test 100 >"$tmp/pt" 2>&1; local tot mp
  tot="$(sed -n 's/.*total_ms=\([0-9]*\).*/\1/p' "$tmp/pt")"; mp="$(sed -n 's/.*max_parallel=\([0-9]*\).*/\1/p' "$tmp/pt")"
  [ -n "$tot" ] && [ -n "$mp" ] && [ "$mp" -ge 2 ] && [ "$tot" -lt 400 ] && [ "$tot" -ge 100 ]; }
chk proxy-delay-parallel pt_ok
fin
