#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Release package line: every asset of one release sha, no paid signing.
#
# Usage: scripts/release_packages.sh --version 0.6.0 --sha <sha> --out <dir>
#          [--windows-zip F] [--macos-zip F] [--ios-ipa F] [--unsigned] --patterns F
#
# Nothing is built here and nothing is read from the (never clean) trunk tree.
# The inputs are what autobuild already built for that sha, in
# $BARECHAT_AUTOBUILD_STATE/run-<sha12>/ (default /var/lib/barechat-autobuild):
#   linux-bundle/                       the Linux bundle (barechat, lib/, data/)
#   app-{armeabi-v7a,arm64-v8a,x86_64}-release.apk   with their .mode markers
#   windows/release/*.zip               the Windows zip, when that lane ran
# The APKs must be TAG builds (release cores, all three ABIs): a .mode of
# "check" (the autobuild tick's fast profile, two ABIs) is refused. A missing
# input is an error that names it. Windows, macOS and iOS may also come as files.
#
# --unsigned is a rehearsal without the release key: the same packages, zip and
# SHA256SUMS, the APKs that exist copied as app-<abi>-unsigned.apk (any build
# mode), no green verdict required, and MANIFEST.txt says it is not for publishing.
#
# Steps: sha is an ancestor of the release trunk (BARECHAT_RELEASE_REF, default
# refs/heads/integration/trunk), pubspec at that sha is --version and its build
# number +N is above that of every other v* tag, its autobuild run is green -> inputs present -> glibc floor of the Linux bundle -> APKs re-signed with OUR
# key (zipalign, apksigner sign, apksigner verify --print-certs; the Android
# Debug certificate is refused) -> release_assets.sh (deb, rpm x2, Arch, versioned
# copies, SHA256SUMS, strings filter) -> MANIFEST.txt.
#
# Key: BARECHAT_ANDROID_KEYSTORE (the .jks) and BARECHAT_ANDROID_KEYPASS_FILE (a
# file holding the password; passed to the tools as file:<path>, never as a value
# on a command line or in the environment). BARECHAT_ANDROID_KEY_ALIAS (barechat).
# scripts/make-android-release-key.sh makes both.
# Seams (tests): BARECHAT_REPO (git repo, default this one), RELEASE_ASSETS_SH.
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY='*' PYTHONDONTWRITEBYTECODE=1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO="${BARECHAT_REPO:-$REPO_ROOT}"
STATE="${BARECHAT_AUTOBUILD_STATE:-/var/lib/barechat-autobuild}"
RELEASE_ASSETS="${RELEASE_ASSETS_SH:-$REPO_ROOT/scripts/release_assets.sh}"

die() { echo "release_packages: error: $*" >&2; exit 1; }

VERSION="" SHA="" OUT="" WINZIP="" MACZIP="" IPA="" PATTERNS="" UNSIGNED=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:-}"; shift 2 ;;
    --sha) SHA="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    --windows-zip) WINZIP="${2:-}"; shift 2 ;;
    --macos-zip) MACZIP="${2:-}"; shift 2 ;;
    --ios-ipa) IPA="${2:-}"; shift 2 ;;
    --patterns) PATTERNS="${2:-}"; shift 2 ;;
    --unsigned) UNSIGNED=1; shift ;;
    *) die "unknown argument: $1" ;;
  esac
done
[ -n "$VERSION" ] || die "--version is required"
[ -n "$SHA" ] || die "--sha is required"
[ -n "$OUT" ] || die "--out is required"
[ -n "$PATTERNS" ] || die "--patterns is required: the file of private-text patterns release_assets.sh filters the assets with (scripts/release_assets.sh --help); the filter is never silently off"

# --- the sha and its version -------------------------------------------------
FULL="$(git -C "$REPO" rev-parse --verify -q "$SHA^{commit}")" || die "sha $SHA is not a commit of $REPO"
REF="${BARECHAT_RELEASE_REF:-refs/heads/integration/trunk}"
git -C "$REPO" merge-base --is-ancestor "$FULL" "$REF" ||
  die "sha $FULL is not an ancestor of $REF"
PUBVER="$(git -C "$REPO" show "$FULL:pubspec.yaml" | sed -n 's/^version:[[:space:]]*\([^+[:space:]]*\).*/\1/p' | head -n1)"
[ "$PUBVER" = "$VERSION" ] || die "pubspec.yaml at $FULL has version '${PUBVER:-none}', not $VERSION"

# --- the build number never goes back ----------------------------------------
# Android orders installs by versionCode, which comes from +N: a new version that
# restarts N is refused over the installed one. Every v* tag counts, whatever its
# version name, so the floor is the highest number ever released.
build_of() { git -C "$REPO" show "$1:pubspec.yaml" 2>/dev/null | sed -n 's/^version:[[:space:]]*[0-9.]*+\([0-9][0-9]*\).*/\1/p' | head -1; }
BUILD="$(build_of "$FULL")"
[ -n "$BUILD" ] || die "pubspec of $FULL has no +N build number"
TOP=0 TOPTAG=""
while read -r t; do
  [ -n "$t" ] && [ "$t" != "v$VERSION" ] || continue
  n="$(build_of "refs/tags/$t")"
  [ -n "$n" ] || continue
  if [ "$n" -gt "$TOP" ]; then TOP="$n" TOPTAG="$t"; fi
done < <(git -C "$REPO" tag -l 'v[0-9]*')
[ "$BUILD" -gt "$TOP" ] ||
  die "build number +$BUILD is not above +$TOP of $TOPTAG: an installed app would refuse the update"

# --- the autobuild verdict of that sha ---------------------------------------
RUN="$STATE/run-${FULL:0:12}"
[ -d "$RUN" ] || die "no autobuild run directory for ${FULL:0:12}: $RUN"
verdict_problem() { # why the run is not green, nothing when it is
  local v="$RUN/verdict3" lane
  [ -f "$v" ] || { echo "no verdict3 in $RUN"; return; }
  [ "$(cat "$RUN/SHA" 2>/dev/null)" = "$FULL" ] || { echo "$RUN/SHA is not $FULL"; return; }
  for lane in ANDROID LINUX WINDOWS HEADLESS; do
    grep -q "^$lane OK " "$v" || { echo "no '$lane OK' line in $v"; return; }
  done
  awk 'NF && $2 != "OK" { print "not green: " $1 " " $2; exit }' "$v"
}
WHY="$(verdict_problem)"
[ -z "$WHY" ] || [ -n "$UNSIGNED" ] || die "autobuild run of ${FULL:0:12} is not green: $WHY"

if [ -z "$UNSIGNED" ]; then
# --- the key (checked before any work) ---------------------------------------
KS="${BARECHAT_ANDROID_KEYSTORE:-}"
KPF="${BARECHAT_ANDROID_KEYPASS_FILE:-}"
ALIAS="${BARECHAT_ANDROID_KEY_ALIAS:-barechat}"
[ -n "$KS" ] || die "BARECHAT_ANDROID_KEYSTORE is not set (the release keystore; see scripts/make-android-release-key.sh)"
[ -n "$KPF" ] || die "BARECHAT_ANDROID_KEYPASS_FILE is not set (a file holding the keystore password)"
[ -f "$KS" ] || die "keystore not found: $KS"
[ -s "$KPF" ] || die "key password file missing or empty: $KPF"

find_tool() { # name -> path on stdout
  local t="$1" p
  if p="$(command -v "$t" 2>/dev/null)"; then printf '%s' "$p"; return 0; fi
  if [ -n "${ANDROID_HOME:-}" ]; then
    p="$(ls -d "$ANDROID_HOME"/build-tools/*/"$t" 2>/dev/null | sort -V | tail -1)"
    [ -n "$p" ] && { printf '%s' "$p"; return 0; }
  fi
  return 1
}
APKSIGNER="$(find_tool apksigner)" || die "apksigner not found (PATH or \$ANDROID_HOME/build-tools)"
ZIPALIGN="$(find_tool zipalign)" || die "zipalign not found (PATH or \$ANDROID_HOME/build-tools)"
fi

# --- the autobuild artifacts of that sha -------------------------------------
BUNDLE="$RUN/linux-bundle"
[ -x "$BUNDLE/barechat" ] || die "Linux bundle missing: $BUNDLE/barechat"
APKS=()
for abi in armeabi-v7a arm64-v8a x86_64; do
  a="$RUN/app-$abi-release.apk"
  if [ -n "$UNSIGNED" ]; then
    [ ! -f "$a" ] || APKS+=("$a")
    continue
  fi
  [ -f "$a" ] || die "release APK missing: $a (a tag-mode build builds all three ABIs; the check-mode tick builds two)"
  m="$(cat "$a.mode" 2>/dev/null || true)"
  [ "$m" = tag ] || die "APK $a has build mode '${m:-unknown}', not tag: not a release build"
  APKS+=("$a")
done
# An APK that the build called "Built" can still lack lib/<abi>/libapp.so (the Dart snapshot) or the
# Rust core: it installs, starts and dies at once ("VM snapshot invalid"). 12.12: the arm64 and
# x86_64 APKs of a tag run were such, and signing would have made them look like a release.
[ "${#APKS[@]}" -gt 0 ] || die "release APK missing: no app-<abi>-release.apk in $RUN"
python3 "$REPO_ROOT/scripts/check_apk_core.py" "${APKS[@]}" >&2 ||
  die "a release APK lacks lib/<abi>/libbarechat_core.so or lib/<abi>/libapp.so (MISSING line above): not a startable build"
if [ -z "$WINZIP" ]; then
  shopt -s nullglob; wz=("$RUN"/windows/release/*.zip); shopt -u nullglob
  [ "${#wz[@]}" -eq 1 ] || die "Windows zip missing: no single $RUN/windows/release/*.zip (pass --windows-zip)"
  WINZIP="${wz[0]}"
fi
[ -f "$WINZIP" ] || die "Windows zip missing: $WINZIP"
[ -z "$MACZIP" ] || [ -f "$MACZIP" ] || die "macOS zip missing: $MACZIP"
[ -z "$IPA" ] || [ -f "$IPA" ] || die "iOS ipa missing: $IPA"
[ -e "$PATTERNS" ] || die "patterns file not found: $PATTERNS"

python3 "$REPO_ROOT/scripts/check_glibc_floor.py" "$BUNDLE" || die "Linux bundle fails the glibc floor (built outside the oldest-glibc container?)"

# --- re-sign the APKs with our key -------------------------------------------
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d "$OUT/.rp.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
if [ -n "$UNSIGNED" ]; then
  SIGNED=()
  for a in "${APKS[@]}"; do
    n="$(basename "$a" -release.apk)-unsigned.apk"
    cp "$a" "$WORK/$n"
    SIGNED+=("$WORK/$n")
  done
else
# apksigner reads "file:<path>" as consecutive lines of one stream, so the one-line password file
# (make-android-release-key.sh) serves the keystore password but then hits EOF for the key password.
# Two private copies, one per option, in $WORK (0600, removed by the trap); the password is only
# ever in files, never in argv or the environment.
( umask 077; cp "$KPF" "$WORK/storepass"; cp "$KPF" "$WORK/keypass" )
SIGNED=()
for a in "${APKS[@]}"; do
  n="$(basename "$a")"
  "$ZIPALIGN" -f -p 4 "$a" "$WORK/aligned-$n" || die "zipalign failed for $n"
  "$APKSIGNER" sign --ks "$KS" --ks-key-alias "$ALIAS" --ks-pass "file:$WORK/storepass" --key-pass "file:$WORK/keypass" \
    --out "$WORK/$n" "$WORK/aligned-$n" || die "apksigner sign failed for $n"
  rm -f "$WORK/aligned-$n" "$WORK/$n.idsig"
  certs="$("$APKSIGNER" verify --print-certs "$WORK/$n")" || die "apksigner verify failed for $n"
  case "$certs" in
    *"Android Debug"*) die "$n is signed with the Android Debug certificate" ;;
  esac
  [ -n "$certs" ] || die "apksigner verify printed no certificate for $n"
  SIGNED+=("$WORK/$n")
done
fi

# --- the asset set -----------------------------------------------------------
ARGS=(--version "$VERSION" --linux-bundle "$BUNDLE" --windows-zip "$WINZIP" --patterns "$PATTERNS" --out "$OUT")
for s in "${SIGNED[@]}"; do ARGS+=(--apk "$s"); done
[ -z "$MACZIP" ] || ARGS+=(--macos-zip "$MACZIP")
[ -z "$IPA" ] || ARGS+=(--ios-ipa "$IPA")
bash "$RELEASE_ASSETS" "${ARGS[@]}" || die "release_assets.sh failed"
[ -s "$OUT/SHA256SUMS" ] || die "release_assets.sh wrote no SHA256SUMS"

{
  [ -z "$UNSIGNED" ] || echo "REHEARSAL, NOT FOR PUBLISHING: the APKs are not signed with the release key${WHY:+; $WHY}"
  echo "BareChat release $VERSION"
  echo "sha: $FULL"
  echo "version: $VERSION (pubspec at that sha)"
  echo "source run: $RUN"
  echo "built_by: release_packages.sh on $(hostname)"
  echo "builders: linux bundle and APKs from autobuild run; deb/rpm/arch by build-*.sh here; windows zip: $WINZIP; macos zip: ${MACZIP:-none}; ios ipa: ${IPA:-none}"
  if [ -n "$UNSIGNED" ]; then echo "apk signing: none by the release key (rehearsal)"
  else echo "apk signing: our key ($ALIAS), verified not the Android Debug certificate"; fi
  echo "assets (sha256):"
  sed 's/^/  /' "$OUT/SHA256SUMS"
} > "$OUT/MANIFEST.txt"
echo "release_packages: OK, $OUT/MANIFEST.txt"
