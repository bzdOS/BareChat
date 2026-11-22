#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_ARCHIVE_SEED
# purpose: Offline test of archive_seed.sh: good sha, bad sha, missing file, unset env, unknown
#   name, already in place, stale target replaced.
# intent: A tiny fake zip stands in for the archive; no network. A MUTANT copy of the script
#   with the sha comparison removed must accept the bad sha, proving the test can fail.
# context: Run: bash tool/linux/test_archive_seed.sh. Prints `TEST: OK n/n` or `TEST: FAIL ...`.
# END_TEST_ARCHIVE_SEED
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T="$(mktemp -d "${BARECHAT_SCRATCH:-${TMPDIR:-/tmp}}/archseed.XXXXXX")"; trap 'rm -rf "$T"' EXIT
total=0; fails=""
chk() { total=$((total+1)); [ "$2" = "$3" ] || { fails="$fails ${1// /_}"; printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2" >&2; }; }
f=libwebrtc-linux-x64-release.zip
dir=third_party/flutter_webrtc/third_party/downloads
printf 'fake zip' > "$T/a.zip"
good="$(sha256sum "$T/a.zip" | cut -d' ' -f1)"; bad="$(printf '%064d' 0)"
run() { # script root archive sha -> rc
  BARECHAT_WEBRTC_ARCHIVE="$3" BARECHAT_WEBRTC_SHA256="$4" bash "$1" webrtc "$2" >"$T/out" 2>&1; echo $?; }

chk "good rc" "$(run "$here/archive_seed.sh" "$T/r1" "$T/a.zip" "$good")" 0
chk "good copies" "$(cmp -s "$T/a.zip" "$T/r1/$dir/$f" && echo y)" y
chk "second run rc" "$(run "$here/archive_seed.sh" "$T/r1" "$T/a.zip" "$good")" 0
chk "second run says in place" "$(grep -c 'already in place' "$T/out")" 1
mkdir -p "$T/r2/$dir"; printf stale > "$T/r2/$dir/$f"
chk "stale target rc" "$(run "$here/archive_seed.sh" "$T/r2" "$T/a.zip" "$good")" 0
chk "stale target replaced" "$(cmp -s "$T/a.zip" "$T/r2/$dir/$f" && echo y)" y
chk "bad sha rc" "$(run "$here/archive_seed.sh" "$T/r3" "$T/a.zip" "$bad")" 1
chk "bad sha copies nothing" "$([ -e "$T/r3" ] && echo y || echo n)" n
chk "bad sha says expected" "$(grep -c 'expected' "$T/out")" 1
chk "missing file rc" "$(run "$here/archive_seed.sh" "$T/r4" "$T/none.zip" "$good")" 1
chk "missing file says so" "$(grep -c 'does not exist' "$T/out")" 1
chk "unset archive rc" "$(run "$here/archive_seed.sh" "$T/r5" "" "$good")" 1
chk "unset sha rc" "$(run "$here/archive_seed.sh" "$T/r6" "$T/a.zip" "")" 1
BARECHAT_WEBRTC_ARCHIVE="$T/a.zip" BARECHAT_WEBRTC_SHA256="$good" bash "$here/archive_seed.sh" nosuch "$T/r7" >/dev/null 2>&1
chk "unknown name rc" "$?" 1

grep -v 'expected \$want' "$here/archive_seed.sh" > "$T/mutant.sh"
chk "mutant accepts bad sha (instrument is live)" "$(run "$T/mutant.sh" "$T/r8" "$T/a.zip" "$bad")" 0

if [ -z "$fails" ]; then echo "TEST: OK $total/$total"; else echo "TEST: FAIL of $total:$fails"; exit 1; fi
