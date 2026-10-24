#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2019-Present Christian Kußowski
# SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later

# Thin macOS release recipe. The native core is compiled with the
# toolchain flag -DTARGET_OS_OSX=1. Xcode 15.4 нужен, под 16 проверить.

### Make release build ###
flutter build macos --release

echo "Build build/macos/Build/Products/Release/BareChat.app"
