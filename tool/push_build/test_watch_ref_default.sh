#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_WATCH_REF_DEFAULT_TEST
# purpose: Guard the PB_WATCH_REF default so an unset value keeps the old master behavior.
# intent: The dispatch script must map an unset/empty PB_WATCH_REF to refs/heads/master and
#   the master verdict directory name; this fails if that default drifts.
# END_WATCH_REF_DEFAULT_TEST
set -eu
self="$(dirname "$(readlink -f "$0")")/push_build.sh"
# The config line in the script states the default contract literally.
grep -F '# WATCH: PB_WATCH_REF not set => refs/heads/master and master/verdict3 (byte-for-byte old behavior)' "$self" >/dev/null
# The default assignment keeps refs/heads/master.
grep -F 'WATCH_REF="${PB_WATCH_REF:-refs/heads/master}"' "$self" >/dev/null
# Empty/unset collapses to master watch base and master dir name.
grep -F "''|refs/heads/master) WATCH_REF='refs/heads/master'; WATCH_BASE='master' ;;" "$self" >/dev/null
echo "OK"
