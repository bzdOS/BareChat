#!/bin/bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Builds and runs the REQ-PLAT-007 keyring-corruption fault-injection
# container. Run from the repo root:
#   scripts/verify-req-plat-007-keyring-corruption/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."   # repo root

IMAGE_NAME="barechat-keyringtest-base"
CONTAINER_NAME="barechat-keyringtest-run"

echo "Building image $IMAGE_NAME ..."
docker build -t "$IMAGE_NAME" scripts/verify-req-plat-007-keyring-corruption

echo "Running container $CONTAINER_NAME ..."
docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
set +e
docker run --name "$CONTAINER_NAME" --rm "$IMAGE_NAME"
status=$?
set -e

echo "Container exit status: $status"
docker rm -f "$CONTAINER_NAME" >/dev/null 2>&1 || true
exit "$status"
