#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_PUSH_BUILD_BT_EVICT_TEST
# purpose: Check that a build tree over its ceiling loses the longest unused cargo files first.
# intent: bt_clean alone, cut out of the script between its anchors, on a temp tree of real files.
#   (a) over by one file: only the longest unused one goes, build/ stays. (b) a file read lately is kept
#   though written long ago; hard links leave together; build script outputs and fingerprints stay.
#   (c) when the cargo files are not enough, build/ goes too. (d) under the ceiling nothing is touched.
# context: Usage: tool/push_build/test_push_build_bt_evict.sh [script]
# END_PUSH_BUILD_BT_EVICT_TEST
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${1:-$HERE/push_build.sh}"
T="$(mktemp -d)" && [ -n "$T" ] && [ -d "$T" ] || { echo "FAIL: mktemp -d gave no directory"; exit 2; }
trap 'rm -rf "$T"' EXIT
fail=0; total=0
chk() { total=$((total+1)); if [ "$2" != "$3" ]; then fail=$((fail+1)); printf 'FAIL %s: want [%s] got [%s]\n' "$1" "$3" "$2"; else printf 'PASS %s\n' "$1"; fi; }
now() { date -u +%FT%TZ; }
jappend() { cat >> "$T/journal"; }
sed -n '/^# START_BT_CLEAN$/,/^# END_BT_CLEAN$/p' "$SCRIPT" > "$T/fn.sh"
grep -q '^bt_clean()' "$T/fn.sh" || { echo "TEST: FAIL no bt_clean block in $SCRIPT"; exit 1; }
. "$T/fn.sh"

WT="$T/wt"; D="$WT/native/core/target/debug"
mk() { # path days_since_write days_since_read
  mkdir -p "$(dirname "$1")"; head -c 1048576 /dev/urandom > "$1"
  touch -m -d "$2 days ago" "$1"; touch -a -d "$3 days ago" "$1"
}
tree() {
  rm -rf "$WT" "$T/journal"
  mk "$D/deps/old-1" 9 9; mk "$D/deps/mid-2" 5 5; mk "$D/deps/used-3" 20 0; mk "$D/deps/new-4" 1 1
  mk "$D/deps/bin-5" 7 7; ln "$D/deps/bin-5" "$D/bin"
  mk "$D/build/x/out/gen" 30 30; mk "$D/.fingerprint/x/f" 30 30; mk "$WT/build/app.o" 30 30
}
have() { (cd "$WT" && find . -type f | sed 's|^\./||; s|native/core/target/debug/||' | sort | tr '\n' ' '); }
size() { du -sk "$WT" | cut -f1; }

tree; BT_CEILING_KB=$(($(size) - 100)); bt_clean br
chk "(a) only the longest unused file went" "$(have)" ".fingerprint/x/f bin build/app.o build/x/out/gen deps/bin-5 deps/mid-2 deps/new-4 deps/used-3 "
chk "(a) one journal line, no build/ removal" "$(wc -l < "$T/journal") $(grep -c 'build/ removed' "$T/journal")" "1 0"

tree; BT_CEILING_KB=$(($(size) - 2500)); bt_clean br
chk "(b) old, hard-linked and mid go; the one read lately stays" "$(have)" ".fingerprint/x/f build/app.o build/x/out/gen deps/new-4 deps/used-3 "

tree; BT_CEILING_KB=100; bt_clean br
chk "(c) not enough: build/ goes, build script outputs stay" "$(have)" ".fingerprint/x/f build/x/out/gen "
chk "(c) both removals are journalled" "$(wc -l < "$T/journal")" 2

tree; BT_CEILING_KB=$(($(size) + 100)); before="$(have)"; bt_clean br
chk "(d) under the ceiling nothing goes" "$(have)" "$before"
chk "(d) no journal line" "$([ -e "$T/journal" ] && echo yes || echo no)" no

if [ "$fail" = 0 ]; then echo "TEST: OK $total/$total"; exit 0; fi
echo "TEST: FAIL $fail of $total"; exit 1
