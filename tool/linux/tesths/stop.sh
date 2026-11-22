#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TESTHS_STOP
# purpose: Stop the matrix-hs started by start.sh, by pid only.
# input: env TESTHS_BIN, TESTHS_DATA, TESTHS_ADDR, TESTHS_PID as in start.sh.
# output: rc 0 if stopped and the port is free; 1 if the pid is not that binary or the port stays busy.
# sideEffects: SIGTERM (SIGKILL after 10 s) to the pid, removes the pid file.
# context: /proc/<pid>/exe must resolve to TESTHS_BIN, otherwise nothing is killed.
# END_TESTHS_STOP
set -u
bin="${TESTHS_BIN:?TESTHS_BIN is not set}"; data="${TESTHS_DATA:?TESTHS_DATA is not set}"
addr="${TESTHS_ADDR:-127.0.0.1:18080}"; pidf="${TESTHS_PID:-$data/hs.pid}"
pid="$(cat "$pidf" 2>/dev/null)"
case "$pid" in ''|*[!0-9]*) echo "stop: no valid pid file" >&2; exit 1 ;; esac
if [ -e "/proc/$pid" ]; then
  [ "$(readlink -f "/proc/$pid/exe")" = "$(readlink -f "$bin")" ] || { echo "stop: pid $pid is not the binary" >&2; exit 1; }
  kill "$pid"
  i=0; while [ -e "/proc/$pid" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
  [ -e "/proc/$pid" ] && { kill -9 "$pid"; sleep 0.5; }
fi
rm -f "$pidf"
port="${addr##*:}"
if ss -ltn "sport = :$port" 2>/dev/null | grep -q LISTEN; then echo "stop: port $port still busy" >&2; exit 1; fi
exit 0
