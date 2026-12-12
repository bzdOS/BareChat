# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# CMake twin of scripts/core_remap_flags.sh: computes the value of
# CARGO_ENCODED_RUSTFLAGS for a build of the Rust core that carries no host
# paths. Existing CARGO_ENCODED_RUSTFLAGS (or RUSTFLAGS) is kept, the three
# --remap-path-prefix pairs are appended: CARGO_HOME (default ~/.cargo) -> /cargo,
# `rustc --print sysroot` -> /rustc, the repository root -> /barechat.
#
#   core_remap_rustflags(<out var> <repo root>)
function(core_remap_rustflags OUT ROOT)
  string(ASCII 31 US)
  if(DEFINED ENV{CARGO_HOME} AND NOT "$ENV{CARGO_HOME}" STREQUAL "")
    set(ch "$ENV{CARGO_HOME}")
  elseif(DEFINED ENV{USERPROFILE})
    set(ch "$ENV{USERPROFILE}/.cargo")
  else()
    set(ch "$ENV{HOME}/.cargo")
  endif()
  execute_process(COMMAND rustc --print sysroot OUTPUT_VARIABLE sysroot
                  OUTPUT_STRIP_TRAILING_WHITESPACE RESULT_VARIABLE rc)
  if(NOT rc EQUAL 0 OR "${sysroot}" STREQUAL "")
    message(FATAL_ERROR "core_remap_rustflags: `rustc --print sysroot` failed")
  endif()
  file(TO_CMAKE_PATH "${ch}" ch)
  file(TO_CMAKE_PATH "${sysroot}" sysroot)
  get_filename_component(root "${ROOT}" ABSOLUTE)
  set(rf "$ENV{CARGO_ENCODED_RUSTFLAGS}")
  if("${rf}" STREQUAL "" AND NOT "$ENV{RUSTFLAGS}" STREQUAL "")
    string(REGEX REPLACE " +" "${US}" rf "$ENV{RUSTFLAGS}")
  endif()
  set(maps "")
  foreach(spec "ch|/cargo" "sysroot|/rustc" "root|/barechat")
    string(REPLACE "|" ";" spec "${spec}")
    list(GET spec 0 var)
    list(GET spec 1 to)
    list(APPEND maps "${${var}}=${to}")
    if(CMAKE_HOST_WIN32)
      # cargo on Windows may spell the same path with backslashes: map both.
      string(REPLACE "/" "\\" back "${${var}}")
      list(APPEND maps "${back}=${to}")
    endif()
  endforeach()
  foreach(p IN LISTS maps)
    set(f "--remap-path-prefix=${p}")
    string(FIND "${US}${rf}${US}" "${US}${f}${US}" pos)
    if(pos EQUAL -1)
      if("${rf}" STREQUAL "")
        set(rf "${f}")
      else()
        set(rf "${rf}${US}${f}")
      endif()
    endif()
  endforeach()
  set(${OUT} "${rf}" PARENT_SCOPE)
endfunction()
