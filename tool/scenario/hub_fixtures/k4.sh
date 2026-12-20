#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_K4
# purpose: K4 hub fixture - local hubd that starts offline and connects mid-run
#   (K4 matrix: local hubd yes -> connect mid-run, server appears mid-run, client
#   offline -> connect). The shared fixture body (common.sh) seeds the same
#   registries and runs the same scenario set as K3; topology differs: the hub
#   starts with no sync marker (offline) and a connect hook (connect_server.sh,
#   named in HUB_CONNECT_CMD) attaches the server form mid-scenario. The connect
#   transition is exercised by the connect_midrun scenario; until then the sync
#   face stays "offline".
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

# Connect hook: the runner runs HUB_CONNECT_CMD at the scenario's connect step;
# the script flips the sync face (offline -> synced). The runner knows no K by name.
export HUB_CONNECT_CMD="bash $(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/connect_server.sh"

hub_fixture_main k4