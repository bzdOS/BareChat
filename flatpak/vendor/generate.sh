#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Regenerates every file in this directory (flatpak/vendor/) from the
# project's own committed pubspec.lock, plus a freshly resolved
# native/barechat_core/Cargo.lock. Run this manually -- with real network
# access -- whenever pubspec.lock changes or native/barechat_core's
# Cargo.toml dependencies change, then commit the regenerated files here
# together with that lockfile change. It is NOT run as part of any offline
# Flatpak build: the whole point of these files is that flatpak-builder
# never needs to run this script or touch the network to build BareChat.
#
# Requires (all fetched over the network, this script's only online step):
#   - flatpak-cargo-generator.py from flatpak-builder-tools:
#       https://github.com/flatpak/flatpak-builder-tools (cargo/ subdir)
#     Either `git clone` it and set FLATPAK_CARGO_GENERATOR to its path, or
#     let this script clone a throwaway copy itself.
#   - Python 3.9+ with aiohttp, PyYAML, tomlkit (`pip install aiohttp PyYAML
#     tomlkit`) for that generator; PyYAML alone for this script's own
#     pubspec_to_flatpak_sources.py.
#   - cargo/rustc, to resolve native/barechat_core/Cargo.lock.
#
# Usage:
#   flatpak/vendor/generate.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"
CORE_DIR="${REPO_ROOT}/native/barechat_core"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

echo "== 1/3: resolving native/barechat_core/Cargo.lock =="
(cd "${CORE_DIR}" && cargo generate-lockfile)
cp "${CORE_DIR}/Cargo.lock" "${SCRIPT_DIR}/barechat_core-Cargo.lock"

echo "== 2/3: generating cargo-sources.json =="
if [ -n "${FLATPAK_CARGO_GENERATOR:-}" ]; then
  GENERATOR="${FLATPAK_CARGO_GENERATOR}"
else
  git clone --depth 1 https://github.com/flatpak/flatpak-builder-tools.git "${WORK_DIR}/flatpak-builder-tools"
  GENERATOR="${WORK_DIR}/flatpak-builder-tools/cargo/flatpak-cargo-generator.py"
fi
python3 "${GENERATOR}" "${SCRIPT_DIR}/barechat_core-Cargo.lock" -o "${SCRIPT_DIR}/cargo-sources.json"

echo "== 3/3: generating pubspec-sources.json =="
python3 "${SCRIPT_DIR}/pubspec_to_flatpak_sources.py" \
  "${REPO_ROOT}/pubspec.lock" \
  -o "${SCRIPT_DIR}/pubspec-sources.json"

echo "Done. Review the diff, then commit flatpak/vendor/*.json and"
echo "flatpak/vendor/barechat_core-Cargo.lock together."
