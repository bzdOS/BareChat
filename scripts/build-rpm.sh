#!/usr/bin/env bash

# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
#
# SPDX-License-Identifier: AGPL-3.0-or-later
# Packages an already-built `flutter build linux` bundle into an .rpm.
#
# Usage: scripts/build-rpm.sh <bundle-dir> <x86_64|aarch64> <out-dir> [el|suse]
# Flavor: 4th argument or BARECHAT_RPM_FLAVOR, default el.
# Writes <out-dir>/barechat-<version>-<release><dist>.<arch>.rpm, dist .el9 or
# .suse (packages.yaml rpm_flavors). The spec's `%if suse_version` / `%if
# rhel` branch picks the Requires, so each flavor is built in its own distro
# container (el: almalinux:9, suse: opensuse/leap:15.6, which also installs on
# Tumbleweed); the dist suffix is passed to rpmbuild as %pkg_dist.
#
# The recipe is linux/packaging/generated/barechat.spec (generated from
# linux/packaging/packages.yaml by scripts/gen_linux_packaging.py; this script
# first checks generated = schema). The spec packs the prebuilt bundle, it
# compiles nothing. rpmbuild runs in the flavor's container (derived image with rpm-build added,
# built once: barechat-linux-pkg-rpm:1 for el, barechat-linux-pkg-rpm-suse:1),
# one rpm per arch and flavor;
# BARECHAT_PKG_SPEC=<file> builds from that spec instead (test hook); the
# container is nice/ionice-d and limited to 6g of memory.
set -euo pipefail

if [ "$#" -lt 3 ] || [ "$#" -gt 4 ]; then
  echo "usage: $0 <bundle-dir> <x86_64|aarch64> <out-dir> [el|suse]" >&2
  exit 64
fi
BUNDLE_DIR="$(cd "$1" && pwd)"
ARCH="$2"
FLAVOR="${4:-${BARECHAT_RPM_FLAVOR:-el}}"
mkdir -p "$3"
OUT_DIR="$(cd "$3" && pwd)"
case "$ARCH" in x86_64 | aarch64) ;; *) echo "error: arch must be x86_64 or aarch64" >&2; exit 64 ;; esac
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

if [ ! -x "$BUNDLE_DIR/barechat" ]; then
  echo "error: $BUNDLE_DIR/barechat not found or not executable" >&2
  exit 1
fi
python3 "$REPO_ROOT/scripts/check_bundle_dlopen.py" "$BUNDLE_DIR"
SPEC="$REPO_ROOT/linux/packaging/generated/barechat.spec"
if [ -n "${BARECHAT_PKG_SPEC:-}" ]; then
  # Test hook (scripts/test_build_linux_packages.sh falsification): build
  # from another spec instead of the generated one, without the check.
  echo "warning: using BARECHAT_PKG_SPEC=$BARECHAT_PKG_SPEC, not the generated spec" >&2
  SPEC="$BARECHAT_PKG_SPEC"
else
  python3 "$REPO_ROOT/scripts/gen_linux_packaging.py" --check
fi
eval "$(python3 "$REPO_ROOT/scripts/gen_linux_packaging.py" --env --flavor "$FLAVOR")"
if [ "$FLAVOR" = el ]; then IMAGE=barechat-linux-pkg-rpm:1; else IMAGE="barechat-linux-pkg-rpm-$FLAVOR:1"; fi

# Load gate: no docker build while the host is busy.
LOAD_MAX="${LOAD_MAX:-20}"
for _ in 1 2; do
  load="$(cut -d' ' -f1 /proc/loadavg)"
  if awk -v l="$load" -v m="$LOAD_MAX" 'BEGIN{exit !(l < m)}'; then break; fi
  echo "load $load >= $LOAD_MAX, waiting 30s" >&2
  sleep 30
done
load="$(cut -d' ' -f1 /proc/loadavg)"
if ! awk -v l="$load" -v m="$LOAD_MAX" 'BEGIN{exit !(l < m)}'; then
  echo "error: host load $load >= $LOAD_MAX, run again later" >&2
  exit 75
fi

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
tar --owner=0 --group=0 --numeric-owner -C "$BUNDLE_DIR" -czf "$STAGE/$PKG_BUNDLE_TAR" .
install -m644 "$REPO_ROOT/$PKG_DESKTOP_SRC" "$STAGE/$PKG_DESKTOP_NAME"
install -m644 "$REPO_ROOT/$PKG_ICON_SRC" "$STAGE/$PKG_ICON_NAME"
install -m644 "$SPEC" "$STAGE/barechat.spec"

if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  printf 'FROM %s\nRUN %s\n' "$PKG_RPM_IMAGE" "$PKG_RPM_BUILDDEPS" |
    nice -n19 ionice -c3 docker build --memory 6g -t "$IMAGE" -
fi

nice -n19 ionice -c3 docker run --rm --memory 6g \
  -e ARCH="$ARCH" -e PKG_DIST="$PKG_RPM_DIST" -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  -v "$STAGE:/stage:ro" -v "$OUT_DIR:/out" "$IMAGE" bash -euc '
    top=/build/rpmbuild
    mkdir -p $top/SOURCES
    cp /stage/* $top/SOURCES/
    rpmbuild -bb --target "$ARCH" --define "pkg_dist $PKG_DIST" --define "_topdir $top" /stage/barechat.spec
    cp $top/RPMS/"$ARCH"/*.rpm /out/
    chown "$HOST_UID:$HOST_GID" /out/*.rpm
  '
echo "Built $OUT_DIR/${PKG_NAME}-${PKG_VERSION}-${PKG_RELEASE}${PKG_RPM_DIST}.${ARCH}.rpm"
