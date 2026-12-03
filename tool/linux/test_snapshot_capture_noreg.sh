#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_SNAPSHOT_CAPTURE_NOREG
# purpose: Offline test that snapshot_capture.sh never registers an account.
# intent: With the capture account missing (stub `get` fails) the tool must exit non-zero, name the
#   missing account on stderr, never call `register`, and stop before any display or app starts.
#   Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# context: The stub stand_accounts.sh is found through STAND_TOOLS_DIR and logs its argv.
# END_TEST_SNAPSHOT_CAPTURE_NOREG
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fails=""; total=0
chk() { total=$((total+1)); [ "$2" = "$3" ] || fails="$fails ${1// /_}"; [ "$2" = "$3" ] || printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }
mkdir -p "$T/tools/scripts" "$T/bundle" "$T/bin"
printf '#!/bin/sh\necho "$*" >> "%s/acclog"\nexit 1\n' "$T" > "$T/tools/scripts/stand_accounts.sh"
printf '#!/bin/sh\nexit 0\n' > "$T/bundle/barechat.sh"; chmod +x "$T/bundle/barechat.sh"
# a display or app start would leave a mark: xvfb-run and dbus-run-session are shadowed
for c in xvfb-run dbus-run-session; do printf '#!/bin/sh\necho started >> "%s/started"\nexit 0\n' "$T" > "$T/bin/$c"; chmod +x "$T/bin/$c"; done
: > "$T/acclog"
STAND_HOMESERVER=http://x STAND_TOOLS_DIR="$T/tools" STAND_ACCOUNTS_FILE="$T/accounts" SNAP_WORK="$T/work" \
  SNAP_SUFFIX=nosuch SNAP_OUT="$T/out" PATH="$T/bin:$PATH" bash "$here/snapshot_capture.sh" "$T/bundle" >"$T/stdout" 2>"$T/stderr"
rc=$?
chk "exit is non-zero" "$([ $rc -ne 0 ] && echo y)" y
chk "stub saw a get" "$(grep -c '^get nosuch' "$T/acclog")" 1
chk "register never called" "$(grep -c register "$T/acclog")" 0
chk "stderr names the missing account" "$(grep -c 'bc_lin_nosuch' "$T/stderr" | sed 's/^[1-9][0-9]*$/named/')" named
chk "no display or app started" "$([ -e "$T/started" ] && echo started || echo none)" none
chk "no output written" "$([ -e "$T/out" ] && echo written || echo none)" none
# the prefix override reaches the accounts tool and the message
: > "$T/acclog"
STAND_HOMESERVER=http://x STAND_TOOLS_DIR="$T/tools" STAND_ACCOUNTS_FILE="$T/accounts" SNAP_WORK="$T/work" SNAP_PREFIX=bc_ux \
  SNAP_SUFFIX=nosuch SNAP_OUT="$T/out" PATH="$T/bin:$PATH" bash "$here/snapshot_capture.sh" "$T/bundle" >/dev/null 2>"$T/stderr"
chk "prefix override named" "$(grep -c 'bc_ux_nosuch' "$T/stderr" | sed 's/^[1-9][0-9]*$/named/')" named
chk "prefix override registers nothing" "$(grep -c register "$T/acclog")" 0
if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1
