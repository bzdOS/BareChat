#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# START_MRGD_VENDOR_GUARD
# The vendored mrgd:// helper source must match its pin before the core build.
python3 "$ROOT/scripts/check_vendor_matrix_hs.py"
python3 "$ROOT/scripts/check_vendor_hubd_plugin.py"
# END_MRGD_VENDOR_GUARD
cd "$ROOT/native/barechat_core"
# shellcheck source=scripts/core_remap_flags.sh
. "$ROOT/scripts/core_remap_flags.sh"
core_remap_apply "$ROOT"
exec cargo build "$@"
