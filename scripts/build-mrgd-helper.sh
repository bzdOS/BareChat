#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_BUILD_MRGD_HELPER
# purpose: Build the vendored matrix-hs binary (mrgd:// git-remote helper)
#   from the pinned source at native/barechat_core/vendor/matrix-hs.
# intent: BareChat ships the helper it was built against; the source is
#   vendored and pin-checked (check_vendor_matrix_hs.py), not fetched.
# input:  $1 = output directory (receives matrix-hs and git-remote-mrgd symlink)
# output: $1/matrix-hs, $1/git-remote-mrgd -> matrix-hs
# sideEffects: runs cargo build in the vendored crate; build artifacts go to
#   CARGO_TARGET_DIR when set, else the vendored crate's target/ (not pinned).
# END_BUILD_MRGD_HELPER
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: build-mrgd-helper.sh <out-dir>}"
python3 "$ROOT/scripts/check_vendor_matrix_hs.py"
cd "$ROOT/native/barechat_core/vendor/matrix-hs"
cargo build --release --locked --features cluster,http-client --bin matrix-hs
BIN="${CARGO_TARGET_DIR:-target}/release/matrix-hs"
[ -x "$BIN" ] || { echo "build-mrgd-helper: missing $BIN" >&2; exit 1; }
mkdir -p "$OUT"
cp -p "$BIN" "$OUT/matrix-hs"
ln -sfn matrix-hs "$OUT/git-remote-mrgd"
echo "build-mrgd-helper: ok $(sha256sum "$OUT/matrix-hs" | cut -d' ' -f1) $OUT/matrix-hs"
