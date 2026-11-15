#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Producer recipe: build the Rust core once per (source id, rust target) and put
# the finished library in a shared store, so Flutter builds can take it ready.
#
#   scripts/build-core.sh <rust-target> [--candidate] [--allow-dirty]
#
# Store layout (per target, so pruning is per target):
#   <store>/core/<target>/<source-id>/{libbarechat_core.so|barechat_core.dll|...,MANIFEST}
#   <store>/core/<target>/latest     -> <source-id>   (build WITHOUT --candidate;
#                                        with it, only if there is no latest yet)
#   <store>/core/<target>/candidate  -> <source-id>   (only with --candidate)
# A --candidate build (a branch's core) never moves latest (master's core), so
# the two ids sit in the store side by side.
# The candidate is a second symlink beside `latest` (not a flag inside MANIFEST):
# it survives rebuilds that are not candidates, and prune can see it by name.
# Prune keeps exactly the ids latest and candidate point at.
#
# Environment:
#   BARECHAT_CORE_TARGET_DIR  cargo target dir (default <repo>/../barechat-core/target)
#   BARECHAT_CORE_STORE       store            (default <repo>/../barechat-core/store)
#   BARECHAT_MIN_FREE_GB      free-space floor, default 25 (scripts/build_guard.sh)
#   BARECHAT_ALLOW_TASK_TREE_BUILD=1  build outside the marked build tree
#   ANDROID_NDK_HOME | ANDROID_HOME (+ BARECHAT_CORE_NDK_VERSION) for *-linux-android*
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/scripts/build_guard.sh"
BG_CORE_BUNDLE_HEADER='# BareChat core library — provenance'

die() { printf 'build-core: %s\n' "$*" >&2; exit 1; }

TARGET="" CANDIDATE="" ALLOW_DIRTY=""
for a in "$@"; do
  case "$a" in
    --candidate) CANDIDATE=1;;
    --allow-dirty) ALLOW_DIRTY=1;;
    -*) die "неизвестный флаг $a";;
    *) [ -z "$TARGET" ] || die "цель задана дважды"; TARGET="$a";;
  esac
done
[ -n "$TARGET" ] || die "usage: build-core.sh <rust-target> [--candidate] [--allow-dirty]"
case "$TARGET" in *[!A-Za-z0-9_-]*|'') die "недопустимая цель $TARGET";; esac

bg_require_build_tree "$ROOT" || exit 1

TARGET_DIR="${BARECHAT_CORE_TARGET_DIR:-$ROOT/../barechat-core/target}"
STORE="${BARECHAT_CORE_STORE:-$ROOT/../barechat-core/store}"
bg_require_free_space "$STORE" || exit 1
bg_require_free_space "$TARGET_DIR" || exit 1

# --- dirty tree -------------------------------------------------------------
COMMIT="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null)" || die "не git-дерево"
if [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
  [ -n "$ALLOW_DIRTY" ] || die "дерево грязное; закоммитьте или передайте --allow-dirty"
  COMMIT="$COMMIT-dirty"
fi

# `git status --porcelain` does not list IGNORED files, but core_source_id.cmake
# hashes them: an ignored file under the source trees would change the id of a
# "clean" tree. Refuse (without --allow-dirty) on any ignored path other than
# target/ directories and the junk the id skips (*.orig, .DS_Store).
IGN="$(git -C "$ROOT" status --porcelain --ignored -- native/barechat_core native/ffi-core native/vendor \
  | grep '^!! ' | grep -Ev '(^|/)target/?$|/target/|\.orig$|(^|/)\.DS_Store$' || true)"
if [ -n "$IGN" ] && [ -z "$ALLOW_DIRTY" ]; then
  printf '%s\n' "$IGN" >&2
  die "под деревьями исходников ядра есть игнорируемые git файлы; они входят в source id, удалите их или передайте --allow-dirty"
fi

SOURCE_ID="$(cmake -DROOT="$ROOT" -P "$ROOT/native/core_source_id.cmake" | sed -n 's/^core-source-id \([0-9a-f]\{64\}\)$/\1/p')"
[ -n "$SOURCE_ID" ] || die "не удалось получить source id"

case "$TARGET" in
  *-windows-*|*-pc-windows-*) LIB=barechat_core.dll;;
  *-apple-*) LIB=libbarechat_core.dylib;;
  *) LIB=libbarechat_core.so;;
esac

# --- Android environment ----------------------------------------------------
# Taken verbatim from native/cargokit/build_tool/lib/src/android_environment.dart
# (AndroidEnvironment.buildEnvironment) and target.dart (per-target
# androidMinSdkVersion, max'ed with the app minSdk), minSdk from
# android/app/build.gradle.kts (`minSdk = N`), ndkVersion from
# `ndkVersion = flutter.ndkVersion` there = Flutter SDK's FlutterExtension.kt.
# No 16 KB flags are set: cargokit sets none and build.gradle.kts has none for
# the Rust library (its 16 KB comment concerns libwebcrypto.so only).
ENVV=()
if [[ "$TARGET" == *-linux-android* ]]; then
  case "$TARGET" in
    armv7-linux-androideabi|i686-linux-android) TMIN=16;;
    aarch64-linux-android|x86_64-linux-android) TMIN=21;;
    *) die "для цели $TARGET нет известного окружения NDK (target.dart знает armv7/aarch64/i686/x86_64)";;
  esac
  APP_MIN="$(sed -n 's/^[[:space:]]*minSdk[[:space:]]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$ROOT/android/app/build.gradle.kts" | head -n1)"
  [ -n "$APP_MIN" ] || die "не найден minSdk в android/app/build.gradle.kts"
  MIN=$(( TMIN > APP_MIN ? TMIN : APP_MIN ))
  if [ -n "${ANDROID_NDK_HOME:-}" ]; then
    NDK="$ANDROID_NDK_HOME"; NDKV="$(basename "$NDK")"
  elif [ -n "${ANDROID_HOME:-}" ]; then
    NDKV="${BARECHAT_CORE_NDK_VERSION:-28.2.13676358}"  # flutter.ndkVersion (FlutterExtension.kt)
    NDK="$ANDROID_HOME/ndk/$NDKV"
  else
    die "для Android нужен ANDROID_NDK_HOME или ANDROID_HOME"
  fi
  [ -f "$NDK/package.xml" ] || [ -f "$NDK/source.properties" ] || die "NDK не найден: $NDK"
  case "$(uname -s)" in
    Darwin) HOSTARCH=darwin-x86_64;; Linux) HOSTARCH=linux-x86_64;; *) HOSTARCH=windows-x86_64;;
  esac
  TC="$NDK/toolchains/llvm/prebuilt/$HOSTARCH/bin"
  EXE=""; [ "$HOSTARCH" = windows-x86_64 ] && EXE=.exe
  AR=""
  for c in "$TARGET-ar" llvm-ar llvm-ar.exe; do [ -e "$TC/$c" ] && { AR="$TC/$c"; break; }; done
  [ -n "$AR" ] || die "нет ar для $TARGET в $TC"
  TARG="--target=$TARGET$MIN"
  # libgcc workaround, same as _libGccWorkaround (NDK >= 23: libgcc.a -> -lunwind)
  WA="$TARGET_DIR/cargokit/libgcc_workaround/${NDKV%%.*}"
  mkdir -p "$WA"
  if [ "${NDKV%%.*}" -ge 23 ] 2>/dev/null; then printf 'INPUT(-lunwind)' > "$WA/libgcc.a"
  else printf 'INPUT(-lgcc)' > "$WA/libunwind.a"; fi
  # The linker cargokit installs is run_build_tool, which only runs clang with
  # the --target argument first; an equivalent wrapper does the same.
  LINKER="$TARGET_DIR/cargokit/linker-$TARGET.sh"
  printf '#!/bin/sh\nexec "%s" "%s" "$@"\n' "$TC/clang$EXE" "$TARG" > "$LINKER"
  chmod +x "$LINKER"
  UPT="$(printf '%s' "$TARGET" | tr 'a-z-' 'A-Z_')"
  RF="${CARGO_ENCODED_RUSTFLAGS:-}"; [ -z "$RF" ] || RF="$RF"$'\x1f'
  RF="$RF-L"$'\x1f'"$WA"
  ENVV=("AR_$TARGET=$AR" "CC_$TARGET=$TC/clang$EXE" "CFLAGS_$TARGET=$TARG"
        "CXX_$TARGET=$TC/clang++$EXE" "CXXFLAGS_$TARGET=$TARG"
        "RANLIB_$TARGET=$TC/llvm-ranlib$EXE" "CARGO_ENCODED_RUSTFLAGS=$RF"
        "CARGO_TARGET_${UPT}_LINKER=$LINKER")
fi

# --- build ------------------------------------------------------------------
mkdir -p "$TARGET_DIR" "$STORE"
PFX=()
command -v nice >/dev/null 2>&1 && PFX+=(nice -n 19)
command -v ionice >/dev/null 2>&1 && PFX+=(ionice -c3)
env "${ENVV[@]}" CARGO_TARGET_DIR="$TARGET_DIR" "${PFX[@]}" cargo build --release --locked \
  --target "$TARGET" --manifest-path "$ROOT/native/barechat_core/Cargo.toml"
BUILT="$TARGET_DIR/$TARGET/release/$LIB"
[ -f "$BUILT" ] || die "cargo не создал $BUILT"

# --- symbol check (before anything is published) ----------------------------
case "$LIB" in
  *.so) python3 "$ROOT/scripts/check_ffi_symbols.py" "$BUILT" \
          || die "проверка FFI-символов не прошла; в хранилище ничего не положено";;
  *) printf 'символы не проверены: check_ffi_symbols.py понимает только ELF .so (nm -D)\n';;
esac

# --- publish ----------------------------------------------------------------
TSTORE="$STORE/core/$TARGET"
mkdir -p "$TSTORE"
DEST="$TSTORE/$SOURCE_ID"
TMP="$TSTORE/.tmp.$$"
rm -rf "$TMP"; mkdir -p "$TMP"
cp "$BUILT" "$TMP/$LIB"
SHA="$(sha256sum "$TMP/$LIB" | cut -d' ' -f1)"
{
  printf '%s\n' "$BG_CORE_BUNDLE_HEADER"
  printf 'source_id=%s\ngit_commit=%s\nrust_target=%s\nfile=%s\nsha256=%s\n' \
    "$SOURCE_ID" "$COMMIT" "$TARGET" "$LIB" "$SHA"
  printf 'rustc=%s\n' "$(rustc -V 2>/dev/null || echo unknown)"
  printf 'built_at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
} > "$TMP/MANIFEST"
rm -rf "$DEST"; mv "$TMP" "$DEST"

if [ -z "$CANDIDATE" ] || [ ! -L "$TSTORE/latest" ]; then
  bg_set_latest "$TSTORE" "$SOURCE_ID"
fi
[ -z "$CANDIDATE" ] || BG_LATEST_NAME=candidate bg_set_latest "$TSTORE" "$SOURCE_ID"

# Keep what both pointers name (the new id is one of them, or it would be
# pruned right after being built).
KEEP=()
for ptr in latest candidate; do
  if [ -L "$TSTORE/$ptr" ]; then KEEP+=("$(readlink "$TSTORE/$ptr")"); fi
done
BG_BUNDLE_MARKER=MANIFEST BG_BUNDLE_HEADER="$BG_CORE_BUNDLE_HEADER" bg_prune_store "$TSTORE" "${KEEP[@]}"
printf 'готово: %s\n' "$DEST/$LIB"
