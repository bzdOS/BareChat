#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
# START_STAND_DEPS
# purpose: Check that the host tools the Linux stand needs are present; the list is the file
#   stand-deps.txt (override: STAND_DEPS_FILE) and no copy of it lives in code.
# intent: stand_deps_missing prints one line per missing item ("<name> (apt: <package>)") and
#   returns 1 if any; stand_deps_have_ocr is the one test for "tesseract with rus is usable".
# context: Sourced by the stand scripts and tests; also runnable: stand_deps.sh [group ...]
#   (default group: core). Looks only at PATH and `tesseract --list-langs`.
# END_STAND_DEPS

_sd_file() { echo "${STAND_DEPS_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/stand-deps.txt}"; }

# purpose: List missing dependencies of the given groups (default core).
# output: one "<name> (apt: <package>)" line per missing item; rc 1 if any, 2 if the file is unreadable.
stand_deps_missing() {
  local f g kind name pkg rest want="${*:-core}" miss=0 langs=""
  f="$(_sd_file)"; [ -r "$f" ] || { echo "stand_deps: cannot read $f" >&2; return 2; }
  while read -r g kind name pkg rest; do
    case "$g" in ''|'#'*) continue ;; esac
    case " $want " in *" $g "*) ;; *) continue ;; esac
    case "$kind" in
      cmd) command -v "$name" >/dev/null 2>&1 || { echo "$name (apt: $pkg)"; miss=1; } ;;
      ocrlang)
        if [ -z "$langs" ]; then langs="$(command -v tesseract >/dev/null 2>&1 && tesseract --list-langs 2>&1 | tail -n +2)"; langs="${langs:-none}"; fi
        printf '%s\n' "$langs" | grep -qx "$name" || { echo "tesseract language $name (apt: $pkg)"; miss=1; } ;;
      *) echo "stand_deps: unknown kind '$kind' in $f" >&2; return 2 ;;
    esac
  done <"$f"
  return "$miss"
}

# purpose: True when OCR tests can run here (the cmd and ocrlang items of the file, plus magick).
stand_deps_have_ocr() {
  command -v magick >/dev/null 2>&1 || return 1
  [[ "$(stand_deps_missing core 2>/dev/null)" != *[Tt]esseract* ]]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  out="$(stand_deps_missing "$@")"; rc=$?
  [ -n "$out" ] && { echo "missing stand dependencies:"; echo "$out"; }
  exit "$rc"
fi
