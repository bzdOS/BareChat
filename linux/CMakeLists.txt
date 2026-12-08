# Project-level configuration.
cmake_minimum_required(VERSION 3.10)
project(runner LANGUAGES CXX)

# The version `barechat --version` prints. It is read from pubspec.yaml at
# configure time because that file is the package's version: a literal here was
# a second source of truth, and it drifted -- the binary said 1.0.1 while the
# package it shipped in said something else, and only a comparison caught it.
#
# The build name is the part before the `+`, matching what FLUTTER_BUILD_NAME
# carries on the platforms that generate it from the same file.
file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/../pubspec.yaml" _barechat_version_lines
     REGEX "^version:")
list(LENGTH _barechat_version_lines _barechat_version_count)
if(NOT _barechat_version_count EQUAL 1)
  message(FATAL_ERROR
    "linux/CMakeLists.txt: expected exactly one top-level `version:` in "
    "pubspec.yaml, found ${_barechat_version_count}. The application version "
    "comes from there and nowhere else.")
endif()
string(REGEX MATCH "([0-9]+\\.[0-9]+\\.[0-9]+)" _barechat_version_match
       "${_barechat_version_lines}")
if(NOT _barechat_version_match)
  message(FATAL_ERROR
    "linux/CMakeLists.txt: could not read a version out of '${_barechat_version_lines}'.")
endif()
set(BARECHAT_VERSION "${CMAKE_MATCH_1}")
message(STATUS "BareChat version from pubspec.yaml: ${BARECHAT_VERSION}")
unset(_barechat_version_lines)
unset(_barechat_version_count)
unset(_barechat_version_match)

# smth sqlcipher_flutter_libs static linking Hundreds
set(OPENSSL_USE_STATIC_LIBS OFF)
# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "barechat")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "im.barechat")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  # Deprecations stay warnings: the same sources build against the oldest
  # supported system libraries and the newest (GTK, libayatana-appindicator,
  # libsecret deprecate calls between releases), and a newer library marking a
  # call deprecated must not break the build of the runner or any plugin.
  target_compile_options(${TARGET} PRIVATE -Wall -Werror -Wno-error=deprecated-declarations)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0)

# REQ-PLAT-005 (#3319 remainder): the close-to-tray icon
# (linux/my_application.cc's create_tray_indicator). Deliberately NOT
# REQUIRED, unlike GTK above: not every toolchain that builds this app has
# libayatana-appindicator3-dev installed yet (this pass added it to
# .github/workflows/{integrate,release}.yaml and snap/snapcraft.yaml, but not
# to flatpak/im.barechat.BareChat.yml's freedesktop SDK-based build — see
# that fix's own gap text), and a missing tray-icon library must degrade to
# "no tray icon" rather than fail the whole Linux build. my_application.cc
# guards every use of it behind `#ifdef HAVE_AYATANA_APPINDICATOR`.
pkg_check_modules(AYATANA_APPINDICATOR IMPORTED_TARGET ayatana-appindicator3-0.1)
if(AYATANA_APPINDICATOR_FOUND)
  add_definitions(-DHAVE_AYATANA_APPINDICATOR=1)
endif()

add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")
add_definitions(-DBARECHAT_VERSION="${BARECHAT_VERSION}")

# Define the application target. To change its name, change BINARY_NAME above,
# not the value here, or `flutter run` will no longer work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "atk_key_listener_guard.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
if(AYATANA_APPINDICATOR_FOUND)
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::AYATANA_APPINDICATOR)
endif()

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
include("${CMAKE_CURRENT_SOURCE_DIR}/install_prefix.cmake")

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

# === Rust/Matrix backend (native/barechat_core) ===
# The chat backend is a Rust cdylib loaded at runtime through dart:ffi (see
# lib/barechat/backend/rust_sdk_backend.dart's `_tryLoadLibrary`), not linked
# against this executable. Until now nothing put it into the bundle: CI built it
# with its own `cargo build` step and the Dart loader found it through a path
# RELATIVE TO THE WORKING DIRECTORY — `native/barechat_core/target/{debug,release}`
# — which resolves in a developer checkout and nowhere else. A user who installed
# the tar.gz or the .deb got an application with no backend.
#
# It failed quietly, which is why it lasted: every candidate path is tried inside
# `try { } catch (_) {}`, so `isAvailable` simply became false and the UI settled
# into a permanent "offline" sync label. A missing backend and an unreachable
# homeserver look identical from the outside.
#
# The bundle already loads its libraries from `$ORIGIN/lib` (CMAKE_INSTALL_RPATH
# above), and the loader's FIRST candidate is the bare name `libbarechat_core.so`
# — so installing it beside libflutter_linux_gtk.so is all that is needed for the
# bare name to resolve. Same arrangement windows/CMakeLists.txt already uses for
# barechat_core.dll, for the same reason.
set(BARECHAT_CORE_DIR "${CMAKE_SOURCE_DIR}/../native/barechat_core")
# Profile and Release both build with --release, matching the AOT-library
# convention below; Debug does not, for fast local iteration.
set(BARECHAT_CORE_CARGO_RELEASE_FLAG "$<$<NOT:$<CONFIG:Debug>>:--release>")
set(BARECHAT_CORE_SO
  "$<IF:$<CONFIG:Debug>,${BARECHAT_CORE_DIR}/target/debug/libbarechat_core.so,${BARECHAT_CORE_DIR}/target/release/libbarechat_core.so>")

# Default: CONSUMER of the core that scripts/build-core.sh already built into the
# shared store (see native/core_prebuilt.cmake); this build does not compile Rust.
# BARECHAT_CORE_BUILD_FROM_SOURCE=1 (environment) restores the old in-tree
# `cargo build`.
#
# The check is a build-time custom target, not a configure-time if(): the
# source id is recomputed on EVERY build, so changing the Rust sources after
# configure fails the next build instead of silently shipping a stale core.
# Store default <repo>/../barechat-core/store is the same one build-core.sh
# uses (<repo>/../barechat-core); CMAKE_SOURCE_DIR here is <repo>/linux.
if("$ENV{BARECHAT_CORE_BUILD_FROM_SOURCE}" STREQUAL "1")
  # No OUTPUT, so this re-runs every build; cargo's own incremental cache is what
  # keeps that cheap, exactly as when `cargo build` is invoked directly in CI.
  add_custom_target(barechat_core_rust ALL
    COMMAND cargo build ${BARECHAT_CORE_CARGO_RELEASE_FLAG} --manifest-path "${BARECHAT_CORE_DIR}/Cargo.toml"
    WORKING_DIRECTORY "${BARECHAT_CORE_DIR}"
    COMMENT "cargo build: barechat_core (Rust Matrix backend, Linux)"
    VERBATIM
    # On Debug the release flag expands to an EMPTY STRING rather than to no
    # argument, and without COMMAND_EXPAND_LISTS that empty string still occupies
    # its own slot — cargo then receives a literal `""` and fails with
    # "unexpected argument '' found". The Windows build hit exactly this.
    COMMAND_EXPAND_LISTS
  )
else()
  if(DEFINED ENV{BARECHAT_CORE_STORE} AND NOT "$ENV{BARECHAT_CORE_STORE}" STREQUAL "")
    set(BARECHAT_CORE_STORE "$ENV{BARECHAT_CORE_STORE}")
  else()
    set(BARECHAT_CORE_STORE "${CMAKE_SOURCE_DIR}/../../barechat-core/store")
  endif()
  include("${CMAKE_SOURCE_DIR}/../native/core_prebuilt.cmake")
  set(BARECHAT_CORE_PREBUILT_DIR "${CMAKE_BINARY_DIR}/barechat_core_prebuilt")
  barechat_core_prebuilt(barechat_core_rust
    ROOT "${CMAKE_SOURCE_DIR}/.."
    STORE "${BARECHAT_CORE_STORE}"
    RUST_TARGET x86_64-unknown-linux-gnu
    DEST "${BARECHAT_CORE_PREBUILT_DIR}")
  set(BARECHAT_CORE_SO "${BARECHAT_CORE_PREBUILT_DIR}/libbarechat_core.so")
endif()
add_dependencies(${BINARY_NAME} barechat_core_rust)

install(FILES "${BARECHAT_CORE_SO}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# NOTE: normalising the bundle's RUNPATHs happens in tool/linux/build.sh, not
# here. Flutter's own generated CMake -- which owns the plugin targets -- gives
# them an INSTALL_RPATH of `linux/flutter/ephemeral`, and that path is what this
# file would have to undo. It cannot: `file(RPATH_SET)` refuses a library that
# carries no RPATH or RUNPATH at all (libapp.so and libbarechat_core.so do not),
# so the install step dies on the first such file. The recipe does it instead,
# with patchelf, and it can see which files actually have an entry.
