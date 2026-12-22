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
# Depends: and Recommends: come from the one schema (linux/packaging/packages.yaml
# `requires` deb column and `dlopen` section) through the generated deb.env, NOT
# from dpkg-shlibdeps on the build host: a t64-era host writes ...t64 names
# that Debian 12 / Ubuntu 22.04 cannot install. The old names are satisfied by
# the t64 packages' Provides on later releases.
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

# Package name, metadata and install layout come from the one schema
# (linux/packaging/packages.yaml) through the generator's deb.env. Assigned
# first so that a failing generator stops the script.
deb_env="$(python3 "$REPO_ROOT/scripts/gen_linux_packaging.py" --print deb.env)"
eval "$deb_env"

# START_DEB_PKG_PRUNE
# purpose: When the .deb is written into a per-build package directory
#   <store>/<sha>-pkg, keep only that directory and the candidate revisions,
#   and drop the older <sha>-pkg directories in the same store.
# intent: A store otherwise grows one package directory per build forever; the
#   revision just built is the one anything will use next, and a candidate named
#   in PB_BUNDLES_CANDIDATES must survive a newer build.
# context: <store>/<sha>-pkg is the layout the Linux recipe writes
#   (BARECHAT_DEB_OUT). An output .deb anywhere else (CI, `build-deb.sh ...
#   out.deb`) prunes nothing. Only plain directories shaped <8 hex>-pkg that
#   hold at least one .deb are removed; everything else is named and left alone.
#   PB_BUNDLES_CANDIDATES is the variable the bundles cleanup reads too, space
#   or colon separated, sha8 or full sha.
prune_pkg_store() {
  local out_dir store base cands c name sha keep
  out_dir="$(cd "$(dirname -- "$OUT_DEB")" 2>/dev/null && pwd -P)" || return 0
  base="${out_dir##*/}"
  case "$base" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]-pkg) ;;
    *) return 0 ;;
  esac
  store="${out_dir%/*}"
  cands="${PB_BUNDLES_CANDIDATES:-}"
  cands="${cands//:/ }"
  for entry in "$store"/*-pkg; do
    [ -e "$entry" ] || continue
    name="${entry##*/}"
    if [ "$name" = "$base" ]; then
      printf 'pkg: keep %s (just built)\n' "$name"
      continue
    fi
    sha="${name%-pkg}"
    case "$sha" in
      [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;;
      *) continue ;;
    esac
    if [ ! -d "$entry" ] || [ -L "$entry" ]; then
      printf 'pkg: keep %s (not a plain directory)\n' "$name"
      continue
    fi
    keep=
    for c in $cands; do
      [ "${c:0:8}" = "$sha" ] && keep=candidate
    done
    if [ -n "$keep" ]; then
      printf 'pkg: keep %s (candidate)\n' "$name"
      continue
    fi
    if [ -z "$(find "$entry" -maxdepth 1 -type f -name '*.deb' -print -quit 2>/dev/null)" ]; then
      printf 'pkg: keep %s (no .deb inside)\n' "$name"
      continue
    fi
    if rm -rf -- "${store:?}/${name:?}" 2>/dev/null; then
      printf 'pkg: removed %s\n' "$name"
    else
      printf 'pkg: keep %s (remove failed)\n' "$name"
    fi
  done
  return 0
}
# END_DEB_PKG_PRUNE

if [ ! -x "$BUNDLE_DIR/barechat" ]; then
  echo "error: $BUNDLE_DIR/barechat not found or not executable (run 'flutter build linux' first)" >&2
  exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PKGROOT="$WORK/pkgroot"
INSTALL_DIR="$PKGROOT$DEB_INSTALL_DIR"
install -d "$INSTALL_DIR" "$PKGROOT$(dirname "$DEB_BIN_SYMLINK")" "$PKGROOT/DEBIAN"

cp -r "$BUNDLE_DIR"/. "$INSTALL_DIR/"
ln -s "$DEB_BIN_TARGET" "$PKGROOT$DEB_BIN_SYMLINK"

install -Dm644 "$REPO_ROOT/$DEB_DESKTOP_SRC" "$PKGROOT$DEB_DESKTOP_DEST"
install -Dm644 "$REPO_ROOT/$DEB_ICON_SRC" "$PKGROOT$DEB_ICON_DEST"

# Refuse to package a bundle that dlopen()s a library the schema does not know.
python3 "$REPO_ROOT/scripts/check_bundle_dlopen.py" "$BUNDLE_DIR"

{
  echo "Package: ${DEB_NAME}"
  echo "Version: ${VERSION}"
  echo "Section: net"
  echo "Priority: optional"
  echo "Architecture: ${DEB_ARCH}"
  echo "Depends: ${DEB_DEPENDS}"
  if [ -n "$DEB_RECOMMENDS" ]; then
    echo "Recommends: ${DEB_RECOMMENDS}"
  fi
  echo "Maintainer: ${DEB_MAINTAINER}"
  echo "Homepage: ${DEB_HOMEPAGE}"
  echo "Description: ${DEB_SUMMARY}"
  # Long description: each line indented by one space, empty line as " .".
  printf '%s\n' "$DEB_DESCRIPTION" | sed -e 's/^$/./' -e 's/^/ /'
} > "$PKGROOT/DEBIAN/control"

mkdir -p "$(dirname "$OUT_DEB")"
dpkg-deb --build --root-owner-group "$PKGROOT" "$OUT_DEB"
echo "Built $OUT_DEB"
dpkg-deb --info "$OUT_DEB"
prune_pkg_store
