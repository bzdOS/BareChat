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

# The conditions are the ones Flutter's own Windows template uses, because those
# are the macros `flutter build windows` really hands to rc.exe: the four
# FLUTTER_VERSION_* parts and FLUTTER_VERSION. FLUTTER_BUILD_NUMBER/NAME are
# Xcode-only and never reach rc.exe, so an arm guarded by them is always the
# #error arm. Each guard is looked up as a literal `#if defined(<macro>)`, and
# the number guard must name all four parts, or it could pass with one missing.
rc=windows/runner/Runner.rc
for macro in FLUTTER_VERSION_MAJOR FLUTTER_VERSION; do
  guard="$(grep -m1 -F "#if defined($macro)" "$rc" 2>/dev/null | tr -d '\r' || true)"
  if [ -z "$guard" ]; then
    note "FAIL $rc: no '#if defined($macro)' guard found"
    fail=1
    continue
  fi
  if [ "$macro" = FLUTTER_VERSION_MAJOR ]; then
    for part in FLUTTER_VERSION_MINOR FLUTTER_VERSION_PATCH FLUTTER_VERSION_BUILD; do
      case "$guard" in
        *"defined($part)"*) ;;
        *) note "FAIL $rc: the VERSION_AS_NUMBER guard does not test defined($part)"; fail=1 ;;
      esac
    done
  fi
  # The whole #else arm, not its first line: an explanation belongs there and a
  # check that only reads one line would report the comment as the verdict.
  arm="$(awk -v m="$macro" '
    index($0, "#if defined("m")") == 1 {inarm=1; next}
    inarm && /#else/ {else_=1; next}
    inarm && /#endif/ {exit}
    inarm && else_ {print}
  ' "$rc" 2>/dev/null | tr -d '\r' || true)"
  case "$arm" in
    *'#error'*) ;;
    *)
      note "FAIL $rc: the #else arm of '#if defined($macro)' does not #error"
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

# 5+6. iOS project settings, classified by the xcconfig each configuration is
#    based on. Both numbers live in the same file, and which of them may point
#    at Flutter's build settings depends entirely on that base -- so the check
#    classifies before it judges, rather than treating all 18 lines alike.
#
#    awk prints "<line> <base-xcconfig>" for every hardcoded version, walking
#    each XCBuildConfiguration block and remembering the base it declared.
ios_literals() {
  awk '
    /isa = XCBuildConfiguration/ {in_cfg=1; base=""; next}
    in_cfg && /baseConfigurationReference/ {
      if (match($0, /\* [^*]+ \*\//)) {base=substr($0, RSTART+2, RLENGTH-5)}
      next
    }
    in_cfg && $0 ~ /^\t*\};/ {in_cfg=0; base=""; next}
    in_cfg && /^\t*(MARKETING_VERSION|CURRENT_PROJECT_VERSION) = "?\$?[0-9]/ {
      gsub(/^[ \t]+/, "")
      print NR, base
    }
  ' ios/Runner.xcodeproj/project.pbxproj 2>/dev/null || true
}

runner_fails=
ext_warns=
while read -r line base; do
  [ -n "$line" ] || continue
  entry="$line:$base"
  case "$base" in
    *Debug.xcconfig*|*Release.xcconfig*) runner_fails="$runner_fails${runner_fails:+
}$entry" ;;
    *) ext_warns="$ext_warns${ext_warns:+
}$entry" ;;
  esac
done <<< "$(ios_literals)"

# The Runner target's configurations are based on Flutter's Debug/Release.xcconfig,
# which include Generated.xcconfig, where FLUTTER_BUILD_NAME and
# FLUTTER_BUILD_NUMBER come from pubspec. So the version there has a source to
# point at, and a literal is a second truth.
if [ -n "$runner_fails" ]; then
  note "FAIL ios/Runner.xcodeproj/project.pbxproj: the Runner target hardcodes MARKETING_VERSION/CURRENT_PROJECT_VERSION; they must read \$(FLUTTER_BUILD_NAME)/\$(FLUTTER_BUILD_NUMBER)"
  printf '%s\n' "$runner_fails" | sed 's/^/  /' >&2
  fail=1
fi

# The app extensions are reported, not failed, and that line is deliberate. The
# Share and Notification Service configurations are based on Pods-*.xcconfig,
# which CocoaPods regenerates and which does not include Flutter's
# Generated.xcconfig, so FLUTTER_BUILD_NAME is not defined for them: pointing
# their Info.plist at it would ship an EMPTY CFBundleShortVersionString, the
# worst version bug there is, and nothing here could catch it without a Mac build.
# They keep their literals until the extensions get an xcconfig of their own that
# includes Generated.xcconfig. The lines are named on every run so the remainder
# stays visible instead of quietly becoming permanent.
if [ -n "$ext_warns" ]; then
  printf 'WARN version literals still in ios/Runner.xcodeproj/project.pbxproj:\n%s\n' \
    "$ext_warns" >&2
  printf '  These are the app-extension configurations, based on Pods-*.xcconfig,\n' >&2
  printf '  which does not define FLUTTER_BUILD_NAME: referencing it there would\n' >&2
  printf '  leave CFBundleShortVersionString empty. Expected: 12 lines across 6\n' >&2
  printf '  configurations of 2 extensions. A different count means the split moved\n' >&2
  printf '  -- read this before assuming it is fine.\n' >&2
fi

# 7. Info.plist files carry no application version literal today -- they all
#    reference build settings. Checked so that cannot change unnoticed.
#    MinimumOSVersion is a deployment target, not a version, and
#    AppFrameworkInfo.plist describes the embedded Flutter engine rather than the
#    application; both are excluded by name rather than by pattern.
for plist in ios/Runner/Info.plist "ios/BareChat Share/Info.plist"; do
  [ -f "$plist" ] || { note "check_version_consistency: missing $plist"; fail=1; continue; }
  hits="$(awk '
    /MinimumOSVersion/ {next}
    /CFBundleShortVersionString|CFBundleVersion/ {want=1; next}
    want && /<string>/ {
      if ($0 !~ /\$\(/) {print NR": "$0}
      want=0
    }' "$plist" || true)"
  [ -n "$hits" ] || continue
  note "FAIL $plist: CFBundleShortVersionString/CFBundleVersion hold a literal instead of a build setting"
  printf '%s\n' "$hits" | sed 's/^/  /' >&2
  fail=1
done

if [ "$fail" -ne 0 ]; then
  note "check_version_consistency: FAIL -- version literals remain where pubspec should be read"
  exit 1
fi

printf 'check_version_consistency: OK -- no version literal outside %s\n' "$PUBSPEC"
exit 0
