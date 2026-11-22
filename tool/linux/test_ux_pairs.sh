#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_TEST_UX_PAIRS
# purpose: Offline test of ux_pairs.sh on stub frames: no build, no app, no server.
# intent: Checked both ways: with a frame missing on one side and an unmapped item the run must
#   write MISSING rows, count them in the one summary line and exit 3; with all frames present it
#   must exit 0 with no MISSING. UX_PAIRS_SCRIPT points the test at another copy of the script
#   (used to show the test fails when the script writes PAIR for an item without a frame).
# context: Prints `TEST: OK n/n` or `TEST: FAIL k of n: <names>`, exit 0/1.
# END_TEST_UX_PAIRS
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
sut="${UX_PAIRS_SCRIPT:-$here/ux_pairs.sh}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
n=0; bad=""
check() { n=$((n + 1)); if [ "$2" = ok ]; then :; else bad="$bad $1"; fi; }
# stub scenario: the frames each side "shot" come from STUB_FRAMES_<side> where the side is told by the bundle dir name
cat >"$tmp/stub.sh" <<'SH'
#!/usr/bin/env bash
d="$WL_OUT/scn-stub"; mkdir -p "$d"; : >"$d/steps.tsv"
side="$(basename "$WL_BUNDLE")"
for f in $(eval echo "\$FR_$side"); do printf 'png-%s-%s' "$side" "$f" >"$d/$f.png"; done
printf 'SCENARIO: OK steps=1 table=%s\n' "$d/steps.tsv"
SH
chmod +x "$tmp/stub.sh"
mkdir -p "$tmp/b_before" "$tmp/b_after"
printf '1\tf-login\tlogin\n2\tf-list\tlist\n3\tf-chat\tchat\n' >"$tmp/map"
export UX_PAIRS_SCENARIO="$tmp/stub.sh"
# case 1: item 2 lacks its frame on the after side, item 9 is not in the map
export "FR_b_before=f-login f-list f-chat" "FR_b_after=f-login f-chat"
bash "$sut" --before "$tmp/b_before" --after "$tmp/b_after" --items 1,2,3,9 --out "$tmp/o1" --map "$tmp/map" >"$tmp/o1.txt" 2>"$tmp/o1.err"; rc=$?
last="$(tail -1 "$tmp/o1.txt")"
[ "$rc" = 3 ] && r=ok || r=bad; check exit3 $r
case "$last" in "ux_pairs: 2 pairs, 2 items without frame (MISSING: 2 9)"*) r=ok ;; *) r=bad ;; esac; check summary $r
[ "$(wc -l <"$tmp/o1.txt")" = 1 ] && r=ok || r=bad; check one_line $r
grep -q '^02	MISSING	' "$tmp/o1/index.tsv" && grep -q '^09	MISSING	' "$tmp/o1/index.tsv" && r=ok || r=bad; check missing_rows $r
grep -q '^01	PAIR	' "$tmp/o1/index.tsv" && [ -s "$tmp/o1/01-before.png" ] && [ -s "$tmp/o1/03-after.png" ] && r=ok || r=bad; check pair_files $r
[ ! -e "$tmp/o1/02-after.png" ] && [ ! -e "$tmp/o1/02-before.png" ] && r=ok || r=bad; check no_half_pair $r
grep -q 'png-b_after-f-chat' "$tmp/o1/03-after.png" && r=ok || r=bad; check right_side $r
# case 2: everything present
export "FR_b_after=f-login f-list f-chat"
bash "$sut" --before "$tmp/b_before" --after "$tmp/b_after" --items 1,2,3 --out "$tmp/o2" --map "$tmp/map" >"$tmp/o2.txt" 2>/dev/null; rc=$?
[ "$rc" = 0 ] && [ "$(tail -1 "$tmp/o2.txt")" = "ux_pairs: 3 pairs, 0 items without frame (MISSING: none); index $tmp/o2/index.tsv" ] && r=ok || r=bad; check all_green $r
# case 3: bad usage
bash "$sut" --before x >/dev/null 2>&1; [ $? = 2 ] && r=ok || r=bad; check usage $r
# case 4: a bare relative bundle name with CDPATH="." must give the plain path, not a doubled one
mkdir -p "$tmp/cw/bare_before" "$tmp/cw/bare_after"
export "FR_bare_before=f-login" "FR_bare_after=f-login"
cat >"$tmp/rec.sh" <<'SH'
#!/usr/bin/env bash
printf '%s' "$WL_BUNDLE" >"$REC_OUT.$(basename "$(printf '%s' "$WL_BUNDLE" | tail -1)")"
exec "$STUB_REAL"
SH
chmod +x "$tmp/rec.sh"
(cd "$tmp/cw" && REC_OUT="$tmp/rec" STUB_REAL="$tmp/stub.sh" UX_PAIRS_SCENARIO="$tmp/rec.sh" CDPATH=. bash "$sut" --before bare_before --after bare_after --items 1 --out "$tmp/o4" --map "$tmp/map" >"$tmp/o4.txt" 2>"$tmp/o4.err"); rc=$?
[ "$rc" = 0 ] && grep -q '^01	PAIR	' "$tmp/o4/index.tsv" && [ "$(cat "$tmp/rec.bare_before")" = "$tmp/cw/bare_before" ] && r=ok || r=bad; check cdpath_bare_name $r
# case 5: a failing scenario keeps its stdout and stderr and says where
cat >"$tmp/fail.sh" <<'SH'
#!/usr/bin/env bash
echo "stub-out-line"; echo "stub-err-line" >&2; exit 7
SH
chmod +x "$tmp/fail.sh"
UX_PAIRS_SCENARIO="$tmp/fail.sh" bash "$sut" --before "$tmp/b_before" --after "$tmp/b_after" --items 1 --out "$tmp/o5" --map "$tmp/map" >"$tmp/o5.txt" 2>"$tmp/o5.err"
grep -q stub-out-line "$tmp/o5/logs/out-before.log" && grep -q stub-err-line "$tmp/o5/logs/err-before.log" && grep -q "kept in $tmp/o5/logs/out-before.log" "$tmp/o5.err" && r=ok || r=bad; check log_kept_on_failure $r
if [ -n "$bad" ]; then echo "TEST: FAIL $(echo $bad | wc -w) of $n:$bad"; exit 1; fi
echo "TEST: OK $n/$n"
