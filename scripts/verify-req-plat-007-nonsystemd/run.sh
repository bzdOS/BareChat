#!/bin/bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Builds and runs the REQ-PLAT-007 non-systemd/OpenRC verification container.
# Run from the repo root:
#   flutter build linux --debug   # if build/linux/x64/debug/bundle doesn't exist yet
#   scripts/verify-req-plat-007-nonsystemd/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."   # repo root

# Allow overriding via env vars so this can point at a build produced in a
# different checkout/worktree (e.g. the main checkout's build/ dir, when this
# worktree itself was never `flutter build linux`'d -- same source commit,
# no rebuild needed) without copying gigabytes of build output into git.
BUNDLE_DIR="${BARECHAT_BUNDLE_DIR:-build/linux/x64/debug/bundle}"
CORE_LIB="${BARECHAT_CORE_LIB:-native/barechat_core/target/debug/libbarechat_core.so}"
STAGE_DIR="$(mktemp -d)"
IMAGE_NAME="barechat-nonsystemd-verify"
CONTAINER_NAME="barechat-nonsystemd-verify-run"

if [ ! -d "$BUNDLE_DIR" ]; then
  echo "Missing $BUNDLE_DIR -- run 'flutter build linux --debug' first." >&2
  exit 1
fi
if [ ! -f "$CORE_LIB" ]; then
  echo "Missing $CORE_LIB -- build the Rust core first (scripts/build_rust.sh)." >&2
  exit 1
fi

echo "Staging build context in $STAGE_DIR ..."
cp -r "scripts/verify-req-plat-007-nonsystemd/Dockerfile" "$STAGE_DIR/Dockerfile"
cp -r "scripts/verify-req-plat-007-nonsystemd/entrypoint.sh" "$STAGE_DIR/entrypoint.sh"
cp -r "$BUNDLE_DIR" "$STAGE_DIR/bundle"
cp "$CORE_LIB" "$STAGE_DIR/libbarechat_core.so"

echo "Building image $IMAGE_NAME ..."
docker build -t "$IMAGE_NAME" "$STAGE_DIR"

echo "Running container $CONTAINER_NAME ..."
docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
# --cap-add SYS_PTRACE not needed; --privileged not needed. Xvfb + dbus in a
# plain unprivileged container is sufficient and matches how this app's
# actual Linux target runs (no systemd/PID-1 involvement either way).
set +e
docker run --name "$CONTAINER_NAME" --rm "$IMAGE_NAME"
status=$?
set -e

echo "Container exit status: $status"
rm -rf "$STAGE_DIR"
exit "$status"
