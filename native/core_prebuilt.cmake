# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# The ONE place that decides whether a prebuilt Rust core in the shared store
# (written by scripts/build-core.sh) may be used for this source tree.
#
# Script mode:
#   cmake -DROOT=<repo> -DSTORE=<store> -DTARGET=<rust-target> -DDEST=<dir> \
#         -P native/core_prebuilt.cmake
#   - source id of ROOT (native/core_source_id.cmake, run as a child so the
#     algorithm is not duplicated),
#   - the bundle <STORE>/core/<TARGET>/<source id of ROOT>/ (selected by id, not
#     by `latest`: several ids -- master and branches -- coexist in the store),
#   - MANIFEST must exist, its source_id must equal the current id, the library
#     must exist and match MANIFEST sha256 -- otherwise FATAL_ERROR naming the
#     exact `scripts/build-core.sh <TARGET>` command (no bundle for the id: also
#     what `latest` points at),
#   - the library is copied to DEST (or, with -DLINK=1, symlinked to the store
#     file) and ONE line is printed:
#     core-prebuilt <TARGET> <source_id> <sha256>
#
# Include mode (from a CMakeLists.txt):
#   include(<repo>/native/core_prebuilt.cmake)
#   barechat_core_prebuilt(<target-name> ROOT <repo> STORE <store>
#                          RUST_TARGET <triple> DEST <dir>)
# defines an ALL custom target that runs the script mode at BUILD time, not at
# configure time, so editing the Rust sources after configure fails the next
# build instead of shipping a stale core.

# Needs cmake >= 3.17 in script mode (CMAKE_SCRIPT_MODE_FILE).
set(_BC_PREBUILT_DIR "${CMAKE_CURRENT_LIST_DIR}")

function(_bc_prebuilt_fail message_text)
  message(FATAL_ERROR "core-prebuilt: ${message_text}")
endfunction()

function(_bc_prebuilt_check ROOT STORE TARGET DEST LINK)
  set(_cmd "scripts/build-core.sh ${TARGET}")
  set(_here "${_BC_PREBUILT_DIR}")
  execute_process(
    COMMAND "${CMAKE_COMMAND}" "-DROOT=${ROOT}" -P "${_here}/core_source_id.cmake"
    OUTPUT_VARIABLE _out ERROR_VARIABLE _err RESULT_VARIABLE _rc)
  if(NOT _rc EQUAL 0 OR NOT _out MATCHES "^core-source-id ([0-9a-f]+)\n$")
    _bc_prebuilt_fail("cannot compute the source id of ${ROOT}: ${_err}")
  endif()
  set(_now "${CMAKE_MATCH_1}")

  # The bundle is chosen by the CURRENT source id, not by `latest`: master's
  # core (latest) and a branch's core (candidate, another id) live in the store
  # side by side and every build takes the one that matches its own sources.
  # Following `latest` made a branch that changes the Rust sources break every
  # master build. `latest` is read only to say, in the error, what it points at.
  set(_tdir "${STORE}/core/${TARGET}")
  set(_bundle "${_tdir}/${_now}")
  if(NOT IS_DIRECTORY "${_bundle}")
    set(_latest "${_tdir}/latest")
    set(_lat "none")
    if(IS_SYMLINK "${_latest}")
      file(READ_SYMLINK "${_latest}" _link)
      get_filename_component(_lat "${_link}" NAME)
    elseif(EXISTS "${_latest}" AND NOT IS_DIRECTORY "${_latest}")
      file(READ "${_latest}" _lat)
      string(STRIP "${_lat}" _lat)
    endif()
    _bc_prebuilt_fail("no prebuilt core for source_id ${_now} target ${TARGET} (latest points at: ${_lat}); run: ${_cmd} [--candidate]")
  endif()

  set(_manifest "${_bundle}/MANIFEST")
  if(NOT EXISTS "${_manifest}")
    _bc_prebuilt_fail("no MANIFEST at ${_manifest}; run: ${_cmd}")
  endif()
  file(STRINGS "${_manifest}" _lines)
  foreach(_l IN LISTS _lines)
    if(_l MATCHES "^([a-z0-9_]+)=(.*)$")
      set(_m_${CMAKE_MATCH_1} "${CMAKE_MATCH_2}")
    endif()
  endforeach()
  foreach(_k source_id file sha256)
    if(NOT DEFINED _m_${_k} OR "${_m_${_k}}" STREQUAL "")
      _bc_prebuilt_fail("MANIFEST ${_manifest} has no ${_k}; run: ${_cmd}")
    endif()
  endforeach()
  if(NOT "${_m_source_id}" STREQUAL "${_now}")
    _bc_prebuilt_fail("the prebuilt core does not match the sources: sources ${_now}, prebuilt ${_m_source_id}; run: ${_cmd}")
  endif()
  set(_lib "${_bundle}/${_m_file}")
  if(NOT EXISTS "${_lib}")
    _bc_prebuilt_fail("${_lib} is missing; run: ${_cmd}")
  endif()
  file(SHA256 "${_lib}" _sha)
  if(NOT "${_sha}" STREQUAL "${_m_sha256}")
    _bc_prebuilt_fail("${_lib} has sha256 ${_sha}, MANIFEST says ${_m_sha256}; run: ${_cmd}")
  endif()

  file(MAKE_DIRECTORY "${DEST}")
  if(LINK)
    # -DLINK=1: a symlink to the store file instead of a copy (the Dart test
    # suite loads the library from a fixed path and the file is 100+ MB).
    file(REMOVE "${DEST}/${_m_file}")
    file(CREATE_LINK "${_lib}" "${DEST}/${_m_file}" SYMBOLIC)
  else()
    file(COPY "${_lib}" DESTINATION "${DEST}")
  endif()
  execute_process(COMMAND "${CMAKE_COMMAND}" -E echo "core-prebuilt ${TARGET} ${_now} ${_sha}")
endfunction()

if(CMAKE_SCRIPT_MODE_FILE STREQUAL CMAKE_CURRENT_LIST_FILE)
  foreach(_v ROOT STORE TARGET DEST)
    if(NOT DEFINED ${_v} OR "${${_v}}" STREQUAL "")
      message(FATAL_ERROR "usage: cmake -DROOT=<repo> -DSTORE=<store> -DTARGET=<rust-target> -DDEST=<dir> -P core_prebuilt.cmake")
    endif()
  endforeach()
  get_filename_component(ROOT "${ROOT}" ABSOLUTE)
  _bc_prebuilt_check("${ROOT}" "${STORE}" "${TARGET}" "${DEST}" "${LINK}")
else()
  set(_BC_PREBUILT_SELF "${CMAKE_CURRENT_LIST_FILE}")
  function(barechat_core_prebuilt NAME)
    cmake_parse_arguments(A "" "ROOT;STORE;RUST_TARGET;DEST" "" ${ARGN})
    add_custom_target(${NAME} ALL
      COMMAND "${CMAKE_COMMAND}" "-DROOT=${A_ROOT}" "-DSTORE=${A_STORE}"
              "-DTARGET=${A_RUST_TARGET}" "-DDEST=${A_DEST}" -P "${_BC_PREBUILT_SELF}"
      COMMENT "prebuilt barechat_core (${A_RUST_TARGET}) from the shared store"
      VERBATIM)
  endfunction()
endif()
