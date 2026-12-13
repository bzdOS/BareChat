#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_INSTALL_TEST
# purpose: Check install.sh against a temporary unit directory and a stub systemctl.
# intent: One command, one summary line. Covers: dry run writes nothing and
#   names files and commands; --apply writes both units with the values
#   substituted, runs daemon-reload and enable --now; a missing parameter refuses.
# context: Usage: tool/push_build/test_install.sh [install.sh]   (the falsification
#   passes a mutated copy; templates are read from the copy's own directory)
# END_PUSH_BUILD_INSTALL_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/install.sh}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" = "$3" ]; then :; else fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; fi; }
printf '#!/bin/sh\necho "$*" >> "%s/calls"\n' "$T" > "$T/sc.sh"; chmod +x "$T/sc.sh"
export PB_SYSTEMCTL="$T/sc.sh"
A=(--tree /x/tree --env /x/e.env --user svcuser --unit-dir "$T/units")

out="$(bash "$SCRIPT" "${A[@]}")"; rc=$?
chk "dry run exits 0" "$rc" 0
chk "dry run writes no units" "$(ls "$T/units" 2>/dev/null | wc -l)" 0
chk "dry run runs no systemctl" "$(test -e "$T/calls" && echo ran || echo none)" none
chk "dry run names the service file" "$(printf '%s\n' "$out" | grep -c "would write $T/units/barechat-autobuild.service")" 1
chk "dry run names enable --now" "$(printf '%s\n' "$out" | grep -c 'enable --now barechat-autobuild.timer')" 1

bash "$SCRIPT" "${A[@]}" --apply >/dev/null; rc=$?
chk "apply exits 0" "$rc" 0
S="$T/units/barechat-autobuild.service"
chk "service has user" "$(grep -c '^User=svcuser$' "$S")" 1
chk "service has env file" "$(grep -c '^EnvironmentFile=/x/e.env$' "$S")" 1
chk "service has exec from tree" "$(grep -c '^ExecStart=/x/tree/tool/push_build/push_build.sh$' "$S")" 1
chk "service has checkout in tree" "$(grep -c -- '-C /x/tree checkout' "$S")" 1
chk "service unmounts portals its runs left" "$(grep -c '^ExecStopPost=-/x/tree/tool/push_build/portal_teardown.sh$' "$S")" 1
chk "service Nice" "$(grep -c '^Nice=19$' "$S")" 1
chk "service idle IO" "$(grep -c '^IOSchedulingClass=idle$' "$S")" 1
chk "no placeholder left" "$(grep -c '@[A-Z]*@' "$S")" 0
chk "timer written" "$(grep -c '^OnUnitInactiveSec=1min$' "$T/units/barechat-autobuild.timer")" 1
chk "daemon-reload called" "$(grep -c '^daemon-reload$' "$T/calls")" 1
chk "enable --now called" "$(grep -c '^enable --now barechat-autobuild.timer$' "$T/calls")" 1

bash "$SCRIPT" --env /x/e.env --user u --unit-dir "$T/u2" --apply >/dev/null 2>&1; rc=$?
chk "missing --tree refuses" "$rc" 2
chk "refusal writes nothing" "$(ls "$T/u2" 2>/dev/null | wc -l)" 0

if [ "$fail" = 0 ]; then echo "test_install: $total/$total ok"; else echo "test_install: $((total-fail))/$total ok, $fail FAILED"; exit 1; fi
