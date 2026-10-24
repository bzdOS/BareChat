#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Guarantee that the native core library exists before `flutter test` runs.
#
# Why this exists: the Dart test suite loads libbarechat_core.so through
# cargokit. On a machine where the crate has never been built, the suite does
# not fail with "missing library" — it fails one test at a time, far from the
# cause, which reads like a test bug rather than a missing artefact. Building
# the library first turns that into one loud, obvious precondition.
#
# What this does NOT do: it never modifies the working tree beyond the build
# output directory, and the library it produces is a build artefact — it is not
# committed and must not be.
#
# Usage:
#   bash tool/ci/prepare_core_lib.sh            # build if missing, else reuse
#   FORCE_REBUILD=1 bash tool/ci/prepare_core_lib.sh
#
# Exit codes:
#   0  the library is present and loadable
#   1  the build failed, or cargo is unavailable, with the reason on stderr

set -euo pipefail

# Ensure cargo/rustup are discoverable on nodes where they live outside the
# default PATH.
export PATH="${HOME}/.cargo/bin:${PATH}"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CRATE_DIR="$REPO_ROOT/native/barechat_core"
LIB="$CRATE_DIR/target/debug/libbarechat_core.so"

say() { printf '%s\n' "$*"; }

if [ -f "$LIB" ] && [ -z "${FORCE_REBUILD:-}" ]; then
    size=$(stat -c%s "$LIB" 2>/dev/null || echo 0)
    say "core library already present: ${LIB#"$REPO_ROOT"/} (${size} bytes)"
    say "set FORCE_REBUILD=1 to rebuild it anyway"
    exit 0
fi

if ! command -v cargo > /dev/null 2>&1; then
    CACHE_LIB="${BARECHAT_CORE_CACHE:-}"
    if [ -n "$CACHE_LIB" ] && [ -f "$CACHE_LIB" ]; then
        mkdir -p "$(dirname "$LIB")"
        cp "$CACHE_LIB" "$LIB"
        say "copied core library from BARECHAT_CORE_CACHE"
        say "now run: flutter test"
        exit 0
    fi
    say "ERROR: cargo not found on PATH." >&2
    say "The native crate is built by cargo; without it the Dart suite cannot" >&2
    say "load the core library at all. Install rustup/cargo, or set" >&2
    say "BARECHAT_CORE_CACHE to a pre-built libbarechat_core.so and run again." >&2
    exit 1
fi

say "building the native core library (this is the slow part, once)..."
if ! (cd "$CRATE_DIR" && cargo build); then
    say "ERROR: cargo build failed in ${CRATE_DIR#"$REPO_ROOT"/}" >&2
    exit 1
fi

if [ ! -f "$LIB" ]; then
    say "ERROR: the build reported success but ${LIB#"$REPO_ROOT"/} is absent." >&2
    say "That means the crate-type in Cargo.toml is no longer a cdylib." >&2
    exit 1
fi

size=$(stat -c%s "$LIB")
say "core library ready: ${LIB#"$REPO_ROOT"/} (${size} bytes)"
say "now run: flutter test"