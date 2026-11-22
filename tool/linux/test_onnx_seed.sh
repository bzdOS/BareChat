#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_ONNX_SEED
# purpose: Offline test of onnx_seed.sh: good sha, bad sha, missing file, unset env, bad archive.
# intent: A tiny fake archive (one include header) is built in a temp dir; no network is used.
#   Falsification: a copy of the script with the sha comparison removed must turn the bad-sha
#   case green-when-it-should-be-red (checked by the MUTANT case below).
# context: Run: bash tool/linux/test_onnx_seed.sh. Prints `TEST: OK n/n` or `TEST: FAIL k of n: names`.
# END_TEST_ONNX_SEED
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
total=0; fails=""
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
tree=onnxruntime-linux-x64-9.9.9
mkdir -p "$T/src/$tree/include"; : > "$T/src/$tree/include/onnxruntime_cxx_api.h"
tar -C "$T/src" -czf "$T/$tree.tgz" "$tree"
good="$(sha256sum "$T/$tree.tgz" | cut -d' ' -f1)"
bad="$(printf '%064d' 0)"
run() { # script dest archive sha -> rc
  BARECHAT_ONNX_ARCHIVE="$3" BARECHAT_ONNX_SHA256="$4" bash "$1" "$2" >"$T/out" 2>&1; echo $?; }

chk "good sha rc" "$(run "$here/onnx_seed.sh" "$T/d1" "$T/$tree.tgz" "$good")" 0
chk "good sha extracts" "$([ -f "$T/d1/$tree/include/onnxruntime_cxx_api.h" ] && echo y)" y
chk "second run rc" "$(run "$here/onnx_seed.sh" "$T/d1" "$T/$tree.tgz" "$good")" 0
chk "bad sha rc" "$(run "$here/onnx_seed.sh" "$T/d2" "$T/$tree.tgz" "$bad")" 1
chk "bad sha extracts nothing" "$([ -e "$T/d2" ] && echo y || echo n)" n
chk "bad sha says so" "$(grep -c 'expected' "$T/out")" 1
chk "missing file rc" "$(run "$here/onnx_seed.sh" "$T/d3" "$T/none.tgz" "$good")" 1
chk "missing file says so" "$(grep -c 'does not exist' "$T/out")" 1
chk "unset archive rc" "$(run "$here/onnx_seed.sh" "$T/d4" "" "$good")" 1
chk "unset sha rc" "$(run "$here/onnx_seed.sh" "$T/d5" "$T/$tree.tgz" "")" 1
printf 'not a tgz' > "$T/junk.tgz"; js="$(sha256sum "$T/junk.tgz" | cut -d' ' -f1)"
chk "bad archive rc" "$(run "$here/onnx_seed.sh" "$T/d6" "$T/junk.tgz" "$js")" 1

# mutant: sha comparison removed -> the bad-sha case must now wrongly succeed
grep -v 'expected \$want' "$here/onnx_seed.sh" > "$T/mutant.sh"
chk "mutant accepts bad sha (instrument is live)" "$(run "$T/mutant.sh" "$T/d7" "$T/$tree.tgz" "$bad")" 0

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL $(echo $fails | wc -w) of $total:$fails"; exit 1; fi
