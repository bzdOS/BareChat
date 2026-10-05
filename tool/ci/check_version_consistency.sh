#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# One place decides the version -- pubspec.yaml. Everything else has to take it
# from there, and this is what keeps them honest.
#
# The check is deliberately about the SHAPE of those files rather than about
# comparing numbers: a literal version is the failure itself, so finding one is
# enough and needs no expected value to compare against. That also means a bump
# that forgets a file is caught by the next run of this script, with no
# argument and no state from the run before.
#
#   bash tool/ci/check_version_consistency.sh
#
# Exit 0 when no version literal is left where one can rot; exit 1 with every
# offending file and line named otherwise.

set -uo pipefail

cd "$(dirname "$0")/../.." || exit 1

PUBSPEC=pubspec.yaml
fail=0

note() { printf '%s\n' "$*" >&2; }

# The one value everything else must agree with. Parsed, not grepped into
# oblivion: `version:` also appears under dependencies.
pubspec_version() {
  sed -n 's/^version:[[:space:]]*\([0-9][^[:space:]]*\).*/\1/p' "$PUBSPEC" | head -1
}

# A version literal: three dotted numbers, optionally followed by +build.
version_literal_re='[0-9]+\.[0-9]+\.[0-9]+(\+[0-9]+)?'

if [ ! -f "$PUBSPEC" ]; then
  note "check_version_consistency: no $PUBSPEC in $(pwd)"
  exit 1
fi
have="$(pubspec_version)"
if [ -z "$have" ]; then
  note "check_version_consistency: no top-level version: in $PUBSPEC"
  exit 1
fi
printf 'pubspec version: %s\n' "$have"

reject() { # file, human reason, extended regex
  local file="$1" reason="$2" re="$3" hits
  [ -f "$file" ] || { note "check_version_consistency: missing $file"; fail=1; return; }
  hits="$(grep -nE "$re" "$file" || true)"
  [ -n "$hits" ] || return 0
  note "FAIL $file: $reason"
  printf '%s\n' "$hits" | sed 's/^/  /' >&2
  fail=1
}

# 1. Windows resource: the fallback arm must fail the build, not name a version.
#    rc.exe has no way to read pubspec, so when Flutter's generated defines are
#    missing the honest outcome is a broken build, not a binary that reports the
#    wrong number to Add/Remove Programs.
reject windows/runner/Runner.rc \
  'a #else arm defines a version literal; it must be an #error instead' \
  '^[[:space:]]*#define[[:space:]]+VERSION_AS_(NUMBER|STRING)[[:space:]]+[0-9]'

for macro in FLUTTER_BUILD_NUMBER FLUTTER_BUILD_NAME; do
  # The whole #else arm, not its first line: an explanation belongs there and a
  # check that only reads one line would report the comment as the verdict.
  arm="$(awk -v m="$macro" '
    $0 ~ "#ifdef "m {inarm=1; next}
    inarm && /#else/ {else_=1; next}
    inarm && /#endif/ {exit}
    inarm && else_ {print}
  ' windows/runner/Runner.rc 2>/dev/null | tr -d '\r' || true)"
  case "$arm" in
    *'#error'*) ;;
    *)
      note "FAIL windows/runner/Runner.rc: the #else arm of #ifdef $macro does not #error"
      note "  found: $(printf '%s' "${arm:-<nothing>}" | head -1)"
      fail=1
      ;;
  esac
done

# 2. Linux: the version has to come from pubspec at configure time. The literal
#    it replaces is the only way `barechat --version` can disagree with the
#    package it shipped in.
reject linux/CMakeLists.txt \
  'BARECHAT_VERSION is set from a literal instead of being read from pubspec' \
  'BARECHAT_VERSION="[0-9]'

# 3+4. The Inno Setup script and its README. Both used to carry the number in
#      the command line, which meant the installer version was typed by hand on
#      every build and silently went stale.
reject windows/installer/barechat.iss \
  'a version literal in the /DMyAppVersion usage line; it must be substituted from pubspec' \
  '/DMyAppVersion=[0-9]'

reject windows/README-packaging.md \
  'a version literal in the ISCC example; it must be substituted from pubspec' \
  '/DMyAppVersion=[0-9]'

if [ "$fail" -ne 0 ]; then
  note "check_version_consistency: FAIL -- version literals remain where pubspec should be read"
  exit 1
fi

printf 'check_version_consistency: OK -- no version literal outside %s\n' "$PUBSPEC"
exit 0
