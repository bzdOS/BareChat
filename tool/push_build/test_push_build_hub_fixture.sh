#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_HUB_FIXTURE_TEST
# purpose: Check the hub-fixture stage of push_build.sh (<branch dir>/hubfixture.line).
# intent: (a) a green fixture set gives HUBFIXTURE OK with verify_kconfig and all nine
#   .hub.g.tsv tables named in the verdict NOTE; (b) a red fixture fails the run and names
#   hubfixture:fail; (c) a run with only eight tables is not green; (d) PB_HUBFIXTURE=0 leaves
#   the row off and never calls the fixture; (e) a tree without the fixtures is off, not OK;
#   (f) a red one_store check after green fixtures fails the run and names the copy.
# context: Usage: tool/push_build/test_push_build_hub_fixture.sh [script]   (a falsification
#   passes a mutated copy). The fixture is a stub (PB_HUBFIXTURE_CMD); no hub, console, device,
#   node or guest is touched. One summary line.
# END_PUSH_BUILD_HUB_FIXTURE_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }

C="$T/canon.git"; S="$T/state"
git -c init.defaultBranch=master init -q --bare "$C"
newm() {
  local p t n
  if p="$(git -C "$C" rev-parse -q --verify refs/heads/master)"; then
    t="$(git -C "$C" rev-parse "$p^{tree}")"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -p "$p" -m "m $RANDOM")"
  else
    t="$(git -C "$C" hash-object -t tree -w /dev/null)"
    n="$(GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -C "$C" commit-tree "$t" -m root)"
  fi
  git -C "$C" update-ref refs/heads/master "$n"; printf '%s' "$n"
}
printf '#!/bin/sh\ncat >> "%s/hub"\n' "$T" > "$T/hubcap.sh"
printf '#!/bin/sh\necho "STAGE stub $1"\nexit 0\n' > "$T/pipe.sh"
printf 'MemAvailable: 20000000 kB\nSwapFree: 40000000 kB\n' > "$T/mem.ok"
printf 'echo "HEADLESS GATE: OK app=ok core=console:ok"\n' > "$T/hl.sh"
# fixture stub: name the nine generated tables and print the verifier's verdict
cat > "$T/hf.sh" <<EOF
#!/bin/sh
echo called >> "$T/hf_called"
if [ "\$0" = one_store ] || [ "\$1" = one_store ]; then
  [ "\$(cat "$T/hf_mode" 2>/dev/null)" != copy ] || { echo "red: the hub's text lies outside the hub folder: cache/view (file, 1)"; echo "one_store: FAIL"; exit 1; }
  echo "one_store: OK"; exit 0
fi
case "\$(cat "$T/hf_mode" 2>/dev/null || echo ok)" in
  fail) echo "red: k3 divergence at line 2"; exit 1;;
  short) for t in agent_task_visible connect_midrun hub_catalog_view hub_silent_setup reaction_decision role_reply sync_status task_card_status; do echo "\$t.hub.g.tsv\tstep\tpass\t"; done;;
  *) for t in agent_task_visible connect_midrun hub_catalog_view hub_silent_setup reaction_decision role_reply sync_status task_card_status thread_details; do echo "\$t.hub.g.tsv\tstep\tpass\t"; done;;
esac
echo "verify_kconfig: OK"
exit 0
EOF
export PB_DEFAULT_TASK=tk-0001 PB_CANON="$C" PB_STATE="$S" PB_BUILD_TREE="$T/wt" \
  PB_PIPELINE_CMD="bash $T/pipe.sh" PB_HUB_CMD="bash $T/hubcap.sh" PB_MEMINFO="$T/mem.ok" \
  PB_REQUIRED_PLATFORMS=android PB_HEADLESS_CMD="sh $T/hl.sh" PB_HUBFIXTURE_CMD="sh $T/hf.sh \"\$0\"" \
  PB_CONSOLE_FROM_SHA=0
unset PB_HUBFIXTURE
reset() { rm -f "$T/hub" "$T/hf_called" "$T/hf_mode"; }
line() { sed -n 1p "$S/master/hubfixture.line" 2>/dev/null; }
v3line() { sed -n 5p "$S/master/verdict3" 2>/dev/null; }
tickres() { grep -E " (OK|FAIL|YELLOW) master " "$S/tick.log" | tail -1 | cut -d' ' -f2; }
newm >/dev/null; bash "$SCRIPT"   # baseline tick

# (a) green fixture set
reset; newm >/dev/null; bash "$SCRIPT"
chk "a: row OK" "$(line | cut -d' ' -f1,2)" "HUBFIXTURE OK"
chk "a: verify in row" "$(line | grep -c 'verify_kconfig=OK')" 1
chk "a: nine tables in row" "$(line | grep -o 'scenarios=9')" "scenarios=9"
chk "a: four fixtures and one_store called" "$(wc -l < "$T/hf_called")" 5
chk "a: one_store in row" "$(line | grep -c 'one_store=OK')" 1
chk "a: note carries the row" "$(grep 'push_build verdict' "$T/hub" | grep -c 'HUBFIXTURE OK')" 1
chk "a: verdict3 has six rows" "$(wc -l < "$S/master/verdict3")" 6
chk "a: fifth row is the fixture row" "$(v3line | cut -d' ' -f1,2)" "HUBFIXTURE OK"
chk "a: run stays green" "$(tickres)" "OK"

# (b) a red fixture fails the run
reset; echo fail > "$T/hf_mode"; newm >/dev/null; bash "$SCRIPT"
chk "b: row FAIL" "$(line | cut -d' ' -f1,2)" "HUBFIXTURE FAIL"
chk "b: reason named" "$(line | grep -c 'divergence')" 1
chk "b: run FAIL" "$(tickres)" "FAIL"
chk "b: note names the step" "$(grep 'push_build master .*: FAIL' "$T/hub" | grep -c 'hubfixture:fail')" 1
chk "b: fifth row FAIL" "$(v3line | cut -d' ' -f1,2)" "HUBFIXTURE FAIL"

# (c) only eight tables ran: not green
reset; echo short > "$T/hf_mode"; newm >/dev/null; bash "$SCRIPT"
chk "c: row FAIL" "$(line | cut -d' ' -f1,2)" "HUBFIXTURE FAIL"
chk "c: count named" "$(line | grep -c 'only 8 of 9')" 1
chk "c: run FAIL" "$(tickres)" "FAIL"

# (f) a second copy of the data: not green, and the place is named
reset; echo copy > "$T/hf_mode"; newm >/dev/null; bash "$SCRIPT"
chk "f: row FAIL" "$(line | cut -d' ' -f1,2)" "HUBFIXTURE FAIL"
chk "f: copy named" "$(line | grep -c 'one_store: red: .*cache/view')" 1
chk "f: run FAIL" "$(tickres)" "FAIL"

# (d) disabled: off, fixture never called, run still green
reset; export PB_HUBFIXTURE=0; newm >/dev/null; bash "$SCRIPT"
chk "d: row off" "$(line | cut -d' ' -f1,2)" "HUBFIXTURE off"
chk "d: fixture never called" "$(ls "$T/hf_called" 2>/dev/null | wc -l)" 0
chk "d: fifth row off" "$(v3line | cut -d' ' -f1,2)" "HUBFIXTURE off"
chk "d: run green" "$(tickres)" "OK"
unset PB_HUBFIXTURE

# (e) a tree without the fixtures: off, never a false green
reset; mv "$T/hf.sh" "$T/hf.hidden"; unset PB_HUBFIXTURE_CMD; newm >/dev/null; bash "$SCRIPT"
chk "e: row off" "$(line | cut -d' ' -f1,2)" "HUBFIXTURE off"
chk "e: reason" "$(line | grep -c 'no hub fixtures in this tree')" 1
chk "e: fifth row off" "$(v3line | cut -d' ' -f1,2)" "HUBFIXTURE off"
chk "e: run green" "$(tickres)" "OK"

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total"; exit 1
