#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_PREPARE_TREE
# purpose: The one place a source tree is made ready to run flutter in: generates
#   lib/l10n/*.dart (they are git-ignored, a bare `flutter test` does not make them).
# input: [<tree>] defaults to the current directory. A tree without l10n.yaml has
#   nothing to generate and is left alone. flutter comes from PATH.
# output: nothing on success; on failure the generator's output and one line on stderr.
# sideEffects: writes lib/l10n/ in the tree. Exit code is flutter's own, never swallowed.
# context: called by accept_in_tree.sh, run_tests_at.sh and push_build.sh before they
#   run tests or a build.
# END_PREPARE_TREE
set -u
tree="${1:-.}"
cd "$tree" || { echo "prepare_tree: no such tree: $tree" >&2; exit 2; }
[ -f l10n.yaml ] || exit 0
flutter gen-l10n || { rc=$?; echo "prepare_tree: flutter gen-l10n failed (rc $rc) in $tree" >&2; exit "$rc"; }
