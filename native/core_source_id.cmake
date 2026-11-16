# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Source id of the Rust core: one sha256 over every file that can change the
# built library.
#
#   cmake -DROOT=<repo root> -P native/core_source_id.cmake
#   -> core-source-id <64 hex>
#
# cmake rather than python or sh because it is the one tool every build host has
# (the Windows guest has no python). One algorithm for all platforms.
#
# Files: everything under native/barechat_core, native/ffi-core, native/vendor,
# except any directory named target/ at any level, *.orig and .DS_Store.
# When ROOT is a git checkout (ROOT/.git exists) and git is available, only
# git-tracked files are hashed (git ls-files): untracked and git-ignored files
# do not change the id. A tree that is not a git checkout (tarball, Windows
# guest copy) falls back to hashing every file found on disk.
# Sorted by byte order of the path relative to ROOT (forward slashes).
# Line per file:  <path> TAB <sha256 of content> LF   -- the id is the sha256 of
# all lines joined. The agreed separator was NUL, but a cmake string cannot hold
# a NUL; TAB is unambiguous here because the sha256 field is fixed-width and
# paths with TAB/newline/; [ ] are refused. Line endings of file content
# are not normalised; .gitattributes (-text) keeps checkouts byte-identical.

if(NOT DEFINED ROOT OR NOT IS_DIRECTORY "${ROOT}")
  message(FATAL_ERROR "usage: cmake -DROOT=<repo root> -P core_source_id.cmake")
endif()
get_filename_component(ROOT "${ROOT}" ABSOLUTE)

set(_dirs native/barechat_core native/ffi-core native/vendor)
set(_rel "")
set(_use_git FALSE)
if(EXISTS "${ROOT}/.git")
  find_program(_git git)
  if(_git)
    set(_use_git TRUE)
  endif()
endif()
string(LENGTH "${ROOT}/" ROOTLEN)
foreach(_d IN LISTS _dirs)
  if(NOT IS_DIRECTORY "${ROOT}/${_d}")
    message(FATAL_ERROR "core-source-id: missing ${ROOT}/${_d}")
  endif()
  if(_use_git)
    execute_process(COMMAND "${_git}" -c core.quotePath=false -C "${ROOT}" ls-files -- "${_d}"
      OUTPUT_VARIABLE _ls RESULT_VARIABLE _rc OUTPUT_STRIP_TRAILING_WHITESPACE)
    if(NOT _rc EQUAL 0)
      message(FATAL_ERROR "core-source-id: git ls-files failed in ${ROOT}")
    endif()
    if(_ls MATCHES ";" OR _ls MATCHES "(^|\n)\"")
      message(FATAL_ERROR "core-source-id: unsupported path in git ls-files output (';' or quoted name)")
    endif()
    string(REPLACE "\n" ";" _ls "${_ls}")
    foreach(_r IN LISTS _ls)
      if(EXISTS "${ROOT}/${_r}")
        list(APPEND _rel "${_r}")
      endif()
    endforeach()
    continue()
  endif()
  # A path containing ';' (file OR directory name) is silently split by cmake
  # into two list elements. Detect that on the result: LIST_DIRECTORIES true so
  # directory names are in the list too, absolute paths, and every element must
  # start with "<ROOT>/" and exist. The second half of a split path never starts
  # with "<ROOT>/", so it is caught.
  file(GLOB_RECURSE _found LIST_DIRECTORIES true "${ROOT}/${_d}/*")
  foreach(_f IN LISTS _found)
    string(FIND "${_f}" "${ROOT}/" _pos)
    if(NOT _pos EQUAL 0 OR NOT EXISTS "${_f}")
      message(FATAL_ERROR "core-source-id: unsupported path (a ';' in a file or directory name?): ${_f}")
    endif()
    if(NOT IS_DIRECTORY "${_f}")
      string(SUBSTRING "${_f}" ${ROOTLEN} -1 _r)
      list(APPEND _rel "${_r}")
    endif()
  endforeach()
endforeach()

set(_keep "")
foreach(_p IN LISTS _rel)
  if(_p MATCHES "(^|/)target/" OR _p MATCHES "\\.orig$" OR _p MATCHES "(^|/)\\.DS_Store$")
    continue()
  endif()
  if(_p MATCHES "[][\t\n]")
    message(FATAL_ERROR "core-source-id: unsupported character in path: ${_p}")
  endif()
  list(APPEND _keep "${_p}")
endforeach()
list(SORT _keep COMPARE STRING CASE SENSITIVE)
list(LENGTH _keep _n)
if(_n EQUAL 0)
  message(FATAL_ERROR "core-source-id: no files found")
endif()

set(_text "")
foreach(_p IN LISTS _keep)
  file(SHA256 "${ROOT}/${_p}" _h)
  string(APPEND _text "${_p}\t${_h}\n")
endforeach()
string(SHA256 _id "${_text}")
# stdout, exactly one line, no "-- " prefix (message() writes to stderr).
execute_process(COMMAND "${CMAKE_COMMAND}" -E echo "core-source-id ${_id}")
