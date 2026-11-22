#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_ARCHIVE_SEED
# purpose: Put a pinned, sha256-verified prebuilt archive where a plugin's CMake looks for it, so
#   configure finds it and never downloads. Table-driven; one row per archive.
# intent: flutter_webrtc's third_party/CMakeLists.txt downloads libwebrtc-linux-x64-release.zip
#   unless <plugin>/third_party/downloads/<that name> already exists, and then extracts it itself.
#   This script copies the verified zip to exactly that place. A missing archive, an unset or
#   malformed sha256, or a mismatch is a hard failure (exit 1, message on stderr); no network.
#   (ONNX Runtime has its own extracting seeder, onnx_seed.sh.)
# context: Usage: archive_seed.sh <name> <repo-root>. Names: see TABLE. Each row:
#   name|env var holding the archive path|env var holding its sha256|file name in the target|
#   target dir relative to the repo root. Called by build.sh before `flutter build linux`;
#   tested by test_archive_seed.sh.
# END_ARCHIVE_SEED
set -euo pipefail
die() { printf 'archive_seed: %s\n' "$*" >&2; exit 1; }
TABLE='webrtc|BARECHAT_WEBRTC_ARCHIVE|BARECHAT_WEBRTC_SHA256|libwebrtc-linux-x64-release.zip|third_party/flutter_webrtc/third_party/downloads'
name="${1:-}"; root="${2:-}"
[ -n "$name" ] && [ -n "$root" ] || die "usage: archive_seed.sh <name> <repo-root>"
row="$(printf '%s\n' "$TABLE" | awk -F'|' -v n="$name" '$1==n')"
[ -n "$row" ] || die "no table row named $name"
IFS='|' read -r _ envarch envsha fname tdir <<<"$row"
archive="${!envarch:-}"; want="${!envsha:-}"
[ -n "$archive" ] || die "$envarch is not set (path of the pinned archive); not downloading"
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || die "$envsha is not set to 64 lowercase hex digits; not downloading"
[ -f "$archive" ] || die "archive $archive does not exist; not downloading"
got="$(sha256sum "$archive" | cut -d' ' -f1)"
[ "$got" = "$want" ] || die "sha256 of $archive is $got, expected $want; not using it"
dest="$root/$tdir/$fname"
if [ -f "$dest" ] && [ "$(sha256sum "$dest" | cut -d' ' -f1)" = "$want" ]; then
  printf 'archive_seed: %s already in place\n' "$dest"; exit 0
fi
mkdir -p "$root/$tdir"
cp -- "$archive" "$dest" || die "copying $archive to $dest failed"
printf 'archive_seed: %s seeded (sha256 verified)\n' "$dest"
