#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_STAND_RERUN_TEST
# purpose: Check the stand-down re-run of push_build.sh with stubs. No stand, guest or device is touched.
# intent: Covers: a FAIL run whose stand samples are mostly bad is journalled FAIL with "stand=down:" and the
#   same sha runs again on a later tick once the gate probe answers 200 (no new commit), reusing its own
#   build; with the gate probe bad it does not run and the log says "waits: stand down"; PB_STAND_RERUN_MAX
#   stand-down rows end the re-runs. Falsification: a FAIL with all-200 or one isolated bad sample, and an OK
#   run with bad samples, are never marked or re-run. PB_STAND_UP_SEC: test_push_build_stand_rerun_up.sh;
#   the sliding window: test_push_build_stand_rerun_window.sh.
# context: Usage: tool/push_build/test_push_build_stand_rerun.sh [script]   (defaults to the push_build.sh next to this file; a
#   mutated copy can be passed). One summary line. Every check reads the journal, the stub marker files
#   or the dispatcher log, never the script source. Common setup: stand_rerun_test_lib.sh.
# END_PUSH_BUILD_STAND_RERUN_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/stand_rerun_test_lib.sh"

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

finish
