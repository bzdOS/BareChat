#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_E2EE_REACTION_PROBE
# purpose: Run the two-process encrypted-reaction probe: sender and receiver
#   are separate OS processes against a real test homeserver.
# input: env STAND_HOMESERVER (base URL of the test homeserver)
# output: bob's VERDICT block; exit 0 only when bob's assertions held.
# sideEffects: registers two throwaway accounts; uses a random one-run password
#   that is never printed or stored.
# END_E2EE_REACTION_PROBE
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
: "${STAND_HOMESERVER:?STAND_HOMESERVER is not set}"
cd "$(dirname "$0")/../native/barechat_core"
export RACEFIX_PASSWORD="$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')Aa1!"
suffix="$(date +%s | tail -c 7)$$"
hand="$(mktemp)"
blog="$(mktemp)"
cargo build --bin bc_console >"$blog" 2>&1 || { cat "$blog" >&2; rm -f "$blog"; echo "cargo build failed" >&2; exit 1; }
echo "[probe] recompiled crates:"; grep -E '^ *(Compiling|Finished)' "$blog" || echo "  (none: bc_console was up to date)"
rm -f "$blog"
bin="${CARGO_TARGET_DIR:-target}/debug/bc_console"
"$bin" racefix reaction alice "$suffix" "$hand" &
apid=$!
rc=0
"$bin" racefix reaction bob "$suffix" "$hand" || rc=$?
wait "$apid" || { echo "alice process failed" >&2; rc=1; }
rm -f "$hand"
exit "$rc"
