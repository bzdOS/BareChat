#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_UX_PAIRS
# purpose: Before/after frame pairs for UX items: run the live scenario on two revisions and lay
#   the frames out as NN-before.png / NN-after.png with an index.tsv.
# intent: The scenario is not changed or reimplemented: wl_scenario.sh with WL_GATES=1 (which
#   sources wl_gates.sh) is run once per side and its frames are picked by the item map. An item
#   with no frame on a side is an explicit MISSING row, never skipped; the last output line
#   says how many pairs and how many items have no frame, and the exit code is 3 if any.
# context: Usage: ux_pairs.sh --before <rev|bundle-dir> --after <rev|bundle-dir> --items 1,2,..
#   --out <dir> [--map <file>]. A value that is an existing directory is taken as a built bundle;
#   anything else is a git revision built with tool/linux/build.sh build. Scenario env
#   (WL_HS_DIR, WL_HS_URL, WL_ACCOUNTS, WL_SERVER_NAME, STAND_WL_PARENT, STAND_WL_CONF, ...) is
#   inherited, see wl_scenario.sh. Hooks for tests: UX_PAIRS_SCENARIO (command run instead of
#   wl_scenario.sh), UX_PAIRS_BUILD (command run as `cmd <srcdir> <bundledir>`).
#   Output: index.tsv columns item, status, before, after, frame, screen, note.
# END_UX_PAIRS
set -uo pipefail
# a CDPATH makes `cd name` search elsewhere and print the path; every cd here means the plain directory
unset CDPATH
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
before=""; after=""; items=""; out=""; map="$here/ux_pairs.map"
while [ $# -gt 0 ]; do
  case "$1" in
    --before) before="${2:-}"; shift 2 || break ;;
    --after) after="${2:-}"; shift 2 || break ;;
    --items) items="${2:-}"; shift 2 || break ;;
    --out) out="${2:-}"; shift 2 || break ;;
    --map) map="${2:-}"; shift 2 || break ;;
    *) echo "ux_pairs: unknown argument $1" >&2; exit 2 ;;
  esac
done
{ [ -n "$before" ] && [ -n "$after" ] && [ -n "$items" ] && [ -n "$out" ]; } ||
  { echo "usage: ux_pairs.sh --before <rev|dir> --after <rev|dir> --items 1,2,.. --out <dir> [--map <file>]" >&2; exit 2; }
case "$items" in *[!0-9,]*|,*|*,,*|*,) echo "ux_pairs: --items is a comma list of numbers" >&2; exit 2 ;; esac
[ -r "$map" ] || { echo "ux_pairs: map $map not readable" >&2; exit 2; }
mkdir -p "$out"; out="$(cd "$out" && pwd)"
work="$(mktemp -d "$out/.work.XXXXXX")"
trees=""
cleanup() {
  local t
  for t in $trees; do git -C "$repo" worktree remove --force "$t" >/dev/null 2>&1; done
  rm -rf "$work"
}
trap cleanup EXIT

# purpose: Bundle directory for a revision or an existing directory. input: $1 value, $2 tag.
# output: the bundle path on stdout; rc 1 and a line on stderr when the build fails.
get_bundle() {
  local v="$1" tag="$2" src bd
  if [ -d "$v" ]; then (cd -- "$v" && pwd); return 0; fi
  src="$work/src-$tag"; bd="$work/bundle-$tag"
  git -C "$repo" worktree add --detach "$src" "$v" >&2 || { echo "ux_pairs: revision $v not found" >&2; return 1; }
  trees="$trees $src"
  if [ -n "${UX_PAIRS_BUILD:-}" ]; then "$UX_PAIRS_BUILD" "$src" "$bd" >&2 || return 1
  else (cd "$src" && tool/linux/build.sh build "$bd") >&2 || { echo "ux_pairs: build of $v failed" >&2; return 1; }; fi
  echo "$bd"
}
# purpose: Run the scenario on a bundle. input: $1 bundle, $2 tag. output: the frames dir on stdout,
#   empty when the run left no result line.
run_side() {
  local b="$1" tag="$2" res tbl rc
  mkdir -p "$work/run-$tag"
  WL_GATES=1 WL_BUNDLE="$b" WL_OUT="$work/run-$tag" ${UX_PAIRS_SCENARIO:-"$here/wl_scenario.sh"} 2>"$work/err-$tag.log" >"$work/out-$tag.log"; rc=$?
  res="$(grep '^SCENARIO:' "$work/out-$tag.log" | tail -1)"
  if [ "$rc" -ne 0 ]; then
    mkdir -p "$out/logs"; cp "$work/out-$tag.log" "$out/logs/out-$tag.log"; cp "$work/err-$tag.log" "$out/logs/err-$tag.log"
    echo "ux_pairs: $tag: scenario exited $rc; stdout and stderr kept in $out/logs/out-$tag.log and $out/logs/err-$tag.log" >&2
  fi
  echo "ux_pairs: $tag: ${res:-no SCENARIO line}" >&2
  tbl="$(printf '%s' "$res" | grep -Eo 'table=[^ ]+' | head -1)"; tbl="${tbl#table=}"
  [ -n "$tbl" ] && [ -d "$(dirname "$tbl")" ] && dirname "$tbl"
}

if [ "$before" = "$after" ]; then
  b1="$(get_bundle "$before" x)" || exit 1; b2="$b1"
else
  b1="$(get_bundle "$before" before)" || exit 1
  b2="$(get_bundle "$after" after)" || exit 1
fi
d1="$(run_side "$b1" before)"; d2="$(run_side "$b2" after)"
# frames are copied out of the work dir before it is removed
printf 'item\tstatus\tbefore\tafter\tframe\tscreen\tnote\n' >"$out/index.tsv"
pairs=0; miss=0; missing_items=""
IFS=, read -r -a list <<<"$items"
for it in "${list[@]}"; do
  n=$((10#$it)); nn="$(printf %02d "$n")"
  line="$(awk -F'\t' -v n="$n" '!/^#/ && $1+0==n && $1 ~ /^[0-9]+$/ {print; exit}' "$map")"
  fr="$(printf '%s' "$line" | cut -f2)"; scr="$(printf '%s' "$line" | cut -f3)"
  note=""; fb=""; fa=""
  if [ -z "$fr" ]; then note="no frame for this item in the scenario map"
  else
    [ -n "$d1" ] && [ -s "$d1/$fr.png" ] && { cp "$d1/$fr.png" "$out/$nn-before.png"; fb="$nn-before.png"; } || note="before: no frame $fr"
    [ -n "$d2" ] && [ -s "$d2/$fr.png" ] && { cp "$d2/$fr.png" "$out/$nn-after.png"; fa="$nn-after.png"; } || note="${note:+$note; }after: no frame $fr"
  fi
  if [ -n "$fb" ] && [ -n "$fa" ]; then pairs=$((pairs + 1)); printf '%s\tPAIR\t%s\t%s\t%s\t%s\t\n' "$nn" "$fb" "$fa" "$fr" "$scr" >>"$out/index.tsv"
  else
    miss=$((miss + 1)); missing_items="$missing_items $n"
    printf '%s\tMISSING\t%s\t%s\t%s\t%s\t%s\n' "$nn" "${fb:--}" "${fa:--}" "${fr:--}" "${scr:--}" "$note" >>"$out/index.tsv"
    [ -n "$fb" ] && rm -f "$out/$nn-before.png"; [ -n "$fa" ] && rm -f "$out/$nn-after.png"
  fi
done
printf 'ux_pairs: %d pairs, %d items without frame (MISSING:%s); index %s/index.tsv\n' "$pairs" "$miss" "${missing_items:- none}" "$out"
[ "$miss" -eq 0 ] || exit 3
exit 0
