#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT/native/barechat_core"
# shellcheck source=scripts/core_remap_flags.sh
. "$ROOT/scripts/core_remap_flags.sh"
core_remap_apply "$ROOT"
exec cargo build "$@"
