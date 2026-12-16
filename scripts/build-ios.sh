#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2019-Present Christian Kußowski
# SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

set -euo pipefail

ROOT="${BARECHAT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$ROOT"

### Stamp the app icons and the core output lists into this working copy ###
python3 scripts/stamp_app_icons.py --worktree "$ROOT"

### Make release build ###
xcodebuild -workspace ios/Runner.xcworkspace -scheme Runner -configuration Release
