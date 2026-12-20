#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_FIXTURE_CONNECT_SERVER
# purpose: the connect hook of a hub fixture whose topology attaches the server
#   form mid-run (K4): flip the hub's sync face to "synced". k4.sh names this
#   script in HUB_CONNECT_CMD; the runner runs that command and knows no
#   configuration by name, so the topology stays in the fixture.
# input: BC_HUB_DIR (the fixture hub), BARECHAT_HS (optional, echoed only).
# output: one line saying the server form attached; .sync-status = synced.
# sideEffects: writes .sync-status inside BC_HUB_DIR only.
# END_FIXTURE_CONNECT_SERVER
set -euo pipefail
: "${BC_HUB_DIR:?connect hook: BC_HUB_DIR is not set}"
printf 'synced\n' > "$BC_HUB_DIR/.sync-status"
echo "connect: server form attached (BARECHAT_HS=${BARECHAT_HS:-none})"
