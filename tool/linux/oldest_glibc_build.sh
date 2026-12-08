#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Build the Linux x86_64 bundle inside an AlmaLinux 9 container (glibc 2.34), so it
# runs on the oldest target distros, then check the glibc floor of the result.
#
#   tool/linux/oldest_glibc_build.sh build <out-dir>
#
# Exit codes: 3 = refused to start (tracked files differ from HEAD, or load average
# >= 20); otherwise the exit code of the build, then of scripts/check_glibc_floor.py.
# Host locations come from the environment, never from this file:
#   BARECHAT_PKG_ROOT          work root; everything written lives under it:
#                              src/ (copy of the tracked files, build/ and .dart_tool/
#                              kept between runs), cargo-target/, cargo-home/, build.log
#   BARECHAT_AUTOBUILD_ENV     env file holding the pinned BARECHAT_ONNX_*/WEBRTC_* lines
#   BARECHAT_FLUTTER_LOCK_DIR  directory of the flutter-build-{1,2,3}.lock files shared
#                              with the other builds of this host
#   FLUTTER_ROOT (/opt/flutter), PUB_CACHE, RUSTUP_HOME, CARGO_HOME as usual.
# The repo, flutter's sources, the core store, CARGO_HOME and RUSTUP_HOME are never
# written to (flutter's bin/cache is, under the shared lock).
set -euo pipefail
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY='*' PYTHONDONTWRITEBYTECODE=1

REPO="${OGB_REPO:-$(git -C "$(dirname "$0")" rev-parse --show-toplevel)}"
ROOT="${BARECHAT_PKG_ROOT:?set BARECHAT_PKG_ROOT to the work root}"
SRC="$ROOT/src"
CARGO_TARGET="$ROOT/cargo-target"
CARGO_HOME_DIR="$ROOT/cargo-home"
RUSTC_VER_FILE="$REPO/scripts/core-rustc-version"
TOOLCHAIN="${RUSTUP_HOME:-$HOME/.rustup}/toolchains/1.96.0-x86_64-unknown-linux-gnu"
FLUTTER="${FLUTTER_ROOT:-/opt/flutter}"
PUB="${PUB_CACHE:?set PUB_CACHE}"
STATE="${BARECHAT_FLUTTER_LOCK_DIR:?set BARECHAT_FLUTTER_LOCK_DIR to the shared flutter lock dir}"
ENVFILE="${BARECHAT_AUTOBUILD_ENV:?set BARECHAT_AUTOBUILD_ENV to the pinned archives env file}"
WORK=/work/barechat
MAX_LOAD="${OGB_MAX_LOAD:-20}"

die() { printf '%s\n' "$1" >&2; exit "${2:-1}"; }

[ "${1:-}" = build ] && [ "$#" -eq 2 ] || die "usage: $0 build <out-dir>" 2
OUT="$2"
case "$(realpath -m "$OUT")/" in "$ROOT"/?*/) ;; *) die "refused: <out-dir> must be inside $ROOT" 2 ;; esac

# --- refusals (exit 3) ---
git -C "$REPO" diff --quiet HEAD || die "refused: tracked files in $REPO differ from HEAD" 3
load="$(cut -d' ' -f1 /proc/loadavg)"
awk -v l="$load" -v m="$MAX_LOAD" 'BEGIN{exit !(l+0 >= m+0)}' && die "refused: 1-minute load average $load >= $MAX_LOAD" 3

# --- image: tag follows the Dockerfile content ---
DOCKERFILE_DIR="$REPO/linux/packaging/builder"
IMAGE="barechat-builder:alma9-$(sha256sum "$DOCKERFILE_DIR/Dockerfile" | cut -c1-12)"
mkdir -p "$ROOT"
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
  echo "building image $IMAGE"
  docker build -t "$IMAGE" "$DOCKERFILE_DIR"
fi

# --- sources: tracked files only, on top of the previous copy ---
mkdir -p "$SRC"
git -C "$REPO" ls-files > "$ROOT/tracked.new"
# rsync --delete with --files-from only prunes inside listed directories and would never
# remove build/ or .dart_tool/ exclusions reliably, so files that were tracked last time
# and are not now are removed explicitly; untracked things in SRC (build/, .dart_tool/,
# .barechat-build-tree, the target symlink) are never touched.
if [ -f "$ROOT/tracked.prev" ]; then
  comm -23 <(sort "$ROOT/tracked.prev") <(sort "$ROOT/tracked.new") | while IFS= read -r f; do
    rm -f -- "$SRC/$f"
  done
fi
rsync -a --files-from="$ROOT/tracked.new" "$REPO/" "$SRC/"
mv "$ROOT/tracked.new" "$ROOT/tracked.prev"
touch "$SRC/.barechat-build-tree"   # build_guard.sh marker; untracked, lives only in the copy
mkdir -p "$CARGO_TARGET"
# linux/CMakeLists.txt takes the core from native/barechat_core/target/release; point it
# at the out-of-tree cargo target instead of editing CMake.
ln -sfn "$CARGO_TARGET" "$SRC/native/barechat_core/target"

# --- cargo home seeded once from the host registry (read only copy) ---
if [ ! -d "$CARGO_HOME_DIR/registry" ]; then
  mkdir -p "$CARGO_HOME_DIR"
  cp -a "${CARGO_HOME:-$HOME/.cargo}/registry" "$CARGO_HOME_DIR/registry"
fi
want_rustc="$(cat "$RUSTC_VER_FILE")"
have_rustc="$("$TOOLCHAIN/bin/rustc" --version)"
[ "$want_rustc" = "$have_rustc" ] || die "toolchain mismatch: scripts/core-rustc-version says '$want_rustc', $TOOLCHAIN is '$have_rustc'"

# --- pinned archives: ONLY the four BARECHAT_ONNX_/BARECHAT_WEBRTC_ lines of the env file ---
eval "$(grep -E '^BARECHAT_(ONNX|WEBRTC)_(ARCHIVE|SHA256)=' "$ENVFILE" | sed 's/^/export /')"
for v in BARECHAT_ONNX_ARCHIVE BARECHAT_ONNX_SHA256 BARECHAT_WEBRTC_ARCHIVE BARECHAT_WEBRTC_SHA256; do
  [ -n "${!v:-}" ] || die "$v missing in $ENVFILE"
done

# --- git inside the container: the copy has no .git, so use the repo's (read only) ---
GITDIR="$(git -C "$REPO" rev-parse --absolute-git-dir)"
GITCOMMON="$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)"
# A .git file in the copy, not GIT_DIR in the environment: flutter runs git in its own
# SDK checkout to learn its version, and a global GIT_DIR made that 0.0.0-unknown.
printf 'gitdir: %s\n' "$GITDIR" > "$SRC/.git"

# --- flutter lock: the same flock files push_build.sh's flutter_lock uses, all slots ---
exec 201>"$STATE/flutter-build-1.lock" 202>"$STATE/flutter-build-2.lock" 203>"$STATE/flutter-build-3.lock"
flock -w 7200 201 && flock -w 7200 202 && flock -w 7200 203 || die "could not take the flutter locks"

t0=$(date +%s)
set +e
nice -n19 ionice -c3 docker run --rm --memory 6g --cpus 6 \
  -v "$SRC":"$WORK" -w "$WORK" \
  -v "$FLUTTER":"$FLUTTER" \
  -v "$PUB":"$PUB" \
  -v "$TOOLCHAIN":"$TOOLCHAIN":ro \
  -v "$CARGO_TARGET":"$CARGO_TARGET" -v "$CARGO_HOME_DIR":"$CARGO_HOME_DIR" \
  -v "$(dirname "$BARECHAT_ONNX_ARCHIVE")":"$(dirname "$BARECHAT_ONNX_ARCHIVE")":ro \
  -v "$(dirname "$BARECHAT_WEBRTC_ARCHIVE")":"$(dirname "$BARECHAT_WEBRTC_ARCHIVE")":ro \
  -v "$GITCOMMON":"$GITCOMMON":ro \
  -e GIT_CONFIG_COUNT=1 -e GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0='*' \
  -e PATH="$FLUTTER/bin:$TOOLCHAIN/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
  -e PUB_CACHE="$PUB" -e CARGO_HOME="$CARGO_HOME_DIR" -e CARGO_TARGET_DIR="$CARGO_TARGET" \
  -e CARGO_BUILD_JOBS=6 -e CARGO_NET_OFFLINE=true -e RUSTUP_TOOLCHAIN= \
  -e BARECHAT_CORE_BUILD_FROM_SOURCE=1 \
  -e BARECHAT_ONNX_ARCHIVE -e BARECHAT_ONNX_SHA256 -e BARECHAT_WEBRTC_ARCHIVE -e BARECHAT_WEBRTC_SHA256 \
  -e FLUTTER_SUPPRESS_ANALYTICS=true -e CI=true \
  "$IMAGE" nice -n19 bash tool/linux/build.sh build
rc=$?
set -e
echo "container build rc=$rc seconds=$(( $(date +%s) - t0 ))"
[ "$rc" -eq 0 ] || exit "$rc"

# --- verified bundle out, then the floor check decides the exit code ---
rm -rf "$OUT"
mkdir -p "$OUT"
rsync -a "$SRC/build/linux/x64/release/bundle/" "$OUT/"
python3 "$REPO/scripts/check_glibc_floor.py" "$OUT"
