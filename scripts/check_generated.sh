#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# purpose: the name the acceptance gate calls; the list and the run are scripts/static_checks.sh.
exec bash "$(dirname "${BASH_SOURCE[0]}")/static_checks.sh" "$@"
