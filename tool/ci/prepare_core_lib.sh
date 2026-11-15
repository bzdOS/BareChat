#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Guarantee that the native core library exists before `flutter test` runs,
# and that it is the one built from THESE sources.
#
# Why this exists: the Dart test suite loads libbarechat_core.so from
# native/barechat_core/target/debug. Without it the suite does not fail with
# "missing library" — it fails one test at a time, far from the cause, which
# reads like a test bug rather than a missing artefact. Providing the library
# first turns that into one loud, obvious precondition. A library that does not
# match the sources is refused too, not reused.
#
# What this does NOT do: it never modifies the working tree beyond the build
# output directory, and the library it produces is a build artefact — it is not
# committed and must not be.
#
# Usage:
#   bash tool/ci/prepare_core_lib.sh        # core from the shared store (default;
#                                           # BARECHAT_CORE_STORE overrides the store)
#   BARECHAT_CORE_BUILD_FROM_SOURCE=1 bash tool/ci/prepare_core_lib.sh   # cargo build
#
# Exit codes:
#   0  the library is present and matches the sources (store mode) / was built
#   1  no matching core in the store, or the build failed, with the reason on stderr

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CRATE_DIR="$REPO_ROOT/native/barechat_core"
LIB_DIR="$CRATE_DIR/target/debug"
LIB="$LIB_DIR/libbarechat_core.so"
RUST_TARGET=x86_64-unknown-linux-gnu

say() { printf '%s\n' "$*"; }

if [ "${BARECHAT_CORE_BUILD_FROM_SOURCE:-}" = 1 ]; then
    # Opt-in (GitHub CI sets it: it has no shared store). Always runs cargo, whose
    # own incremental build decides what to recompile; an existing library is
    # never taken as is, because nothing would tie it to the current sources.
    export PATH="${HOME}/.cargo/bin:${PATH}"
    if ! command -v cargo > /dev/null 2>&1; then
        say "ERROR: cargo not found on PATH (BARECHAT_CORE_BUILD_FROM_SOURCE=1)." >&2
        exit 1
    fi
    # A symlink left by the store mode must not be written through by cargo.
    if [ -L "$LIB" ]; then rm -f "$LIB"; fi
    say "building the native core library from source..."
    if ! (cd "$CRATE_DIR" && cargo build); then
        say "ERROR: cargo build failed in ${CRATE_DIR#"$REPO_ROOT"/}" >&2
        exit 1
    fi
    if [ ! -f "$LIB" ]; then
        say "ERROR: the build reported success but ${LIB#"$REPO_ROOT"/} is absent." >&2
        say "That means the crate-type in Cargo.toml is no longer a cdylib." >&2
        exit 1
    fi
    say "core library ready: ${LIB#"$REPO_ROOT"/} ($(stat -c%s "$LIB") bytes)"
    say "now run: flutter test"
    exit 0
fi

# Default: the library scripts/build-core.sh already built into the shared store,
# checked against the current sources by native/core_prebuilt.cmake (the one
# place that does it; a mismatch stops here and names the build-core.sh command).
# The Dart loader (RustSdkBackend._tryLoadLibrary) has no environment override,
# so the library must sit at native/barechat_core/target/debug/ -- as ONE symlink
# to the store file, not a 100+ MB copy, and no cargo target tree.
STORE="${BARECHAT_CORE_STORE:-$REPO_ROOT/../barechat-core/store}"
if ! command -v cmake > /dev/null 2>&1; then
    say "ERROR: cmake not found on PATH (needed to check the prebuilt core)." >&2
    exit 1
fi
if ! cmake -DROOT="$REPO_ROOT" -DSTORE="$STORE" -DTARGET="$RUST_TARGET" -DDEST="$LIB_DIR" -DLINK=1 \
        -P "$REPO_ROOT/native/core_prebuilt.cmake"; then
    say "ERROR: no usable prebuilt core in $STORE; build it with scripts/build-core.sh $RUST_TARGET," >&2
    say "or set BARECHAT_CORE_BUILD_FROM_SOURCE=1 to compile it here." >&2
    exit 1
fi
say "now run: flutter test"
