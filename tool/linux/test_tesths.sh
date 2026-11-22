#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_TESTHS
# purpose: Offline test of tesths/start.sh and tesths/stop.sh with a stub homeserver binary.
# intent: Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
#   No display and no real homeserver: the stub is a compiled C program that answers
#   /_matrix/client/versions on 127.0.0.1, so /proc/<pid>/exe really points at it.
# context: STAND_TEST_TESTHS_DIR points at another copy of tool/linux (default: this one).
# END_TEST_TESTHS
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; dir="${STAND_TEST_TESTHS_DIR:-$here}"
tmp="$(mktemp -d)"; trap '[ -f "$tmp/hs/hs.pid" ] && kill "$(cat "$tmp/hs/hs.pid")" 2>/dev/null; rm -rf "$tmp"' EXIT
n=0; bad=""
t() { local name="$1"; shift; n=$((n + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
fin() { if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi; echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; }

cat >"$tmp/stubhs.c" <<'C'
#include <arpa/inet.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
int main(int c, char **v) {
  (void)v;
  int port;
  const char *l = getenv("MATRIX_HS_LISTEN"), *d = getenv("MATRIX_HS_DATA_DIR"), *n = getenv("MATRIX_HS_SERVER_NAME");
  if (c != 1 || !l || !d || !n || strcmp(n, "localhost") || !strrchr(l, ':')) return 2;
  port = atoi(strrchr(l, ':') + 1);
  int s = socket(AF_INET, SOCK_STREAM, 0), one = 1;
  setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
  struct sockaddr_in a = {0}; a.sin_family = AF_INET; a.sin_port = htons(port); a.sin_addr.s_addr = htonl(0x7f000001);
  if (bind(s, (void *)&a, sizeof a) || listen(s, 5)) return 1;
  for (;;) { int k = accept(s, 0, 0); char b[2048]; read(k, b, sizeof b);
    const char *r = "HTTP/1.0 200 OK\r\nContent-Length: 19\r\n\r\n{\"versions\":[\"v1\"]}"; write(k, r, strlen(r)); close(k); }
}
C
cc -o "$tmp/stub-hs" "$tmp/stubhs.c" 2>/dev/null || { n=1; bad=" stub-hs-compile"; fin; }
port=$((20000 + $$ % 20000))
export TESTHS_BIN="$tmp/stub-hs" TESTHS_DATA="$tmp/hs" TESTHS_ADDR="127.0.0.1:$port" TESTHS_WAIT=10

# a missing binary is refused before anything is started
t start_requires_bin bash -c '! TESTHS_BIN=/nonexistent/hs bash "$0"' "$dir/tesths/start.sh"
t start_ok bash "$dir/tesths/start.sh"
t answers curl --noproxy "*" -fsS "http://127.0.0.1:$port/_matrix/client/versions"
t pidfile test -s "$tmp/hs/hs.pid"
t start_twice_refused bash -c '! bash "$0"' "$dir/tesths/start.sh"

# a pid that is not the binary must not be killed
sleep 60 & other=$!
cp "$tmp/hs/hs.pid" "$tmp/hs.pid.keep"; echo "$other" >"$tmp/hs/hs.pid"
t stop_refuses_other bash -c '! bash "$0"' "$dir/tesths/stop.sh"
t other_alive kill -0 "$other"
kill "$other" 2>/dev/null; cp "$tmp/hs.pid.keep" "$tmp/hs/hs.pid"

t stop_ok bash "$dir/tesths/stop.sh"
t port_free bash -c '! ss -ltn "sport = :$0" | grep -q LISTEN' "$port"
t proc_gone bash -c '! kill -0 "$0"' "$(cat "$tmp/hs.pid.keep")"
t no_pidfile test ! -e "$tmp/hs/hs.pid"
fin
