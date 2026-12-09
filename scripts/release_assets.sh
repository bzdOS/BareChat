#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Builds the release asset set from already-built inputs:
#   deb (amd64), rpm (el and suse flavours, x86_64), Arch .pkg.tar.zst (x86_64)
#   from the Linux bundle with the existing build-*.sh recipes; the APKs and the
#   Windows zip are copied under names containing the version; SHA256SUMS lists
#   every asset. No AppImage.
# Then a strings filter runs over every asset (and over the contents of the
# archives: zip/apk members, deb/rpm/pkg payloads) and fails on any line that
# matches a regexp of the --patterns file. The script holds no patterns itself;
# the file is the caller's (one extended regexp per line, blank lines ignored;
# /dev/null = no filter, but the file must exist).
# Any missing input is an error; nothing is skipped.
#
# Usage: scripts/release_assets.sh --version 0.6.0 --linux-bundle <dir> \
#          --apk <file> [--apk <file>...] --windows-zip <file> \
#          [--macos-zip <file>] [--ios-ipa <file>] --patterns <file> --out <dir>
# The macOS zip and the iOS ipa are optional; given, they are copied under names
# with the version, listed in SHA256SUMS and scanned like the other zips.
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY='*' PYTHONDONTWRITEBYTECODE=1
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { echo "release_assets: error: $*" >&2; exit 1; }

VERSION="" BUNDLE="" WINZIP="" MACZIP="" IPA="" PATTERNS="" OUT=""
APKS=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --version) VERSION="${2:-}"; shift 2 ;;
    --linux-bundle) BUNDLE="${2:-}"; shift 2 ;;
    --apk) [ "$#" -ge 2 ] || die "--apk needs a file"; APKS+=("$2"); shift 2 ;;
    --windows-zip) WINZIP="${2:-}"; shift 2 ;;
    --macos-zip) MACZIP="${2:-}"; shift 2 ;;
    --ios-ipa) IPA="${2:-}"; shift 2 ;;
    --patterns) PATTERNS="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    *) die "unknown argument: $1" ;;
  esac
done

[ -n "$VERSION" ] || die "--version is required"
[ -n "$BUNDLE" ] || die "--linux-bundle is required"
[ -n "$WINZIP" ] || die "--windows-zip is required"
[ -n "$PATTERNS" ] || die "--patterns is required"
[ -n "$OUT" ] || die "--out is required"
[ "${#APKS[@]}" -gt 0 ] || die "at least one --apk is required"
[ -d "$BUNDLE" ] || die "linux bundle dir not found: $BUNDLE"
[ -x "$BUNDLE/barechat" ] || die "$BUNDLE/barechat missing or not executable"
[ -f "$WINZIP" ] || die "windows zip not found: $WINZIP"
[ -f "$PATTERNS" ] || die "patterns file not found: $PATTERNS"
[ -z "$MACZIP" ] || [ -f "$MACZIP" ] || die "macos zip not found: $MACZIP"
[ -z "$IPA" ] || [ -f "$IPA" ] || die "ios ipa not found: $IPA"
for a in "${APKS[@]}"; do [ -f "$a" ] || die "apk not found: $a"; done

eval "$(python3 "$REPO_ROOT/scripts/gen_linux_packaging.py" --env --flavor el)"
[ "$VERSION" = "$PKG_VERSION" ] ||
  die "--version $VERSION differs from the packaging schema version $PKG_VERSION (linux/packaging/packages.yaml)"
FULLVER="${PKG_VERSION}-${PKG_RELEASE}"

mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
WORK="$(mktemp -d "$OUT/.work.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
ASSETS=()

# --- packages ----------------------------------------------------------------
DEB="$OUT/barechat_${FULLVER}_amd64.deb"
bash "$REPO_ROOT/scripts/build-deb.sh" "$BUNDLE" amd64 "$FULLVER" "$DEB" || die "build-deb.sh failed"
[ -s "$DEB" ] || die "deb not produced: $DEB"
ASSETS+=("$DEB")

for fl in el suse; do
  d="$WORK/rpm-$fl"; mkdir -p "$d"
  bash "$REPO_ROOT/scripts/build-rpm.sh" "$BUNDLE" x86_64 "$d" "$fl" || die "build-rpm.sh $fl failed"
  n=0
  for f in "$d"/*.rpm; do
    [ -f "$f" ] || break
    cp "$f" "$OUT/"; ASSETS+=("$OUT/$(basename "$f")"); n=$((n + 1))
  done
  [ "$n" -eq 1 ] || die "rpm flavour $fl: expected 1 rpm, got $n"
done

d="$WORK/arch"; mkdir -p "$d"
bash "$REPO_ROOT/scripts/build-arch.sh" "$BUNDLE" x86_64 "$d" || die "build-arch.sh failed"
n=0
for f in "$d"/*.pkg.tar.zst; do
  [ -f "$f" ] || break
  cp "$f" "$OUT/"; ASSETS+=("$OUT/$(basename "$f")"); n=$((n + 1))
done
[ "$n" -eq 1 ] || die "arch: expected 1 package, got $n"

# --- copies under versioned names -------------------------------------------
for a in "${APKS[@]}"; do
  b="$(basename "$a")"
  case "$b" in
    *"$VERSION"*) t="$b" ;;
    *) t="${b%.apk}-$VERSION.apk" ;;
  esac
  cp "$a" "$OUT/$t"; ASSETS+=("$OUT/$t")
done
b="$(basename "$WINZIP")"
case "$b" in
  *"$VERSION"*) t="$b" ;;
  *) t="${b%.zip}-$VERSION.zip" ;;
esac
cp "$WINZIP" "$OUT/$t"; ASSETS+=("$OUT/$t")
for opt in "$MACZIP:zip" "$IPA:ipa"; do
  f="${opt%:*}"; ext="${opt##*:}"
  [ -n "$f" ] || continue
  b="$(basename "$f")"
  case "$b" in
    *"$VERSION"*) t="$b" ;;
    *) t="${b%.$ext}-$VERSION.$ext" ;;
  esac
  cp "$f" "$OUT/$t"; ASSETS+=("$OUT/$t")
done

# --- SHA256SUMS --------------------------------------------------------------
( cd "$OUT" && sha256sum -- "${ASSETS[@]##*/}" > SHA256SUMS )

# --- strings filter ----------------------------------------------------------
grep -v '^$' "$PATTERNS" > "$WORK/patterns" || true
HITS=0
scan_stream() { # <label>; stdin = bytes
  local label="$1" out
  out="$(strings -a | grep -E -f "$WORK/patterns" || true)"
  [ -s "$WORK/patterns" ] || out=""
  if [ -n "$out" ]; then
    echo "release_assets: PRIVATE TEXT in $label:" >&2
    printf '%s\n' "$out" | head -5 | cut -c1-200 >&2
    HITS=$((HITS + 1))
  fi
}
for f in "${ASSETS[@]}"; do
  name="$(basename "$f")"
  scan_stream "$name (raw)" < "$f"
  case "$name" in
    *.apk | *.zip | *.ipa)
      unzip -Z1 "$f" | while IFS= read -r m; do
        case "$m" in */) continue ;; esac
        unzip -p "$f" "$m" | strings -a | sed "s|^|[$m] |"
      done | grep -E -f "$WORK/patterns" > "$WORK/hit" 2>/dev/null || true
      if [ -s "$WORK/patterns" ] && [ -s "$WORK/hit" ]; then
        echo "release_assets: PRIVATE TEXT in members of $name:" >&2; head -5 "$WORK/hit" | cut -c1-200 >&2
        HITS=$((HITS + 1))
      fi ;;
    *.deb) dpkg-deb --fsys-tarfile "$f" | scan_stream "$name (payload)" ;;
    *.pkg.tar.zst) zstd -dc "$f" | scan_stream "$name (payload)" ;;
    *.rpm) docker run --rm -i almalinux:9 rpm2cpio - < "$f" | scan_stream "$name (payload)" ;;
  esac
done
[ "$HITS" -eq 0 ] || die "$HITS asset(s) contain private text; see above (assets left in $OUT, do not publish)"

echo "release assets in $OUT:"
ls -l "$OUT" | sed 1d
