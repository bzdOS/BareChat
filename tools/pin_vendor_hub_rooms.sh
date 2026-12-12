#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_PIN_VENDOR_HUB_ROOMS
# purpose: Regenerate native/vendor/hub-rooms-0.1.0.sha256 from an upstream
#   hub-rooms checkout, so the pin is measured from the source and not typed.
# input: UPSTREAM -- path to the upstream repository checkout (required);
#   CRATE_PATH -- the crate inside it (default crates/hub-rooms).
# output: the pin file on stdout, comments included; nothing is written.
# sideEffects: none (reads the upstream tree only).
# rationale: a pin edited by hand is a claim; one generated from the tree it
#   pins is a measurement. Writing is left to the caller deliberately, so an
#   accidental run cannot overwrite the pin.
# END_PIN_VENDOR_HUB_ROOMS
set -euo pipefail

: "${UPSTREAM:?set UPSTREAM to the upstream repository checkout}"
CRATE_PATH="${CRATE_PATH:-crates/hub-rooms}"
SOURCE="$UPSTREAM/$CRATE_PATH"

[ -d "$SOURCE" ] || { echo "pin_vendor_hub_rooms: no $SOURCE" >&2; exit 2; }
VERSION="$(sed -n 's/^version = "\(.*\)"$/\1/p' "$SOURCE/Cargo.toml" | head -1)"
NAME="$(sed -n 's/^name = "\(.*\)"$/\1/p' "$SOURCE/Cargo.toml" | head -1)"
# -c safe.directory, not a written git config: the upstream checkout may belong
# to another user, and this reads its tree id without changing anything there.
TREE="$(git -c safe.directory="$UPSTREAM" -C "$UPSTREAM" rev-parse "HEAD:$CRATE_PATH")"

cat <<EOF
# Pin of the vendored $NAME $VERSION source against the crate it was copied
# from. Checked by scripts/check_vendor_hub_rooms.py on every commit that
# touches native/vendor/$NAME-$VERSION/ or this file.
#
# The crate is owned by the replication server repository, and this client
# must recognise hub rooms with the SAME code rather than a second copy of
# the rules. The pin is what makes "the same code" checkable: the vendor copy
# is only accepted while it is byte-identical to the upstream crate at the
# version below. A change upstream is a conscious version bump here, not a
# silent drift.
#
# Fields:
#   crate   <name> <version>
#   source  <repository-relative path of the upstream crate>
#   tree    <git tree id of that path at the pinned upstream commit>
#   file    <sha256>  <path relative to the vendor directory>
#
# Lines are \`key value\` pairs, one per line; \`file\` lines are sorted by path.
# Regenerate every field with tools/pin_vendor_hub_rooms.sh after an upstream
# change (it prints the file with UPSTREAM set to the clone to read from).
crate $NAME $VERSION
source $CRATE_PATH
tree $TREE
EOF
(cd "$SOURCE" && find . -type f | sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r f; do
  printf 'file %s  %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$f"
done)
