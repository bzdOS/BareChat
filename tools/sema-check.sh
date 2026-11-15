#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_SEMA_CHECK_SH
# purpose: Entry point of the semantic-markup (sema) check; hands every
#   argument to tools/sema_check.py, which holds the actual logic.
# input: a root directory, a list of files, or `--changed <base>` (see
#   tools/sema_check.py --help).
# output: one `sema-check: OK <files> <anchors>` line and rc 0, or
#   `file:line: reason` lines and rc 1 (rc 2 on a usage error).
# sideEffects: none (read-only; runs git ls-files / git diff for the file list).
# END_SEMA_CHECK_SH
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec python3 "$HERE/sema_check.py" "$@"
