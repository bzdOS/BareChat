#!/usr/bin/env bash

# SPDX-License-Identifier: AGPL-3.0-or-later

# Unsigned iOS IPA for sideloading (SideStore/AltStore/Sideloadly re-sign it).
# See docs/install-apple-unsigned.md.

set -euo pipefail

ROOT="${BARECHAT_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
cd "$ROOT"

VERSION="$(sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' pubspec.yaml | head -n1)"
if [ -z "$VERSION" ]; then
  echo "cannot read version from pubspec.yaml" >&2
  exit 1
fi

flutter build ios --release --no-codesign

APP="build/ios/iphoneos/Runner.app"
if [ ! -d "$APP" ]; then
  echo "missing $APP" >&2
  exit 1
fi
if [ ! -d "$APP/PlugIns" ]; then
  echo "missing $APP/PlugIns (Share and Notification Service extensions)" >&2
  exit 1
fi
if ! find "$APP/PlugIns" -mindepth 1 -maxdepth 1 -name '*.appex' | grep -q .; then
  echo "no .appex extensions inside $APP/PlugIns" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/Payload"
cp -R "$APP" "$WORK/Payload/Runner.app"

mkdir -p "$ROOT/build/release"
IPA="$ROOT/build/release/BareChat-${VERSION}-ios-unsigned.ipa"
rm -f "$IPA"
(cd "$WORK" && zip -qry "$IPA" Payload)
echo "Packed $IPA"
