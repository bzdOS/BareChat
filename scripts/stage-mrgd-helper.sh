#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_STAGE_MRGD_HELPER_SCRIPT
# purpose: Put the vendored matrix-hs (mrgd:// git-remote helper) into a built
#   Linux bundle next to the client binary, with the git-remote-mrgd argv[0]
#   dispatch symlink.
# intent: The client ships the helper it was built against (pinned vendor
#   source); git resolves the mrgd:// transport by the helper name next to it.
#   Kept out of tool/linux/build.sh so frozen platform files stay untouched.
# input:  $1 = bundle dir (contains the barechat binary), $2 = repo root (opt)
# output: $bundle/matrix-hs (executable), $bundle/git-remote-mrgd -> matrix-hs
# sideEffects: runs scripts/build-mrgd-helper.sh (cargo build in vendored crate)
# END_STAGE_MRGD_HELPER_SCRIPT
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUNDLE="${1:?usage: stage-mrgd-helper.sh <bundle-dir> [repo-root]}"
ROOT="${2:-$ROOT}"
OUTDIR="${TMPDIR:-/tmp}/mrgd-helper.$$"
rm -rf -- "$OUTDIR"
mkdir -p "$OUTDIR"
bash "$ROOT/scripts/build-mrgd-helper.sh" "$OUTDIR"
cp -p "$OUTDIR/matrix-hs" "$BUNDLE/matrix-hs"
ln -sfn matrix-hs "$BUNDLE/git-remote-mrgd"
rm -rf -- "$OUTDIR"
printf 'staged mrgd helper -> %s/matrix-hs (+git-remote-mrgd symlink)\n' "$BUNDLE"
