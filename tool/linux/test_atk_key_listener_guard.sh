#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_ATK_KEY_LISTENER_GUARD
# purpose: Behaviour test of linux/atk_key_listener_guard.cc against real GTK 3.
# intent: The app died with SIGSEGV in gtk_main_do_event while typing: the
#   AT-SPI bridge removed its key listener from inside GTK's key-listener
#   walk, freeing the list node the walk stood on. The test program
#   (tool/linux/atk_key_listener_walk.cc) registers a self-removing listener A
#   and a counting listener B and sends three key presses through
#   gtk_main_do_event. Built with ASan, whose free fill turns any read of the
#   freed node into a crash.
#   guarded: must exit 0 with "A=1 B=3" (A is called once, its removal waits
#     until the walk is over, B is called on every press).
#   bare (MUTANT, stock GTK): must die by a signal, proving the test sees the
#     bug the guard removes.
# context: Run: bash tool/linux/test_atk_key_listener_guard.sh. Needs g++,
#   gtk+-3.0 dev files and xvfb-run. Scratch under BARECHAT_SCRATCH or mktemp.
# END_TEST_ATK_KEY_LISTENER_GUARD
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
linux="$here/../../linux"
T="$(mktemp -d "${BARECHAT_SCRATCH:-${TMPDIR:-/tmp}}/atkguard.XXXXXX")"; trap 'rm -rf "$T"' EXIT
for tool in g++ pkg-config xvfb-run; do
  command -v "$tool" >/dev/null || { echo "TEST: SKIP missing $tool"; exit 0; }
done
pkg-config --exists gtk+-3.0 || { echo "TEST: SKIP missing gtk+-3.0 dev files"; exit 0; }

# shellcheck disable=SC2046
g++ -g -O0 -fsanitize=address -I"$linux" \
  "$here/atk_key_listener_walk.cc" "$linux/atk_key_listener_guard.cc" \
  -o "$T/walk" $(pkg-config --cflags --libs gtk+-3.0) 2>"$T/cc.err" \
  || { cat "$T/cc.err" >&2; echo "TEST: FAIL compile"; exit 1; }

run() { # mode -> stdout to $T/<mode>.out, exit code echoed
  env NO_AT_BRIDGE=1 GDK_BACKEND=x11 G_SLICE=always-malloc \
    ASAN_OPTIONS=detect_leaks=0:handle_segv=0:max_free_fill_size=4096:free_fill_byte=190 \
    xvfb-run -a "$T/walk" "$1" >"$T/$1.out" 2>"$T/$1.err"
  echo $?
}

total=0; fails=""
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }

rc=$(run guarded)
chk "guarded exit" "$rc" "0"
chk "guarded calls" "$(cat "$T/guarded.out")" "A=1 B=3"
[ "$rc" = 0 ] || tail -5 "$T/guarded.err" >&2

rc=$(run bare)
# xvfb-run passes the child's status through: a signal death is 128+N, ASan's
# own report exits 1; either way it is not the clean 0 with all calls counted.
if [ "$rc" = 0 ] && [ "$(cat "$T/bare.out")" = "A=1 B=3" ]; then
  chk "bare (stock GTK) must crash on the freed node" "survived" "crashed"
else
  chk "bare (stock GTK) must crash on the freed node" "crashed" "crashed"
fi

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL$fails"; exit 1; fi
