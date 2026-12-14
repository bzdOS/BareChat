# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(barechat LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "barechat")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Rust/Matrix backend (native/barechat_core) ===
# The chat backend is a Rust cdylib loaded at runtime via dart:ffi (see
# lib/barechat/backend/rust_sdk_backend.dart's `_tryLoadLibrary`), not linked
# against this executable at compile time. On Linux, CI runs
# `cargo build --manifest-path native/barechat_core/Cargo.toml` as its own
# separate step and the Dart loader finds the
# resulting .so via a relative `native/barechat_core/target/{debug,release}`
# path — there is no equivalent step or CI job for Windows yet, so the cargo
# build is invoked directly from this CMake file instead, and the resulting
# DLL is copied next to barechat.exe (matching Windows' default DLL search
# order: the directory of the loading executable, which is also where
# flutter_windows.dll and the plugin DLLs already land — see
# "Support files are copied into place next to the executable" below).
#
# Requires `cargo` for the x86_64-pc-windows-msvc toolchain (rustup's default
# host on Windows with the MSVC Build Tools installed — NOT the -gnu
# toolchain) to be on PATH when this CMake build runs.
set(BARECHAT_CORE_DIR "${CMAKE_SOURCE_DIR}/../../native/barechat_core")
# Profile/Release both build with --release, matching the "Install the AOT
# library on non-Debug builds only" convention used below for Flutter's own
# AOT snapshot; Debug does not, for fast local iteration.
set(BARECHAT_CORE_CARGO_RELEASE_FLAG "$<$<NOT:$<CONFIG:Debug>>:--release>")

# Where cargo actually WROTE the cdylib. It is not necessarily inside the source
# tree: when CARGO_TARGET_DIR is set (the Windows guest builds into E:\cargo-
# target to keep the gigabytes off the system volume) cargo puts the artifact at
# the ROOT of that directory, not under the crate's own folder. So the default
# is the crate-local target/ and the override is the root itself -- prefixing
# CARGO_TARGET_DIR onto BARECHAT_CORE_DIR would look right and find nothing.
#
# Getting this wrong failed the whole Release build at the very last step, after
# 44 minutes of compiling: `file INSTALL cannot find
# .../native/barechat_core/target/release/barechat_core.dll`. In Debug it failed
# more quietly still -- the DLL was already sitting in target/debug from an
# earlier build, so the install succeeded and shipped a STALE core next to
# barechat.exe instead of the one that had just been compiled.
if(DEFINED ENV{CARGO_TARGET_DIR} AND NOT "$ENV{CARGO_TARGET_DIR}" STREQUAL "")
  set(BARECHAT_CORE_TARGET_ROOT "$ENV{CARGO_TARGET_DIR}")
  message(STATUS "barechat_core: using CARGO_TARGET_DIR at ${BARECHAT_CORE_TARGET_ROOT}")
else()
  set(BARECHAT_CORE_TARGET_ROOT "${BARECHAT_CORE_DIR}/target")
  message(STATUS "barechat_core: using in-tree target at ${BARECHAT_CORE_TARGET_ROOT}")
endif()

set(BARECHAT_CORE_DLL
  "$<IF:$<CONFIG:Debug>,${BARECHAT_CORE_TARGET_ROOT}/debug/barechat_core.dll,${BARECHAT_CORE_TARGET_ROOT}/release/barechat_core.dll>")

# No EXISTS check here on purpose: the DLL is produced by the barechat_core_rust
# custom target later in this same build, so at configure time it is legitimately
# absent and warning about it would be noise on every clean build. The check
# lives on the install rule instead, where the file is genuinely required.

# Default: CONSUMER of the core that scripts/build-core.sh already built into the
# shared store (see native/core_prebuilt.cmake); this build does not compile Rust.
# BARECHAT_CORE_BUILD_FROM_SOURCE=1 (environment) restores the in-tree
# `cargo build` below, unchanged. The check runs at BUILD time (custom target),
# so editing the Rust sources after configure fails the next build.
#
# Rust target of the prebuilt DLL: BARECHAT_CORE_WINDOWS_TARGET (cmake variable
# or environment). The default x86_64-pc-windows-gnu is a PLACEHOLDER: which
# Windows target the shared store builds is NOT DECIDED yet (the cargo comment
# above still names the msvc toolchain). Whatever is chosen, the same triple
# must be passed to scripts/build-core.sh.
# Store default <repo>/../barechat-core/store matches build-core.sh; override
# with the BARECHAT_CORE_STORE environment variable.
if("$ENV{BARECHAT_CORE_BUILD_FROM_SOURCE}" STREQUAL "1")
  # A custom target with no OUTPUT always re-runs on every build (there's no
  # output file for the build system to compare timestamps against) — cargo's
  # own incremental build cache is what actually makes repeat builds fast, the
  # same way `cargo build` behaves when invoked directly on Linux/CI.
  # No host path (cargo home, sysroot, work tree) may end up in the DLL.
  include("${CMAKE_SOURCE_DIR}/../../native/core_remap_flags.cmake")
  core_remap_rustflags(BARECHAT_CORE_REMAP_RUSTFLAGS "${CMAKE_SOURCE_DIR}/../..")
  add_custom_target(barechat_core_rust ALL
    COMMAND ${CMAKE_COMMAND} -E env "CARGO_ENCODED_RUSTFLAGS=${BARECHAT_CORE_REMAP_RUSTFLAGS}"
            cargo build ${BARECHAT_CORE_CARGO_RELEASE_FLAG} --manifest-path "${BARECHAT_CORE_DIR}/Cargo.toml"
    WORKING_DIRECTORY "${BARECHAT_CORE_DIR}"
    COMMENT "cargo build: barechat_core (Rust Matrix backend, Windows)"
    VERBATIM
    # For Debug, BARECHAT_CORE_CARGO_RELEASE_FLAG evaluates to an empty string,
    # not "no argument" — without COMMAND_EXPAND_LISTS that empty string still
    # occupies its own command-line slot, so cargo receives a literal `""` and
    # fails with `error: unexpected argument '' found` (hit for real against
    # this repo's own Visual Studio 17 2022 generator). COMMAND_EXPAND_LISTS
    # makes CMake treat a generator expression's result as a `;`-separated
    # list, and an empty string splits into zero elements — cleanly dropping
    # the argument on Debug instead of passing it through empty.
    COMMAND_EXPAND_LISTS
  )
else()
  if(NOT DEFINED BARECHAT_CORE_WINDOWS_TARGET)
    if(DEFINED ENV{BARECHAT_CORE_WINDOWS_TARGET} AND NOT "$ENV{BARECHAT_CORE_WINDOWS_TARGET}" STREQUAL "")
      set(BARECHAT_CORE_WINDOWS_TARGET "$ENV{BARECHAT_CORE_WINDOWS_TARGET}")
    else()
      set(BARECHAT_CORE_WINDOWS_TARGET "x86_64-pc-windows-gnu")
    endif()
  endif()
  if(DEFINED ENV{BARECHAT_CORE_STORE} AND NOT "$ENV{BARECHAT_CORE_STORE}" STREQUAL "")
    set(BARECHAT_CORE_STORE "$ENV{BARECHAT_CORE_STORE}")
  else()
    set(BARECHAT_CORE_STORE "${CMAKE_SOURCE_DIR}/../../../barechat-core/store")
  endif()
  include("${CMAKE_SOURCE_DIR}/../../native/core_prebuilt.cmake")
  set(BARECHAT_CORE_PREBUILT_DIR "${CMAKE_BINARY_DIR}/barechat_core_prebuilt")
  barechat_core_prebuilt(barechat_core_rust
    ROOT "${CMAKE_SOURCE_DIR}/../.."
    STORE "${BARECHAT_CORE_STORE}"
    RUST_TARGET "${BARECHAT_CORE_WINDOWS_TARGET}"
    DEST "${BARECHAT_CORE_PREBUILT_DIR}")
  # Plain path, not a per-config generator expression: the prebuilt DLL is the
  # same for every configuration.
  set(BARECHAT_CORE_DLL "${BARECHAT_CORE_PREBUILT_DIR}/barechat_core.dll")
endif()
add_dependencies(${BINARY_NAME} barechat_core_rust)
# The actual copy-next-to-the-exe step is an install(FILES ...) rule further
# down (search BARECHAT_CORE_DLL below), not an add_custom_command(TARGET
# ... POST_BUILD) here: that form must be added in the same CMakeLists.txt
# that called add_executable(${BINARY_NAME} ...) (runner/CMakeLists.txt, not
# this file) or CMake errors with "TARGET '...' was not created in this
# directory" — confirmed by hitting exactly that error against this repo's
# actual Visual Studio 17 2022 generator. install(FILES ...), unlike
# add_custom_command(TARGET ...), has no such directory-scope restriction
# (the pre-existing `install(TARGETS ${BINARY_NAME} ...)` a few lines below
# already relies on that same cross-directory freedom).


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# barechat_core.dll (Rust Matrix backend, built above) — same treatment as
# FLUTTER_LIBRARY/PLUGIN_BUNDLED_LIBRARIES: copied next to the executable so
# lib/barechat/backend/rust_sdk_backend.dart's Platform.isWindows branch can
# `DynamicLibrary.open('barechat_core.dll')` and find it via Windows' default
# DLL search order (same directory as the running executable).
# Name the missing path and the variable that moves it, rather than letting
# install(FILES) stop later with a bare "file INSTALL cannot find".
install(CODE "
  if(NOT EXISTS \"${BARECHAT_CORE_DLL}\")
    message(FATAL_ERROR
      \"barechat_core.dll not found for configuration '\${CMAKE_INSTALL_CONFIG_NAME}'.\"
      \" expected: \${BARECHAT_CORE_DLL}\"
      \" cargo was invoked by this build, so it either failed or wrote elsewhere.\"
      \" If CARGO_TARGET_DIR is set, cargo puts the DLL at its ROOT, not under the crate directory.\")
  endif()
  " COMPONENT Runtime)
install(FILES "${BARECHAT_CORE_DLL}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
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
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
