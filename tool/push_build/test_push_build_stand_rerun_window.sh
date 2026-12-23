#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_STAND_RERUN_WINDOW_TEST
# purpose: Check which stand outages inside a run count as a stand down.
# intent: A short restart (3 bad samples in a row inside a mostly green run) is not marked; a mostly bad
#   window of PB_STAND_WINDOW_SEC inside a mostly green run is (the window slides, the whole-run share is
#   not the rule).
# context: Usage: tool/push_build/test_push_build_stand_rerun_window.sh [script]   (defaults to the push_build.sh next to this file; a
#   mutated copy can be passed). One summary line. Every check reads the journal, the stub marker files
#   or the dispatcher log, never the script source. Common setup: stand_rerun_test_lib.sh.
# END_PUSH_BUILD_STAND_RERUN_WINDOW_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/stand_rerun_test_lib.sh"

echo fail > "$T/scn_mode"
# watch file facts, read from the data: longest run of non-200 samples, and non-200 share x100 of the whole file
wf_run() { awk -F'\t' '$2!="200"{n++; if(n>m)m=n; next} {n=0} END{print m+0}' "$S/run-${1:0:12}/stand-watch.tsv"; }
wf_pct() { awk -F'\t' '$2!="200"{b++} END{print (NR ? int(100*b/NR) : 0)}' "$S/run-${1:0:12}/stand-watch.tsv"; }

# h) a short stand restart (3 bad samples in a row) inside a mostly green window is no stand down
echo 10 > "$T/scn_sleep"; seq_set "000 0" "000 0" "000 0" "200 0.01"; H="$(newm)"; tick
chk "h: the watch saw the restart (>=2 bad in a row)" "$([ "$(wf_run "$H")" -ge 2 ] && echo yes || echo no)" yes
chk "h: the run is mostly 200" "$([ "$(wf_pct "$H")" -lt 50 ] && echo yes || echo no)" yes
chk "h: FAIL row" "$(verdicts "$H")" "FAIL "
chk "h: short restart is no stand=down" "$(sd_rows "$H")" 0
tick; chk "h: no re-run" "$(rows_of "$H")" 1

# i) degradation: one window of PB_STAND_WINDOW_SEC is mostly bad while the whole run is mostly 200 -> stand=down
export PB_STAND_WINDOW_SEC=4
echo 12 > "$T/scn_sleep"; seq_set "200 0.01" "200 0.01" "200 0.01" "000 0" "000 0" "000 0" "000 0" "200 0.01"; I="$(newm)"; tick
chk "i: the whole run is mostly 200" "$([ "$(wf_pct "$I")" -lt 50 ] && echo yes || echo no)" yes
chk "i: the watch saw a bad window (>=3 bad in a row)" "$([ "$(wf_run "$I")" -ge 3 ] && echo yes || echo no)" yes
chk "i: a mostly bad window is stand=down" "$(sd_rows "$I")" 1
seq_set "200 0.01"; tick
chk "i: stand back -> runs again" "$(rows_of "$I")" 2
unset PB_STAND_WINDOW_SEC; rm -f "$T/scn_sleep"

finish
