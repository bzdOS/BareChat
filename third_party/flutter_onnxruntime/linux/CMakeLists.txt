# The Flutter tooling requires that developers have CMake 3.10 or later installed. You should not increase this version,
# as doing so will cause the plugin to fail to compile for some customers of the plugin.
cmake_minimum_required(VERSION 3.10)

# Set policy for FetchContent timestamp handling
if(POLICY CMP0135)
  cmake_policy(SET CMP0135 NEW)
endif()

# Project-level configuration.
set(PROJECT_NAME "flutter_onnxruntime")
project(${PROJECT_NAME} LANGUAGES CXX)

# This value is used when generating builds using this plugin, so it must not be changed.
set(PLUGIN_NAME "flutter_onnxruntime_plugin")

# === ONNX Runtime Configuration ===
# Option 1: Use pre-installed ONNX Runtime (preferred for system packages)
option(USE_SYSTEM_ONNXRUNTIME "Use system-installed ONNX Runtime" ON)

if(USE_SYSTEM_ONNXRUNTIME)
  # Try to find ONNX Runtime using pkg-config
  find_package(PkgConfig)
  if(PkgConfig_FOUND)
    pkg_check_modules(ONNXRUNTIME onnxruntime)
  endif()

  # If pkg-config didn't find it, try to find it manually
  if(NOT ONNXRUNTIME_FOUND)
    # Specify custom paths where ONNX Runtime might be installed
    set(ONNXRUNTIME_ROOT_DIR
        ""
        CACHE PATH "ONNX Runtime root directory")

    # Look for the library
    find_library(
      ONNXRUNTIME_LIBRARY
      NAMES onnxruntime
      PATHS ${ONNXRUNTIME_ROOT_DIR}/lib
      DOC "ONNX Runtime library")

    # Look for the include directory
    find_path(
      ONNXRUNTIME_INCLUDE_DIR
      NAMES onnxruntime_cxx_api.h
      PATHS ${ONNXRUNTIME_ROOT_DIR}/include
      DOC "ONNX Runtime include directory")

    if(ONNXRUNTIME_LIBRARY AND ONNXRUNTIME_INCLUDE_DIR)
      set(ONNXRUNTIME_FOUND TRUE)
      set(ONNXRUNTIME_LIBRARIES ${ONNXRUNTIME_LIBRARY})
      set(ONNXRUNTIME_INCLUDE_DIRS ${ONNXRUNTIME_INCLUDE_DIR})
      message(STATUS "Found ONNX Runtime: ${ONNXRUNTIME_LIBRARY}")
    else()
      set(ONNXRUNTIME_FOUND FALSE)
    endif()
  endif()

  if(NOT ONNXRUNTIME_FOUND)
    message(STATUS "System ONNX Runtime not found. Falling back to downloaded version.")
    set(USE_SYSTEM_ONNXRUNTIME OFF)
  endif()
endif()

# Option 2: Download ONNX Runtime if not using system installed version
if(NOT USE_SYSTEM_ONNXRUNTIME)
  include(FetchContent)

  # Set ONNX Runtime version - make sure this is defined Only set if not already defined, to allow the parent project to
  # override it
  if(NOT DEFINED ONNXRUNTIME_VERSION)
    set(ONNXRUNTIME_VERSION
        "1.22.0"
        CACHE STRING "ONNX Runtime version to use")
  endif()

  # Check if version is not empty
  if("${ONNXRUNTIME_VERSION}" STREQUAL "")
    set(ONNXRUNTIME_VERSION "1.22.0")
    message(STATUS "ONNX Runtime version was empty, defaulting to 1.22.0")
  endif()

  # Debug output
  message(STATUS "ONNX Runtime version set to: ${ONNXRUNTIME_VERSION}")

  # Determine platform and architecture for download URL
  if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(ONNXRUNTIME_PLATFORM "linux")
    if(CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64")
      set(ONNXRUNTIME_ARCH "x64")
    elseif(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64")
      set(ONNXRUNTIME_ARCH "aarch64")
    else()
      message(FATAL_ERROR "Unsupported architecture: ${CMAKE_SYSTEM_PROCESSOR}")
    endif()
  else()
    message(FATAL_ERROR "Unsupported platform: ${CMAKE_SYSTEM_NAME}")
  endif()

  # Set download URL with correct naming pattern for 1.22.0 Make sure all parts of the version are included
  message(STATUS "Using ONNX Runtime version: ${ONNXRUNTIME_VERSION}")
  set(ONNXRUNTIME_URL
      "https://github.com/microsoft/onnxruntime/releases/download/v${ONNXRUNTIME_VERSION}/onnxruntime-linux-${ONNXRUNTIME_ARCH}-${ONNXRUNTIME_VERSION}.tgz"
  )

  message(STATUS "Downloading ONNX Runtime from: ${ONNXRUNTIME_URL}")

  # Create a directory for the downloaded library
  set(ONNXRUNTIME_DOWNLOAD_DIR "${CMAKE_CURRENT_BINARY_DIR}/onnxruntime")

  # Download and extract ONNX Runtime - using file(DOWNLOAD) for more direct control
  if(NOT
     EXISTS
     "${ONNXRUNTIME_DOWNLOAD_DIR}/onnxruntime-linux-${ONNXRUNTIME_ARCH}-${ONNXRUNTIME_VERSION}/include/onnxruntime_cxx_api.h"
  )
    message(STATUS "Downloading ONNX Runtime...")
    file(MAKE_DIRECTORY ${ONNXRUNTIME_DOWNLOAD_DIR})

    # Download the tarball
    set(ONNXRUNTIME_TARBALL "${ONNXRUNTIME_DOWNLOAD_DIR}/onnxruntime.tgz")
    file(DOWNLOAD ${ONNXRUNTIME_URL} ${ONNXRUNTIME_TARBALL} SHOW_PROGRESS)

    # Extract the tarball
    message(STATUS "Extracting ONNX Runtime...")
    execute_process(COMMAND ${CMAKE_COMMAND} -E tar xzf ${ONNXRUNTIME_TARBALL}
                    WORKING_DIRECTORY ${ONNXRUNTIME_DOWNLOAD_DIR})

    # Clean up the tarball
    file(REMOVE ${ONNXRUNTIME_TARBALL})
  endif()

  # Set paths to the extracted files
  set(ONNXRUNTIME_EXTRACT_DIR
      "${ONNXRUNTIME_DOWNLOAD_DIR}/onnxruntime-linux-${ONNXRUNTIME_ARCH}-${ONNXRUNTIME_VERSION}")

  # Verify the directory exists
  if(NOT EXISTS ${ONNXRUNTIME_EXTRACT_DIR})
    message(FATAL_ERROR "ONNX Runtime extraction directory doesn't exist: ${ONNXRUNTIME_EXTRACT_DIR}")
  endif()

  # Set include and library directories
  set(ONNXRUNTIME_INCLUDE_DIRS "${ONNXRUNTIME_EXTRACT_DIR}/include")

  # Log directory contents to help with debugging
  message(STATUS "ONNX Runtime extract directory: ${ONNXRUNTIME_EXTRACT_DIR}")
  file(GLOB_RECURSE ONNXRUNTIME_FILES "${ONNXRUNTIME_EXTRACT_DIR}/*")
  foreach(FILE ${ONNXRUNTIME_FILES})
    message(STATUS "Found file: ${FILE}")
  endforeach()

  # Find the library files
  if(EXISTS "${ONNXRUNTIME_EXTRACT_DIR}/lib/libonnxruntime.so")
    set(ONNXRUNTIME_LIBRARY "${ONNXRUNTIME_EXTRACT_DIR}/lib/libonnxruntime.so")
  else()
    # Try to find the library in case the structure changed
    file(GLOB_RECURSE ONNXRUNTIME_LIB_CANDIDATES
         "${ONNXRUNTIME_EXTRACT_DIR}/*onnxruntime*${CMAKE_SHARED_LIBRARY_SUFFIX}")

    if(ONNXRUNTIME_LIB_CANDIDATES)
      list(GET ONNXRUNTIME_LIB_CANDIDATES 0 ONNXRUNTIME_LIBRARY)
      message(STATUS "Found ONNX Runtime library: ${ONNXRUNTIME_LIBRARY}")
    else()
      message(FATAL_ERROR "Could not find ONNX Runtime library in extracted files")
    endif()
  endif()

  set(ONNXRUNTIME_LIBRARIES ${ONNXRUNTIME_LIBRARY})

  # === BareChat patch (REQ-EMOJI-023): resolve the full symlink chain ===
  #
  # ONNXRUNTIME_LIBRARY above is only the *top* of a multi-hop symlink chain
  # shipped inside the upstream release archive (observed for 1.22.0:
  # libonnxruntime.so -> libonnxruntime.so.1 -> libonnxruntime.so.1.22.0,
  # the last being the real ~21MB binary, not a symlink). Compiling and
  # linking this plugin only needs the top symlink's own name, but
  # *bundling* it for a real end-user install is a different requirement:
  # this plugin's own compiled shared library records a NEEDED entry of
  # literally "libonnxruntime.so.1" (confirmed with `ldd` against a built
  # plugin binary), so the dynamic linker looks for that *exact filename*
  # at runtime — a bundle containing only the top symlink is dangling,
  # because the name it points to was never shipped alongside it.
  # `install(FILES <symlink-path> ...)` (used below, and by the generated
  # Flutter linux/CMakeLists.txt that consumes
  # flutter_onnxruntime_bundled_libraries) preserves a symlink source as a
  # symlink with the same relative target string rather than dereferencing
  # it into a plain copy, so shipping every hop's own on-disk file next to
  # the others reconstructs a genuinely working chain in the destination
  # directory.
  #
  # Walked with CMake's own symlink primitives (IS_SYMLINK / READ_SYMLINK,
  # both available since CMake 3.14 — well under this build's actual
  # toolchain) rather than a hardcoded hop count or a literal
  # "libonnxruntime.so.1" name, so this keeps working across a future
  # ONNXRUNTIME_VERSION bump that changes the chain's depth or naming.
  set(ONNXRUNTIME_BUNDLE_FILES "${ONNXRUNTIME_LIBRARY}")
  set(_onnxrt_chain_node "${ONNXRUNTIME_LIBRARY}")
  set(_onnxrt_chain_hops 0)
  while(IS_SYMLINK "${_onnxrt_chain_node}" AND _onnxrt_chain_hops LESS 10)
    file(READ_SYMLINK "${_onnxrt_chain_node}" _onnxrt_chain_next)
    if(NOT IS_ABSOLUTE "${_onnxrt_chain_next}")
      get_filename_component(_onnxrt_chain_dir "${_onnxrt_chain_node}" DIRECTORY)
      set(_onnxrt_chain_next "${_onnxrt_chain_dir}/${_onnxrt_chain_next}")
    endif()
    if(NOT EXISTS "${_onnxrt_chain_next}")
      message(FATAL_ERROR "ONNX Runtime symlink chain broken: ${_onnxrt_chain_node} -> ${_onnxrt_chain_next} does not exist")
    endif()
    list(APPEND ONNXRUNTIME_BUNDLE_FILES "${_onnxrt_chain_next}")
    set(_onnxrt_chain_node "${_onnxrt_chain_next}")
    math(EXPR _onnxrt_chain_hops "${_onnxrt_chain_hops} + 1")
  endwhile()
  if(IS_SYMLINK "${_onnxrt_chain_node}")
    message(FATAL_ERROR "ONNX Runtime symlink chain from ${ONNXRUNTIME_LIBRARY} did not resolve to a real file within 10 hops")
  endif()

  # The shared-provider companion is a real file (not a symlink) shipped
  # alongside the chain above. ONNX Runtime dlopen()s it on demand for
  # certain execution providers rather than linking it at build time (it
  # has no NEEDED entry in libonnxruntime.so.1.22.0 itself, confirmed with
  # `ldd`), so a missing copy would never surface as a build/link failure —
  # only as a runtime failure the first time such a provider is actually
  # requested. Bundle it whenever the release ships it.
  get_filename_component(_onnxrt_lib_dir "${ONNXRUNTIME_LIBRARY}" DIRECTORY)
  set(_onnxrt_providers_shared "${_onnxrt_lib_dir}/libonnxruntime_providers_shared${CMAKE_SHARED_LIBRARY_SUFFIX}")
  if(EXISTS "${_onnxrt_providers_shared}")
    list(APPEND ONNXRUNTIME_BUNDLE_FILES "${_onnxrt_providers_shared}")
  endif()

  # Add to bundled libraries
  set(flutter_onnxruntime_bundled_libraries ${ONNXRUNTIME_BUNDLE_FILES})
endif()

# Any new source files that you add to the plugin should be added here.
list(APPEND PLUGIN_SOURCES "src/flutter_onnxruntime_plugin.cc" "src/session_manager.cc" "src/value_conversion.cc"
     "src/tensor_manager.cc")

# Define the plugin library target. Its name must not be changed (see comment on PLUGIN_NAME above).
add_library(${PLUGIN_NAME} SHARED ${PLUGIN_SOURCES})

# Apply a standard set of build settings that are configured in the application-level CMakeLists.txt. This can be
# removed for plugins that want full control over build settings.
apply_standard_settings(${PLUGIN_NAME})

# Symbols are hidden by default to reduce the chance of accidental conflicts between plugins. This should not be
# removed; any symbols that should be exported should be explicitly exported with the FLUTTER_PLUGIN_EXPORT macro.
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)

# === BareChat patch (REQ-EMOJI-023): make this plugin's runtime library
# search independent of the local dev machine's build tree ===
#
# By default CMake gives a just-built shared library a BUILD-tree RUNPATH
# containing the absolute directories of everything it was linked
# against — here, the downloaded ONNX Runtime's cache directory under
# this build tree (e.g. .../build/linux/x64/debug/plugins/
# flutter_onnxruntime/onnxruntime/onnxruntime-linux-x64-1.22.0/lib).
# Flutter's own generated linux/CMakeLists.txt bundles plugin shared
# libraries with a plain `install(FILES "$<TARGET_FILE:...>" ...)` — never
# `install(TARGETS ...)` — so that raw build-tree RUNPATH is what ships
# inside the final app bundle byte-for-byte, RPATH included. A real
# end-user's machine never has this dev build tree, so without this fix
# the shipped plugin .so would keep looking for ONNX Runtime in a
# directory that doesn't exist on their disk instead of falling back to
# its own sibling files in the bundle's own lib/ directory (which the
# symlink-chain fix above now genuinely ships).
#
# BUILD_RPATH (not INSTALL_RPATH: that property only takes effect via a
# proper `install(TARGETS ...)` / `cmake --install` rpath-rewrite, which
# never runs here) adds "$ORIGIN" — "this shared library's own directory
# at load time" — to that RUNPATH, alongside CMake's automatic absolute
# entries rather than replacing them, so local/dev-tree runs (via
# `flutter run`, before bundling) keep working exactly as before, and a
# real installed bundle (dev build cache absent) now also resolves
# libonnxruntime.so.1 from the same lib/ directory this plugin's own .so
# itself ships in.
set_target_properties(${PLUGIN_NAME} PROPERTIES BUILD_RPATH "$ORIGIN")

# Enable C++17 features (required for ONNX Runtime 1.22.0+)
target_compile_features(${PLUGIN_NAME} PRIVATE cxx_std_17)

# Source include directories and library dependencies. Add any plugin-specific dependencies here.
target_include_directories(
  ${PLUGIN_NAME} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/include" "${CMAKE_CURRENT_SOURCE_DIR}" "${FLUTTER_EPHEMERAL_DIR}"
                         "${FLUTTER_EPHEMERAL_DIR}/cpp_client_wrapper/include" "${ONNXRUNTIME_INCLUDE_DIRS}")

# Install debugging message
message(STATUS "Include directories: ${CMAKE_CURRENT_SOURCE_DIR}/include")
message(STATUS "Binary directory: ${CMAKE_CURRENT_BINARY_DIR}/include")
message(STATUS "This file: ${CMAKE_CURRENT_LIST_FILE}")

# Install public headers for the plugin
install(FILES "include/flutter_onnxruntime/flutter_onnxruntime_plugin.h"
        DESTINATION "${CMAKE_BINARY_DIR}/include/flutter_onnxruntime")

# Install utility header files with the proper path
install(FILES DESTINATION "${CMAKE_BINARY_DIR}/include")

# Also create symlinks in the build directory to ensure includes work during build
file(MAKE_DIRECTORY "${CMAKE_BINARY_DIR}/include/flutter_onnxruntime")

# Copy headers with error handling
file(
  COPY "${CMAKE_CURRENT_SOURCE_DIR}/include/flutter_onnxruntime/flutter_onnxruntime_plugin.h"
  DESTINATION "${CMAKE_BINARY_DIR}/include/flutter_onnxruntime/"
  FOLLOW_SYMLINK_CHAIN)

file(
  COPY "${CMAKE_CURRENT_SOURCE_DIR}/include/flutter_onnxruntime/export.h"
  DESTINATION "${CMAKE_BINARY_DIR}/include/flutter_onnxruntime/"
  FOLLOW_SYMLINK_CHAIN)

# Add include directories for the plugin
target_include_directories(${PLUGIN_NAME} PUBLIC $<BUILD_INTERFACE:${CMAKE_BINARY_DIR}/include>
                                                 $<INSTALL_INTERFACE:include>)

# Add ONNX Runtime include directories
target_include_directories(${PLUGIN_NAME} PRIVATE ${ONNXRUNTIME_INCLUDE_DIRS})

target_link_libraries(${PLUGIN_NAME} PRIVATE flutter)
target_link_libraries(${PLUGIN_NAME} PRIVATE PkgConfig::GTK)

# Link against ONNX Runtime
target_link_libraries(${PLUGIN_NAME} PRIVATE ${ONNXRUNTIME_LIBRARIES})

# Add a post-build command to copy ONNX Runtime libraries (BareChat patch,
# REQ-EMOJI-023: the full resolved symlink chain + providers_shared
# companion computed above, not just the top symlink) to the build directory.
if(NOT USE_SYSTEM_ONNXRUNTIME AND ONNXRUNTIME_LIBRARY)
  add_custom_command(
    TARGET ${PLUGIN_NAME}
    POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E copy_if_different ${ONNXRUNTIME_BUNDLE_FILES} $<TARGET_FILE_DIR:${PLUGIN_NAME}>
    COMMENT "Copying ONNX Runtime library (full symlink chain) to build directory")
endif()

# List of absolute paths to libraries that should be bundled with the plugin. This list could contain prebuilt
# libraries, or libraries created by an external build triggered from this build file.
if(NOT USE_SYSTEM_ONNXRUNTIME AND ONNXRUNTIME_LIBRARY)
  # When using the downloaded version, we need to bundle the library — the
  # full resolved symlink chain plus the providers_shared companion
  # (BareChat patch, REQ-EMOJI-023), not just the top-level symlink: see
  # the resolution logic above for exactly why a bundle containing only
  # that top symlink ships a dangling link with the real ~21MB binary
  # never reaching the bundle at all.
  set(bundled_libs ${ONNXRUNTIME_BUNDLE_FILES})
else()
  # When using system library, don't bundle it
  set(bundled_libs "")
endif()

set(flutter_onnxruntime_bundled_libraries
    ${bundled_libs}
    PARENT_SCOPE)

# === Tests ===
# These unit tests can be run from a terminal after building the example.

# Only enable test builds when building the example (which sets this variable) so that plugin clients aren't building
# the tests.
if(${include_${PROJECT_NAME}_tests})
  if(${CMAKE_VERSION} VERSION_LESS "3.11.0")
    message("Unit tests require CMake 3.11.0 or later")
  else()
    set(TEST_RUNNER "${PROJECT_NAME}_test")
    enable_testing()

    # Add the Google Test dependency.
    include(FetchContent)
    FetchContent_Declare(googletest URL https://github.com/google/googletest/archive/v1.17.0.zip
                                        DOWNLOAD_EXTRACT_TIMESTAMP TRUE)
    # Prevent overriding the parent project's compiler/linker settings
    set(gtest_force_shared_crt
        ON
        CACHE BOOL "" FORCE)
    # Disable install commands for gtest so it doesn't end up in the bundle.
    set(INSTALL_GTEST
        OFF
        CACHE BOOL "Disable installation of googletest" FORCE)

    FetchContent_MakeAvailable(googletest)

    # The plugin's exported API is not very useful for unit testing, so build the sources directly into the test binary
    # rather than using the shared library.
    add_executable(${TEST_RUNNER} test/flutter_onnxruntime_plugin_test.cc ${PLUGIN_SOURCES})

    # Dedicated binary: the issue #73 regression only reproduces before any Ort::Env exists in the process, since the
    # ONNX operator schemas holding the affected constants are registered once per process. Compile only the source
    # under test so nothing else in this binary can create one first.
    set(LOCALE_TEST_RUNNER "${PROJECT_NAME}_locale_test")
    add_executable(${LOCALE_TEST_RUNNER} test/session_manager_locale_test.cc src/session_manager.cc)

    foreach(TARGET ${TEST_RUNNER} ${LOCALE_TEST_RUNNER})
      apply_standard_settings(${TARGET})
      target_include_directories(${TARGET} PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}" ${ONNXRUNTIME_INCLUDE_DIRS})
      target_link_libraries(${TARGET} PRIVATE flutter PkgConfig::GTK ${ONNXRUNTIME_LIBRARIES} gtest_main gmock)
    endforeach()

    # Enable automatic test discovery.
    include(GoogleTest)
    gtest_discover_tests(${TEST_RUNNER})
    gtest_discover_tests(${LOCALE_TEST_RUNNER})

  endif() # CMake version check
endif() # include_${PROJECT_NAME}_tests
