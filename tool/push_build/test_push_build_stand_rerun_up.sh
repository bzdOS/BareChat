#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_STAND_RERUN_UP_TEST
# purpose: Check that a re-run after a stand down waits until the stand stays up.
# intent: With PB_STAND_UP_SEC the re-run waits until the stand has answered 200 that long in a row; a bad
#   probe resets the streak.
# context: Usage: tool/push_build/test_push_build_stand_rerun_up.sh [script]   (defaults to the push_build.sh next to this file; a
#   mutated copy can be passed). One summary line. Every check reads the journal, the stub marker files
#   or the dispatcher log, never the script source. Common setup: stand_rerun_test_lib.sh.
# END_PUSH_BUILD_STAND_RERUN_UP_TEST
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/stand_rerun_test_lib.sh"

# g) crash-looping stand: the re-run waits until the stand has answered 200 for PB_STAND_UP_SEC in a row
echo fail > "$T/scn_mode"; seq_set "000 0"; G="$(newm)"; tick
chk "g: first run stand-down" "$(sd_rows "$G")" 1
export PB_STAND_UP_SEC=2
seq_set "200 0.01"; tick
chk "g: first 200 alone does not start the re-run" "$(rows_of "$G")" 1
chk "g: waits line names the up time" "$(tl | grep -c "tip ${G:0:12} waits: stand up ")" 1
seq_set "000 0"; tick
chk "g: a bad probe resets the streak" "$([ -e "$S/stand-up-since" ] && echo kept || echo reset)" reset
seq_set "200 0.01"; tick; sleep 1
chk "g: still waiting inside the window" "$(rows_of "$G")" 1
sleep 2; tick
chk "g: 200 for the whole window -> re-run" "$(rows_of "$G")" 2
export PB_STAND_UP_SEC=0

finish
