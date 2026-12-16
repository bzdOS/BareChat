#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_K3
# purpose: K3 hub fixture - an isolated, offline local hub in a fresh temp
#   directory (K3: local hubd, no Matrix server, no hs/token). The shared
#   fixture body (common.sh) seeds the hub's own registries through the hub CLI
#   (a project card, a role queue, tasks in that project for that role, a thread
#   note), runs the hub scenarios of the K matrix through the runner's console
#   driver - the CLIENT (bc_console + core) reads the catalog and tree-k3.txt is
#   written from what it read - then exports hub-k3.tsv from the store and
#   compares the two with verify_kconfig.py. Tears down only the directory it
#   created.
# input: env BC_HUB_DIR (optional override; default is a fresh mktemp under
#   TMPDIR), BC_HUB_CONFIG, HUB_STATE_CMD, BC_CONSOLE_BIN, FIXTURE_PROJECT,
#   FIXTURE_AGENT, SEED_TASK_TEXT, K3_KEEP=1 to keep the dir,
#   K3_MUTATE_AFTER_VIEW=1 to prove the verdict is red when the catalog changes
#   after the client observed it, K3_CORRUPT_AFTER_VIEW=1 to prove the verdict
#   is red and names the divergence when one hub artefact line is edited.
# output: artefacts tree-k3.txt (client view, pipe-separated) and hub-k3.tsv
#   (store, tab-separated) inside the hub dir; the runner's step lines and the
#   verdict. K3 is the offline face: no sync marker, so the sync row is
#   "offline" as the matrix expects.
# sideEffects: creates and removes a fresh temp hub directory (kept when
#   K3_KEEP=1); touches only that directory. No homeserver, no bridge.
# END_FIXTURE_K3
set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
hub_fixture_main k3
