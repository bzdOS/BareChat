#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2019-Present Christian Kußowski
# SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Thin macOS release recipe. The native core is compiled with the
# toolchain flag -DTARGET_OS_OSX=1. Xcode 15.4 нужен, под 16 проверить.
# The app is only ad-hoc signed (no paid Developer ID); users open it via
# Privacy & Security -> "Open Anyway" (docs/install-apple-unsigned.md).

set -euo pipefail

ROOT="${BARECHAT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$ROOT"

VERSION="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' pubspec.yaml | head -n1)"
if [ -z "$VERSION" ]; then
  echo "cannot read version from pubspec.yaml" >&2
  exit 1
fi

### Stamp the app icons and the core output lists into this working copy ###
python3 scripts/stamp_app_icons.py --worktree "$ROOT"

### Make release build ###
flutter build macos --release

APP="build/macos/Build/Products/Release/BareChat.app"
echo "Build $APP"

### Ad-hoc sign and verify ###
codesign --force --deep -s - "$APP"
if ! codesign -dv "$APP"; then
  echo "codesign verification failed for $APP" >&2
  exit 1
fi

### Pack ###
mkdir -p build/release
ZIP="build/release/BareChat-${VERSION}-macos.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Packed $ZIP"
