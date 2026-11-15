#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# REQ-PLAT-011 ("Debian packages: verify .deb builds are published for both
# x86_64 and aarch64"): packages an already-built `flutter build linux`
# bundle into a real, installable Debian .deb.
#
# Usage: scripts/build-deb.sh <bundle-dir> <deb-arch: amd64|arm64> <version> <output.deb>
#
# BareChat's own Linux build already RPATH-bundles its shared libraries next
# to the executable ($ORIGIN/lib, see linux/CMakeLists.txt — REQ-PLAT-010),
# so this is a simple "install the whole bundle under /usr/lib/barechat,
# symlink the binary onto PATH" layout (the same shape most other
# bundled-app .debs use, e.g. VS Code's or Discord's) rather than an
# FHS-split package — nothing here needs the system linker to resolve
# BareChat's own libraries. `$ORIGIN` is resolved by the dynamic linker from
# the executable's real (symlink-resolved) path, so invoking BareChat via
# the /usr/bin symlink still finds ../lib next to the real binary.
#
# Depends: is computed for real via dpkg-shlibdeps against the actual
# installed binary's ELF NEEDED entries, not hand-guessed package names
# (which drift across Ubuntu/Debian releases — e.g. libssl1.1 vs libssl3,
# libjsoncpp1 vs libjsoncpp25).
set -euo pipefail

if [ "$#" -ne 4 ]; then
  echo "usage: $0 <bundle-dir> <deb-arch: amd64|arm64> <version> <output.deb>" >&2
  exit 64
fi

BUNDLE_DIR="$1"
DEB_ARCH="$2"
VERSION="$3"
OUT_DEB="$4"
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ ! -x "$BUNDLE_DIR/barechat" ]; then
  echo "error: $BUNDLE_DIR/barechat not found or not executable (run 'flutter build linux' first)" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PKGROOT="$WORK/pkgroot"
INSTALL_DIR="$PKGROOT/usr/lib/barechat"
install -d "$INSTALL_DIR" "$PKGROOT/usr/bin" "$PKGROOT/usr/share/applications" "$PKGROOT/DEBIAN"

cp -r "$BUNDLE_DIR"/. "$INSTALL_DIR/"
ln -s ../lib/barechat/barechat "$PKGROOT/usr/bin/barechat"

install -Dm644 "$REPO_ROOT/linux/packaging/barechat.desktop" \
  "$PKGROOT/usr/share/applications/barechat.desktop"

for size in 16 32 64 128 256 512; do
  install -Dm644 "$REPO_ROOT/macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_${size}.png" \
    "$PKGROOT/usr/share/icons/hicolor/${size}x${size}/apps/barechat.png"
done

# `dpkg-shlibdeps` refuses to run at all without a debian/control it can
# read a package name from (verified: `dpkg-shlibdeps: error: cannot read
# debian/control` without one) — write a throwaway one, used only for that
# sanity check, then remove the whole debian/ directory again before
# building so it never ends up shipped inside the package itself.
DEPENDS=""
if command -v dpkg-shlibdeps >/dev/null 2>&1; then
  install -d "$PKGROOT/debian"
  {
    echo "Source: barechat"
    echo "Priority: optional"
    echo "Maintainer: BareChat <noreply@barechat.im>"
    echo
    echo "Package: barechat"
    echo "Architecture: ${DEB_ARCH}"
    echo "Description: Secure, decentralized Matrix chat client"
  } > "$PKGROOT/debian/control"
  # The many "$ORIGIN ... could not be identified"/"cannot find library
  # lib*_plugin.so" warnings below are expected and harmless: those are
  # BareChat's own bundled Flutter plugin libraries (private, loaded via
  # RPATH, not owned by any distro package), not missing system
  # dependencies — dpkg-shlibdeps still correctly resolves every *system*
  # library (GTK, cairo, pango, glib, atk, ...) into shlibs:Depends below.
  # Inspect the main binary AND every ELF shared object under lib/: the
  # Flutter plugins (audioplayers -> libgstapp/libgstreamer, secure storage ->
  # libsecret, ...) carry system dependencies the main binary does not name,
  # and a package without them installs fine but dies at start-up with
  # "error while loading shared libraries". `-l` points at the bundled lib/
  # so libraries shipped inside the package itself (libflutter_linux_gtk.so,
  # libonnxruntime.so, ...) are not turned into package requirements.
  #
  # libdartjni.so is deliberately NOT passed: it NEEDs libjvm.so (a JRE) and
  # would add a JRE to Depends. It belongs to the transitive package:jni, and
  # no BareChat Dart code imports package:jni, so nothing dlopens it at run
  # time. It stays in the package (removing it needs proof nothing loads it);
  # it is only left out of the dependency scan.
  SHLIBS_ARGS=(-e "usr/lib/barechat/barechat")
  while IFS= read -r so; do
    case "$so" in
      */libdartjni.so) continue ;;
    esac
    if head -c 4 "$so" 2>/dev/null | grep -q 'ELF'; then
      SHLIBS_ARGS+=(-e "${so#"$PKGROOT"/}")
    fi
  done < <(find "$INSTALL_DIR/lib" -type f -name '*.so*' 2>/dev/null | sort)
  SHLIBS_OUT="$(cd "$PKGROOT" && dpkg-shlibdeps -O --ignore-missing-info \
    -l"usr/lib/barechat/lib" "${SHLIBS_ARGS[@]}" 2>/dev/null || true)"
  DEPENDS="$(printf '%s\n' "$SHLIBS_OUT" | sed -n 's/^shlibs:Depends=//p')"
  rm -rf "$PKGROOT/debian"
fi

{
  echo "Package: barechat"
  echo "Version: ${VERSION}"
  echo "Section: net"
  echo "Priority: optional"
  echo "Architecture: ${DEB_ARCH}"
  if [ -n "$DEPENDS" ]; then
    echo "Depends: ${DEPENDS}"
  fi
  echo "Maintainer: BareChat <noreply@barechat.im>"
  echo "Homepage: https://github.com/barechat/barechat"
  echo "Description: Secure, decentralized Matrix chat client"
  echo " BareChat is a Matrix chat client built on matrix-rust-sdk, communicating"
  echo " with the Matrix protocol directly over dart:ffi with no web/Electron layer."
} > "$PKGROOT/DEBIAN/control"

mkdir -p "$(dirname "$OUT_DEB")"
dpkg-deb --build --root-owner-group "$PKGROOT" "$OUT_DEB"
echo "Built $OUT_DEB"
dpkg-deb --info "$OUT_DEB"
