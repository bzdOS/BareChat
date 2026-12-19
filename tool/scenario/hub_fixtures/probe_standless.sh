#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_PROBE_STANDLESS
# purpose: Gate that a hub fixture runs green with no external BARECHAT_HS even
#   when HUBD_AGENT names a model/client - the lane condition that used to leave
#   k1.log empty and read as "no artefacts to verify".
# input: BC_CONSOLE_BIN must point to a console built from this tree (one that
#   carries the offline hub-view verb). Optional first arg is k1, k3 or k4.
# output: the fixture's verdict lines, ending in "<config>: green"; rc 0 only
#   when the fixture produced and agreed on its two artefacts.
# sideEffects: one temp hub dir, removed by the fixture; no homeserver, no network.
# END_FIXTURE_PROBE_STANDLESS
set -euo pipefail

config="${1:-k1}"
case "$config" in
  k1|k3|k4) ;;
  *) echo "probe: config must be k1, k3 or k4" >&2; exit 2 ;;
esac
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
: "${BC_CONSOLE_BIN:?probe needs BC_CONSOLE_BIN built from this tree}"
[ -x "$BC_CONSOLE_BIN" ] || { echo "probe: BC_CONSOLE_BIN is not executable" >&2; exit 2; }

out="$(mktemp "${TMPDIR:-/tmp}/hubfixture-probe.XXXXXX")"
trap 'rm -f "$out"' EXIT
rc=0
env -u BARECHAT_HS HUBD_AGENT=claude TMPDIR="${TMPDIR:-/tmp}" \
  "${config^^}_KEEP=1" BC_CONSOLE_BIN="$BC_CONSOLE_BIN" \
  bash "$root/tool/scenario/hub_fixtures/$config.sh" >"$out" 2>&1 || rc=$?
cat "$out"
[ "$rc" -eq 0 ] || exit "$rc"
grep -q "^${config}: green" "$out"
