#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TESTHS_START
# purpose: Start a matrix-hs binary detached as the current user and wait until
#   /_matrix/client/versions answers.
# input: env TESTHS_BIN (path), TESTHS_DATA (data dir), TESTHS_ADDR (default
#   127.0.0.1:18080), TESTHS_NAME (default localhost), TESTHS_PID (pid file,
#   default $TESTHS_DATA/hs.pid), TESTHS_WAIT seconds (default 30).
# output: prints the pid; rc 0 when it answers, 1 otherwise.
# sideEffects: setsid nohup process, pid file, log $TESTHS_DATA/hs.log.
# context: No path is baked in: the binary, its data and its address all come
#   from the environment. The binary takes no arguments; it is configured by
#   MATRIX_HS_LISTEN, MATRIX_HS_DATA_DIR, MATRIX_HS_SERVER_NAME.
# END_TESTHS_START
set -u
bin="${TESTHS_BIN:?TESTHS_BIN is not set}"; data="${TESTHS_DATA:?TESTHS_DATA is not set}"
addr="${TESTHS_ADDR:-127.0.0.1:18080}"; name="${TESTHS_NAME:-localhost}"
pidf="${TESTHS_PID:-$data/hs.pid}"; wait_s="${TESTHS_WAIT:-30}"
[ -x "$bin" ] || { echo "start: binary not executable" >&2; exit 1; }
mkdir -p "$data"
if [ -f "$pidf" ] && kill -0 "$(cat "$pidf")" 2>/dev/null; then echo "start: already running" >&2; exit 1; fi
MATRIX_HS_LISTEN="$addr" MATRIX_HS_DATA_DIR="$data" MATRIX_HS_SERVER_NAME="$name" setsid nohup "$bin" >"$data/hs.log" 2>&1 </dev/null &
pid=$!
echo "$pid" >"$pidf"
i=0
while [ "$i" -lt $((wait_s * 10)) ]; do
  kill -0 "$pid" 2>/dev/null || { echo "start: process exited" >&2; exit 1; }
  if curl --noproxy "*" -fsS -o /dev/null "http://$addr/_matrix/client/versions" 2>/dev/null; then echo "$pid"; exit 0; fi
  sleep 0.1; i=$((i + 1))
done
echo "start: no answer in ${wait_s}s" >&2; exit 1
