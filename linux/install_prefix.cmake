# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# Install prefix of the Linux bundle. The bundle is assembled in the build
# directory, never in a system prefix. Flutter's tool never passes a prefix, so
# the prefix is forced to BUNDLE_DIR on every configure, including a configure
# over a build directory whose cache already holds the CMake default
# (CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT is only true on the first
# configure of an empty cache, so it cannot be the guard in a reused build dir).
# Usage: set(BUILD_BUNDLE_DIR ...) then include() this file.
set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "Bundle install prefix" FORCE)
