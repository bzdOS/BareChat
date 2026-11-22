#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_CHECK_CORE_READY
# purpose: Tell whether the shared core store already holds a verified core
#   for every platform target of a git revision.
# intent: The source id is computed by native/core_source_id.cmake over the
#   archived sources of the revision (no checkout, no build dir), then each
#   target dir <store>/core/<target>/<id>/ must hold MANIFEST and the library
#   whose sha256 equals the MANIFEST sha256= line. Read-only on the store.
# input: <git-rev>; env BARECHAT_CORE_STORE (default <repo>/../barechat-core/store, as build-core.sh).
# output: rc 0 and one `OK <id>` line, or rc 1 with one line per missing
#   target and the build-core.sh commands to build them; rc 2 on usage error.
# sideEffects: none besides a temp dir with the archived sources, removed on exit.
# END_CHECK_CORE_READY
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STORE="${BARECHAT_CORE_STORE:-$ROOT/../barechat-core/store}"
TARGETS="x86_64-unknown-linux-gnu x86_64-pc-windows-gnu aarch64-linux-android armv7-linux-androideabi x86_64-linux-android"

REV="${1:-}"
[ -n "$REV" ] && [ $# -eq 1 ] || { echo "usage: check-core-ready.sh <git-rev>" >&2; exit 2; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git -C "$ROOT" archive "$REV" native/barechat_core native/ffi-core native/vendor native/core_source_id.cmake \
  | tar -x -C "$TMP" || { echo "check-core-ready: cannot archive $REV" >&2; exit 2; }
ID="$(cmake -DROOT="$TMP" -P "$TMP/native/core_source_id.cmake" \
  | sed -n 's/^core-source-id \([0-9a-f]\{64\}\)$/\1/p')"
[ -n "$ID" ] || { echo "check-core-ready: no source id for $REV" >&2; exit 2; }

BAD=()
for t in $TARGETS; do
  case "$t" in
    *-windows-*|*-pc-windows-*) LIB=barechat_core.dll;;
    *) LIB=libbarechat_core.so;;
  esac
  D="$STORE/core/$t/$ID"
  if [ ! -f "$D/MANIFEST" ]; then
    BAD+=("$t"); echo "missing $t: MANIFEST ($D)"; continue
  fi
  if [ ! -f "$D/$LIB" ]; then
    BAD+=("$t"); echo "missing $t: $LIB ($D)"; continue
  fi
  WANT="$(sed -n 's/^sha256=//p' "$D/MANIFEST" | head -n1)"
  HAVE="$(sha256sum "$D/$LIB" | cut -d' ' -f1)"
  if [ "$WANT" != "$HAVE" ]; then
    BAD+=("$t"); echo "missing $t: sha256 mismatch (MANIFEST ${WANT:-none}, library $HAVE)"; continue
  fi
  MID="$(sed -n 's/^source_id=//p' "$D/MANIFEST" | head -n1)"
  if [ "$MID" != "$ID" ]; then
    BAD+=("$t"); echo "missing $t: MANIFEST source_id ${MID:-none} is not $ID"; continue
  fi
done

if [ ${#BAD[@]} -eq 0 ]; then
  echo "OK $ID"
  exit 0
fi
echo "build with (on the tree of $REV, id $ID):"
for t in "${BAD[@]}"; do echo "  scripts/build-core.sh $t"; done
exit 1
