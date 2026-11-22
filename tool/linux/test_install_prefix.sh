#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_INSTALL_PREFIX
# purpose: Offline test that the Linux bundle prefix is the bundle dir on a SECOND configure
#   over a build dir whose cache already holds /usr/local.
# intent: A minimal project includes the real linux/install_prefix.cmake. Case 1: cache seeded
#   with /usr/local (as a reused build dir has it), configure, prefix must be the bundle dir.
#   Case 2: configure twice from empty. MUTANT: the old guard (INITIALIZED_TO_DEFAULT) in place
#   of the include must leave /usr/local in case 1, proving the test can fail.
# context: Run: bash tool/linux/test_install_prefix.sh. Scratch under BARECHAT_SCRATCH or mktemp.
# END_TEST_INSTALL_PREFIX
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
real="$here/../../linux/install_prefix.cmake"
T="$(mktemp -d "${BARECHAT_SCRATCH:-${TMPDIR:-/tmp}}/instprefix.XXXXXX")"; trap 'rm -rf "$T"' EXIT
total=0; fails=""
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
proj() { # dir, include-body
  mkdir -p "$1"
  { printf 'cmake_minimum_required(VERSION 3.10)\nproject(t NONE)\n'
    printf 'set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")\n%s\n' "$2"; } > "$1/CMakeLists.txt"
}
prefix() { grep '^CMAKE_INSTALL_PREFIX:' "$1/CMakeCache.txt" | cut -d= -f2; }
good='include("'"$real"'")'
old='if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()'

run_case() { # name body -> prints prefix after seeded-cache configure
  proj "$T/$1/s" "$2"; mkdir -p "$T/$1/b"
  printf 'CMAKE_INSTALL_PREFIX:PATH=/usr/local\n' > "$T/$1/b/CMakeCache.txt"
  (cd "$T/$1/b" && cmake ../s >/dev/null 2>&1)
  prefix "$T/$1/b"
}
chk "reused cache gets bundle dir" "$(run_case good "$good")" "$T/good/b/bundle"
chk "old guard keeps /usr/local (mutant is live)" "$(run_case old "$old")" "/usr/local"

proj "$T/twice/s" "$good"; mkdir -p "$T/twice/b"
(cd "$T/twice/b" && cmake ../s >/dev/null 2>&1 && cmake ../s >/dev/null 2>&1)
chk "second configure from empty" "$(prefix "$T/twice/b")" "$T/twice/b/bundle"

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL of $total:$fails"; exit 1; fi
