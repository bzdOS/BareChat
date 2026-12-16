#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_K1
# purpose: K1 hub fixture - the local hubd that the bridge publishes, in a
#   fresh temp directory (K1 matrix: local hubd, server/bridge, client logged
#   in; the write scenarios apply and the sync face is "synced"). The shared
#   fixture body (common.sh) seeds the same registries and runs the same
#   scenario set as K3; only the topology declaration differs - the hub
#   carries the sync marker the bridge's presence means, and the verdict
#   checks it against the K1 line of the matrix.
# input: see common.sh; K1_KEEP=1 keeps the dir, K1_MUTATE_AFTER_VIEW=1 proves
#   the verdict red when the catalog changes after the view.
# output: tree-k1.txt and hub-k1.tsv in the fixture dir; the verdict and the
#   matrix check (sync must be "synced", the K2-only N/A lines do not apply).
# sideEffects: creates and removes its own fresh temp hub directory only.
# END_FIXTURE_K1
set -euo pipefail

HUB_FIXTURE_SYNC=synced
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
hub_fixture_main k1
