#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_STAND_DEPS
# purpose: Test that stand_deps.sh reads the declared file stand-deps.txt and has no list of its own.
# intent: A dependency added only to the file must be reported; one removed from the file must not
#   be; the real file must name tesseract-ocr-rus; PATH is a private directory of stubs so the host
#   tools do not matter. Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# context: STAND_DEPS_LIB points at another copy of stand_deps.sh (a hard-coded one must turn it red).
# END_TEST_STAND_DEPS
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; lib="${STAND_DEPS_LIB:-$here/stand_deps.sh}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
n=0; bad=""
t() { local name="$1"; shift; n=$((n + 1)); "$@" >/dev/null 2>&1 || bad="$bad $name"; }
mkdir "$tmp/bin"
mk() { printf '#!/bin/sh\n%s\n' "$2" >"$tmp/bin/$1"; chmod +x "$tmp/bin/$1"; }
mk tool-a 'exit 0'
mk tesseract 'printf "List of available languages (2):\neng\nosd\n"'
run() { ( export PATH="$tmp/bin:/usr/bin:/bin"; . "$lib"; "$@" ); }
miss() { run stand_deps_missing "$@" 2>&1; }

printf 'core cmd tool-a pkg-a\n' >"$tmp/d1"
t present_ok env STAND_DEPS_FILE="$tmp/d1" bash -c 'export PATH="'"$tmp"'/bin:/usr/bin:/bin"; . "'"$lib"'"; stand_deps_missing'
# a tool added only to the file is reported with its package
printf 'core cmd tool-a pkg-a\ncore cmd tool-only-in-file-1379 pkg-new\n' >"$tmp/d2"
t added_to_file_is_reported test "$(STAND_DEPS_FILE="$tmp/d2" miss)" = "tool-only-in-file-1379 (apt: pkg-new)"
# a tool removed from the file is no longer asked for
printf '# only comments\n' >"$tmp/d3"
t removed_from_file_not_checked test -z "$(STAND_DEPS_FILE="$tmp/d3" miss)"
# a language item: rus absent in the stub, eng present
printf 'core ocrlang rus tesseract-ocr-rus\ncore ocrlang eng tesseract-ocr-eng\n' >"$tmp/d4"
t missing_language_reported test "$(STAND_DEPS_FILE="$tmp/d4" miss)" = "tesseract language rus (apt: tesseract-ocr-rus)"
# groups: wayland items are not asked for by default
printf 'wayland cmd wl-only-1379 pkg-w\n' >"$tmp/d5"
t group_default_core test -z "$(STAND_DEPS_FILE="$tmp/d5" miss)"
t group_selected test -n "$(STAND_DEPS_FILE="$tmp/d5" miss wayland)"
t unreadable_file_rc2 bash -c 'STAND_DEPS_FILE='"$tmp"'/none; . "'"$lib"'"; stand_deps_missing; [ $? = 2 ]'
# the real file
real="$here/stand-deps.txt"
t real_has_rus_package grep -qE '^core ocrlang rus tesseract-ocr-rus$' "$real"
t real_has_tesseract grep -qE '^core cmd tesseract ' "$real"
# no second copy of the list: no stand script names the language package or loops over tool names
t no_copy_in_code bash -c '! grep -lE "tesseract-ocr-rus" "$0"/*.sh "$0"/*.py 2>/dev/null | grep -v "test_stand_deps.sh"' "$here"
# ---- a skipped OCR run must not look green: private PATH without tesseract
nb="$tmp/nobin"; mkdir "$nb"; for f in /usr/bin/*; do b="${f##*/}"; [ "$b" = tesseract ] || ln -s "$f" "$nb/$b"; done
sk_out="$(PATH="$nb" bash "$here/test_word_at.sh" 2>/dev/null)"; sk_rc=$?
t word_at_skip_rc77 test "$sk_rc" = 77
t word_at_skip_no_ok_line bash -c '! printf "%s" "$0" | grep -q "TEST: OK"' "$sk_out"
g_out="$(PATH="$nb" bash "$here/test_wl_gates.sh" 2>/dev/null)"; g_rc=$?
t gates_skip_rc77 test "$g_rc" = 77
t gates_skip_no_ok_line bash -c '! printf "%s" "$0" | grep -q "TEST: OK"' "$g_out"
t gates_skip_line_counts bash -c 'printf "%s" "$0" | grep -qE "^TEST: SKIP [0-9]+ OCR cases \([0-9]+/[0-9]+ passed\) - install per stand-deps.txt$"' "$g_out"
# a real failure beats a skip (WL_TEST_MUTATE builds deliberately broken cases that must be red)
m_out="$(PATH="$nb" WL_TEST_MUTATE=1 bash "$here/test_wl_gates.sh" 2>/dev/null)"; m_rc=$?
t gates_fail_beats_skip_rc1 test "$m_rc" = 1
t gates_fail_beats_skip_line bash -c 'printf "%s" "$0" | tail -1 | grep -q "^TEST: FAIL"' "$m_out"
if [ -z "$bad" ]; then echo "TEST: OK $n/$n"; exit 0; fi
echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1
