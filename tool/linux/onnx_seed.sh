#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_ONNX_SEED
# purpose: Put the ONNX Runtime archive from a pinned local cache into the plugin's build
#   directory, so flutter_onnxruntime's CMake finds the extracted tree and never downloads.
# intent: The plugin's linux/CMakeLists.txt downloads onnxruntime-linux-<arch>-<ver>.tgz from the
#   network unless <build>/plugins/flutter_onnxruntime/onnxruntime/onnxruntime-linux-<arch>-<ver>/
#   include/onnxruntime_cxx_api.h already exists. This script verifies the archive against a
#   sha256 and extracts it to exactly that place. A missing archive, a missing sha256 or a sha256
#   mismatch is a hard failure (exit 1, message on stderr); there is no network fallback.
# context: Usage: onnx_seed.sh <plugin-onnxruntime-dir>. Env (both required): BARECHAT_ONNX_ARCHIVE
#   (path of the .tgz, its basename names the tree inside), BARECHAT_ONNX_SHA256 (64 hex digits).
#   Called by build.sh before `flutter build linux`; tested by test_onnx_seed.sh.
# END_ONNX_SEED
set -euo pipefail
die() { printf 'onnx_seed: %s\n' "$*" >&2; exit 1; }
dest="${1:-}"; [ -n "$dest" ] || die "usage: onnx_seed.sh <plugin-onnxruntime-dir>"
archive="${BARECHAT_ONNX_ARCHIVE:-}"; want="${BARECHAT_ONNX_SHA256:-}"
[ -n "$archive" ] || die "BARECHAT_ONNX_ARCHIVE is not set (path of the pinned onnxruntime .tgz); not downloading"
[[ "$want" =~ ^[0-9a-f]{64}$ ]] || die "BARECHAT_ONNX_SHA256 is not set to 64 lowercase hex digits; not downloading"
[ -f "$archive" ] || die "archive $archive does not exist; not downloading"
got="$(sha256sum "$archive" | cut -d' ' -f1)"
[ "$got" = "$want" ] || die "sha256 of $archive is $got, expected $want; not using it"
tree="$(basename "$archive" .tgz)"
if [ -f "$dest/$tree/include/onnxruntime_cxx_api.h" ]; then
  printf 'onnx_seed: %s already extracted\n' "$dest/$tree"
  exit 0
fi
mkdir -p "$dest"
tar -C "$dest" -xzf "$archive" || die "extracting $archive failed"
[ -f "$dest/$tree/include/onnxruntime_cxx_api.h" ] || die "$archive does not contain $tree/include/onnxruntime_cxx_api.h"
printf 'onnx_seed: extracted %s (sha256 verified)\n' "$dest/$tree"
