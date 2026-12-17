#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_K4
# purpose: K4 hub fixture - local hubd that starts offline and connects mid-run
#   (K4 matrix: local hubd yes -> connect mid-run, server appears mid-run, client
#   offline -> connect). The shared fixture body (common.sh) seeds the same
#   registries and runs the same scenario set as K3; topology differs: the hub
#   starts with no sync marker (offline) and a connect hook (k4_connect) attaches
#   the server form mid-scenario. The connect transition is exercised by the
#   connect_midrun scenario; until then the sync face stays "offline".
# input: see common.sh; K4_KEEP=1 keeps the dir, K4_MUTATE_AFTER_VIEW=1 proves
#   the verdict red when the catalog changes after the client observed it.
# output: artefacts tree-k4.txt and hub-k4.tsv in the fixture dir; the verdict.
# sideEffects: creates and removes its own fresh temp hub directory only.
# END_FIXTURE_K4
set -euo pipefail

HUB_FIXTURE_CONFIG="k4"
# K4 starts offline; the connect hook flips the sync face to synced mid-run.
HUB_FIXTURE_SYNC=""
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# Connect hook: invoked mid-scenario to attach the server form (offline -> synced).
k4_connect() {
  if [ -n "${BARECHAT_HS:-}" ]; then
    export BC_HUB_CONFIG="k4"
    printf 'synced\n' > "${BC_HUB_DIR}/.sync-status" 2>/dev/null || true
    echo "k4 connect: BARECHAT_HS=$BARECHAT_HS"
  else
    echo "k4 connect: BARECHAT_HS unset; no-op"
  fi
}
export -f k4_connect

hub_fixture_main k4