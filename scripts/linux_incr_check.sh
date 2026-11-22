#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Acceptance for the incremental Linux build: three builds in a row in ONE
# persistent build tree, a stage-duration table, and a build-id check on each.
#
#   (a) first build of the commit under test
#   (b) the same commit again, inputs unchanged
#   (c) after a one-file Dart change (a probe commit in the build tree, rolled
#       back afterwards)
#
# The build tree (BUILD_TREE, default /var/tmp/lead-linux/incr-build) is a
# detached git worktree of this repository that lives OUTSIDE any task worktree:
# it carries .dart_tool/, build/ and the CMake cache from one run to the next,
# and is moved between commits with `git checkout --detach`, which rewrites only
# the files that differ. Nothing in it is ever cleaned or removed by this script.
#
# After (c) the script proves the check can fail: the build-id check is run on
# (c)'s package against (a)'s stamp, and on a copy of its libapp.so whose stamp
# was overwritten. Both must be RED; the script fails if either comes up green.
#
# Run it inside the build slot, in the foreground:
#   scripts/slot_run.sh --as <role> --note <what> --wait <min> -- scripts/linux_incr_check.sh
# Needs PATH with flutter and cargo, PUB_CACHE, and BARECHAT_CORE_STORE.
set -euo pipefail

SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_TREE="${BUILD_TREE:-/var/tmp/lead-linux/incr-build}"
OUT="${OUT:-$BUILD_TREE/../incr-check-out}"
SHA="${CHECK_SHA:-$(git -C "$SRC" rev-parse HEAD)}"
PROBE_FILE="${PROBE_FILE:-lib/config/build_info.dart}"
: "${PUB_CACHE:?PUB_CACHE must be set}"

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
rm -f "$OUT"/stages-*.log "$OUT"/*.deb

if [ ! -e "$BUILD_TREE/.git" ]; then
  git -C "$SRC" worktree add --detach "$BUILD_TREE" "$SHA"
fi
touch "$BUILD_TREE/.barechat-build-tree"
cd "$BUILD_TREE"
base_sha="$SHA"
git checkout --quiet --detach "$base_sha"

gen_l10n() {
  # Only when the generated files are missing or older than an .arb: running it
  # unconditionally rewrites them and hands the build new mtimes for nothing.
  if [ ! -f lib/l10n/l10n.dart ] || [ -n "$(find lib/l10n -name '*.arb' -newer lib/l10n/l10n.dart -print -quit)" ]; then
    flutter gen-l10n
  fi
}

run_build() { # label
  local label="$1"
  gen_l10n
  BARECHAT_STAGE_LOG="$OUT/stages-$label.log" BARECHAT_DEB_OUT="$OUT/barechat-$label.deb" \
    bash tool/linux/build.sh build
  echo "$(bash tool/linux/build.sh stamp)" > "$OUT/stamp-$label"
}

run_build a
run_build b

# (c): a probe commit touching one Dart file, undone below.
printf '\n// incremental-build probe\n' >> "$PROBE_FILE"
git -c user.name=probe -c user.email=probe@invalid commit --quiet -am "probe: touch one dart file"
trap 'git -C "$BUILD_TREE" checkout --quiet --detach "'"$base_sha"'"' EXIT
run_build c
git checkout --quiet --detach "$base_sha"
trap - EXIT

echo
echo "stage durations, seconds (started_at in each stages-*.log)"
printf '%-20s %8s %8s %8s\n' stage a b c
for st in core flutter_build_linux bundle_finish deb; do
  row=""
  for l in a b c; do
    v="$(awk -F'\t' -v s="$st" '$1==s {print $3}' "$OUT/stages-$l.log" | tail -1)"
    row="$row $(printf '%8s' "${v:--}")"
  done
  printf '%-20s%s\n' "$st" "$row"
done

tot() { awk -F'\t' '{t+=$3} END{printf "%.1f", t}' "$OUT/stages-$1.log"; }
ta="$(tot a)"; tb="$(tot b)"; tc="$(tot c)"
echo "TOTAL a=${ta}s b=${tb}s c=${tc}s"

# Falsification: the check must go red on a stale or wrong package.
stamp_a="$(cat "$OUT/stamp-a")"
rm -rf "$OUT/deb-c"; mkdir -p "$OUT/deb-c"
dpkg-deb -x "$OUT/barechat-c.deb" "$OUT/deb-c"
libapp="$OUT/deb-c/usr/lib/barechat/lib/libapp.so"
red=0
if bash tool/linux/build.sh check-build-id "$libapp" "$stamp_a"; then
  echo "FAIL: build-id check stayed green for a package of another commit (stale-result case)"; red=1
fi
sc="$(cat "$OUT/stamp-c")"
short="${sc%%[+@]*}"
cp "$libapp" "$OUT/libapp-tampered.so"
sed -i "s/$short/000000000000/g" "$OUT/libapp-tampered.so"
if bash tool/linux/build.sh check-build-id "$OUT/libapp-tampered.so" "$sc"; then
  echo "FAIL: build-id check stayed green for a libapp.so with an overwritten stamp"; red=1
fi
bash tool/linux/build.sh check-build-id "$libapp" "$sc"
[ "$red" -eq 0 ] || exit 1
echo "RESULT a=${ta}s b=${tb}s c=${tc}s; build-id green on a/b/c, red on stale and tampered"
if awk -v a="$ta" -v b="$tb" 'BEGIN{exit !(b < a)}'; then :; else
  echo "FAIL: build b (unchanged inputs) was not faster than build a"; exit 1
fi
