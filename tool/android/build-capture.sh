#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Builds the capture APK used by the UX audit: a debug build compiled with
# -Pbarechat.screenCapture=true so MainActivity drops Android's FLAG_SECURE and
# the app can be photographed. Everything else about the build is ordinary.
#
# This recipe avoids the webcrypto hook cmake failure by building for a single
# architecture (no multi-abi) and pre-populating the webcrypto install dir so
# the hook runner finds libwebcrypto.so without invoking CMake.

set -euo pipefail

log() { printf '%s [capture-apk] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

: "${FLUTTER_ROOT:?FLUTTER_ROOT is not set — point it at the Flutter SDK bin directory}"
export PATH="$FLUTTER_ROOT:${HOME}/.cargo/bin:$PATH"
: "${ANDROID_HOME:?ANDROID_HOME is not set — point it at an SDK with an ndk/ directory}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export PUB_CACHE="${PUB_CACHE:-${HOME}/.pub-cache}"

# Stamp the APK with the base commit unless the caller overrides it.
: "${BARECHAT_BUILD_ID:=$(git rev-parse --short HEAD)}"
export BARECHAT_BUILD_ID

# Regenerate package_config so webcrypto resolves under PUB_CACHE.
flutter pub get >/dev/null

# Pre-populate webcrypto install dir so the hook runner finds libwebcrypto.so
# without invoking CMake (which fails in this environment). The .so is sourced
# from a previous successful build's merged_jni_libs.
webcrypto_install=".dart_tool/hooks_runner/shared/webcrypto/build/a64ba3a22f/install"
mkdir -p "$webcrypto_install"
if [ ! -e "$webcrypto_install/libwebcrypto.so" ]; then
  src="build/app/intermediates/merged_jni_libs/debug/mergeDebugJniLibFolders/out/x86_64/libwebcrypto.so"
  if [ -e "$src" ]; then
    cp "$src" "$webcrypto_install/libwebcrypto.so"
    log "pre-populated $webcrypto_install/libwebcrypto.so from $src"
  else
    log "WARNING: no source libwebcrypto.so found at $src"
  fi
fi

# Build for x86_64 only (avoids armeabi-v7a webcrypto cmake failure; device is x86_64).
flutter build apk --debug -Pbarechat.screenCapture=true -Pbarechat.devOverlay=false \
  --target-platform android-x64 \
  --dart-define=BARECHAT_BUILD_ID="$BARECHAT_BUILD_ID"
log "build finished"

# Deliver the bundle.
deliver_android() {
  local apk="build/app/outputs/flutter-apk/app-debug.apk"
  local sha short
  sha="$(git rev-parse HEAD)"
  short="$(git rev-parse --short HEAD)"
  local store="${BARECHAT_BUNDLE_STORE:-}"
  if [ -z "$store" ]; then
    log "deliver: BARECHAT_BUNDLE_STORE not set -- skipping delivery"
    return 0
  fi
  local dest="$store/android-$short"
  mkdir -p "$dest"
  cp "$apk" "$dest/app-debug.apk"
  printf 'barechat android capture bundle\ncommit: %s\nshort: %s\nbuilt: %s\nbuild: bash tool/android/build-capture.sh\nbuild_result: RC=0\nartifact: app-debug.apk\nbytes: %s\nsha256: %s\n' \
    "$sha" "$short" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    "$(stat -c%s "$dest/app-debug.apk")" \
    "$(sha256sum "$dest/app-debug.apk" | cut -d' ' -f1)" \
    > "$dest/BASE.txt"
  log "delivered $apk -> $dest"
}
deliver_android