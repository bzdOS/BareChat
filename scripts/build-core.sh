#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# START_BUILD_CORE
# purpose: Producer recipe of the Rust core: build one rust target and publish
#   the library, with provenance, to the shared store.
# intent: Cores from different machines must be interchangeable, so the
#   compiler and NDK are pinned, the cargo cache key is stable, each target has
#   its own cargo dir, and the store holds latest plus at most one candidate.
# context: Usage and environment are described right below.
# END_BUILD_CORE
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
# the two ids sit in the store side by side. A target holds latest and at most
# one candidate: a new candidate replaces the previous one and its id directory
# is pruned unless latest points to it. `--promote` makes the candidate latest
# and removes the candidate pointer.
# The candidate is a second symlink beside `latest` (not a flag inside MANIFEST):
# it survives rebuilds that are not candidates, and prune can see it by name.
# Prune keeps the ids latest and candidate point at, and every id named by a run
# pin: <store>/core/<target>/pins/<name>, first line a 64-hex core id. A run that
# found its core in the store pins it for its lifetime (push_build.sh), so another
# slot's candidate build cannot prune it from under the run. A pin older than
# BARECHAT_CORE_PIN_MAX_MIN minutes (default 720) is deleted and protects nothing.
#
# Environment:
#   BARECHAT_CORE_TARGET_DIR  base of cargo target dirs; cargo uses <base>/by-target/<target>
#                             (default <repo>/../barechat-core/target)
#   BARECHAT_CORE_STORE       store            (default <repo>/../barechat-core/store)
#   BARECHAT_CORE_TARGET_MAX_MB  ceiling of one cargo target dir, default 5120
#   BARECHAT_MIN_FREE_GB      free-space floor, default 25 (scripts/build_guard.sh)
#   BARECHAT_BUILD_MACHINE    label of the machine building (written to MANIFEST as
#                             build_machine; "unset" when the variable is empty)
#   BARECHAT_ALLOW_TASK_TREE_BUILD=1  build outside the marked build tree
#   ANDROID_NDK_HOME | ANDROID_HOME (+ BARECHAT_CORE_NDK_VERSION) for *-linux-android*
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$ROOT/scripts/build_guard.sh"
BG_CORE_BUNDLE_HEADER='# BareChat core library — provenance'

die() { printf 'build-core: %s\n' "$*" >&2; exit 1; }

TARGET="" CANDIDATE="" ALLOW_DIRTY="" PROMOTE=""
for a in "$@"; do
  case "$a" in
    --candidate) CANDIDATE=1;;
    --allow-dirty) ALLOW_DIRTY=1;;
    --promote) PROMOTE=1;;
    -*) die "неизвестный флаг $a";;
    *) [ -z "$TARGET" ] || die "цель задана дважды"; TARGET="$a";;
  esac
done
[ -n "$TARGET" ] || die "usage: build-core.sh <rust-target> [--candidate] [--allow-dirty] | --promote"
case "$TARGET" in *[!A-Za-z0-9_-]*|'') die "недопустимая цель $TARGET";; esac

bg_require_build_tree "$ROOT" || exit 1

TARGET_DIR="${BARECHAT_CORE_TARGET_DIR:-$ROOT/../barechat-core/target}"
STORE="${BARECHAT_CORE_STORE:-$ROOT/../barechat-core/store}"
# Canonical spelling: the path is baked into RUSTFLAGS (see below) and so into
# the cargo cache key; "<repo>/../x" and "/opt/x" must not be two caches.
mkdir -p "$TARGET_DIR" "$STORE"
TARGET_DIR="$(cd "$TARGET_DIR" && pwd -P)"
STORE="$(cd "$STORE" && pwd -P)"
# START_CORE_PINS
# purpose: Print the core ids that run pins under <target store>/pins protect from prune.
# intent: A pin file is `pins/<name>` whose first line is a 64-hex id. A pin older than
#   BARECHAT_CORE_PIN_MAX_MIN minutes (default 720) is deleted, so a crashed run cannot pin
#   forever; a line that is not 64 hex protects nothing. The pins directory has no MANIFEST,
#   so bg_prune_store leaves it alone as a non-bundle.
# contract: core_pinned_ids <target store dir>; one id per line on stdout, always rc 0.
core_pinned_ids() {
  local pd="$1/pins" max="${BARECHAT_CORE_PIN_MAX_MIN:-720}" f line
  [ -d "$pd" ] || return 0
  case "$max" in ''|*[!0-9]*) max=720;; esac
  for f in "$pd"/*; do
    [ -f "$f" ] || continue
    if [ -n "$(find "$f" -maxdepth 0 -mmin "+$max" 2>/dev/null)" ]; then rm -f -- "$f"; continue; fi
    line=""; IFS= read -r line < "$f" || true
    case "$line" in
      *[!0-9a-f]*|'') ;;
      *) [ "${#line}" = 64 ] && printf '%s\n' "$line";;
    esac
  done
  return 0
}
# END_CORE_PINS
# START_CORE_PROMOTE
# purpose: Make the candidate the final core (latest) and remove the candidate pointer.
# intent: Builds nothing; the old latest id is pruned.
# --promote: the candidate becomes the final core (latest) and the candidate
# pointer goes away; the old latest id is pruned. Builds nothing.
if [ -n "$PROMOTE" ]; then
  TS="$STORE/core/$TARGET"
  [ -L "$TS/candidate" ] || die "у цели $TARGET нет candidate"
  CID="$(readlink "$TS/candidate")"
  bg_set_latest "$TS" "$CID" || exit 1
  rm -f "$TS/candidate"
  PKEEP=("$CID"); while IFS= read -r pid; do PKEEP+=("$pid"); done < <(core_pinned_ids "$TS")
  BG_BUNDLE_MARKER=MANIFEST BG_BUNDLE_HEADER="$BG_CORE_BUNDLE_HEADER" bg_prune_store "$TS" "${PKEEP[@]}"
  printf 'promoted: %s latest -> %s, candidate снят\n' "$TARGET" "$CID"
  exit 0
fi
# END_CORE_PROMOTE
bg_require_free_space "$STORE" || exit 1
bg_require_free_space "$TARGET_DIR" || exit 1

# START_RUSTC_PIN_CHECK
# purpose: Refuse to build unless rustc is exactly the pinned version.
# intent: The exact `rustc -V` line lives in scripts/core-rustc-version.
# --- toolchain pin ----------------------------------------------------------
# Cores from different build machines must come from the same compiler, so the
# exact `rustc -V` line is pinned in scripts/core-rustc-version and checked
# before anything is built.
PIN="$(head -n1 "$ROOT/scripts/core-rustc-version" 2>/dev/null)" || true
[ -n "$PIN" ] || die "нет scripts/core-rustc-version (закреплённая версия rustc)"
HAVE_RUSTC="$(rustc -V 2>/dev/null || echo unknown)"
[ "$HAVE_RUSTC" = "$PIN" ] || die "rustc не совпадает с закреплённым: есть '$HAVE_RUSTC', нужен '$PIN' (scripts/core-rustc-version)"

# END_RUSTC_PIN_CHECK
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
# Release builds must not carry host paths (cargo home, sysroot, work tree):
# the one shared recipe appends the --remap-path-prefix flags, every target.
# Only release: a check profile is never shipped, and a flag naming the work tree makes cargo
# rebuild every unit of a target dir shared by several trees (core_shared_tree.sh).
# BARECHAT_CORE_PROFILE: release (default) or check-fast (the autobuild check tick, see Cargo.toml)
PROFILE="${BARECHAT_CORE_PROFILE:-release}"
case "$PROFILE" in release) PFLAG=--release;; *[!A-Za-z0-9_-]*|'') die "bad BARECHAT_CORE_PROFILE";; *) PFLAG="--profile=$PROFILE";; esac
# shellcheck source=scripts/core_remap_flags.sh
. "$ROOT/scripts/core_remap_flags.sh"
if [ "$PROFILE" = release ]; then
  core_remap_apply "$ROOT" || die "не удалось собрать флаги --remap-path-prefix"
fi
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
    NDKV="${BARECHAT_CORE_NDK_VERSION:-$(head -n1 "$ROOT/scripts/core-ndk-version")}"  # = flutter.ndkVersion (FlutterExtension.kt)
    NDK="$ANDROID_HOME/ndk/$NDKV"
  else
    die "для Android нужен ANDROID_NDK_HOME или ANDROID_HOME"
  fi
  [ -f "$NDK/package.xml" ] || [ -f "$NDK/source.properties" ] || die "NDK не найден: $NDK"
# START_NDK_PIN_CHECK
# purpose: Refuse to build unless the NDK revision equals the pinned one.
# intent: Pkg.Revision of the NDK is compared with scripts/core-ndk-version.
  # NDK pin, like the rustc pin: the real revision (source.properties
  # Pkg.Revision, else the directory name) must equal scripts/core-ndk-version.
  NDK_PIN="$(head -n1 "$ROOT/scripts/core-ndk-version" 2>/dev/null)" || true
  [ -n "$NDK_PIN" ] || die "нет scripts/core-ndk-version (закреплённая версия NDK)"
  NDK_HAVE="$(sed -n 's/^Pkg.Revision[[:space:]]*=[[:space:]]*//p' "$NDK/source.properties" 2>/dev/null | head -n1)"
  [ -n "$NDK_HAVE" ] || NDK_HAVE="$NDKV"
  [ "$NDK_HAVE" = "$NDK_PIN" ] || die "NDK не совпадает с закреплённым: есть '$NDK_HAVE', нужен '$NDK_PIN' (scripts/core-ndk-version)"
  NDKV="$NDK_HAVE"
# END_NDK_PIN_CHECK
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
  # The -L path is part of RUSTFLAGS and so of every crate's metadata hash: it
  # must not depend on the NDK major or on how the target dir was spelled, or
  # each such change rebuilds the whole dependency graph. Named by the file
  # mode only (unwind: NDK >= 23).
  if [ "${NDKV%%.*}" -ge 23 ] 2>/dev/null; then WA="$TARGET_DIR/cargokit/libgcc_workaround/unwind"
  else WA="$TARGET_DIR/cargokit/libgcc_workaround/gcc"; fi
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
# START_BUILD_TIMING_START
# purpose: Take the build start time.
# intent: Written to MANIFEST with the finish time and duration.
STARTED_EPOCH="$(date -u +%s)"
STARTED_AT="$(date -u -d "@$STARTED_EPOCH" +%Y-%m-%dT%H:%M:%SZ)"
# END_BUILD_TIMING_START
mkdir -p "$TARGET_DIR" "$STORE"
PFX=()
command -v nice >/dev/null 2>&1 && PFX+=(nice -n 19)
command -v ionice >/dev/null 2>&1 && PFX+=(ionice -c3)
# START_TARGET_DIR_LAYOUT
# purpose: Choose the per-target cargo dir and seed it once from the old shared layout.
# intent: Per-target dirs mean no shared cargo lock between targets.
# One cargo target dir per rust target: cargo's build-dir lock is per target
# dir, so targets (and several machines sharing a store of targets) do not wait
# on one lock. The first time, the dir is seeded by a copy of the old shared
# layout (<target dir>/<target> and <target dir>/release) when that exists.
CT="$TARGET_DIR/by-target/$TARGET"
if [ ! -d "$CT" ] && [ -d "$TARGET_DIR/$TARGET" ]; then
  rm -rf "$CT.seeding"; mkdir -p "$CT.seeding"
  cp -a --reflink=auto "$TARGET_DIR/$TARGET" "$CT.seeding/$TARGET"
  [ ! -d "$TARGET_DIR/release" ] || cp -a --reflink=auto "$TARGET_DIR/release" "$CT.seeding/release"
  mv "$CT.seeding" "$CT"
fi
mkdir -p "$CT"
# END_TARGET_DIR_LAYOUT
# START_CARGO_DIR_CEILING
# purpose: Keep one cargo target dir under its size ceiling: trim incremental, else wipe and rebuild.
# intent: The disk must not grow without a bound; automation holds the ceiling, no manual step.
# Size ceiling per target dir (MB, BARECHAT_CORE_TARGET_MAX_MB, default 5120 for release, 7168 for a
# check profile: its dir holds the path crates of three acceptance trees, 5.2 GB measured):
# over it, the build first drops the stale incremental dirs (artifacts of other
# revisions that release builds never read) and, if still over, wipes the target
# dir and rebuilds from zero instead of growing the disk further.
case "$PROFILE" in release) MAXMB=5120;; *) MAXMB=7168;; esac
MAXMB="${BARECHAT_CORE_TARGET_MAX_MB:-$MAXMB}"
case "$MAXMB" in ''|*[!0-9]*) die "BARECHAT_CORE_TARGET_MAX_MB должен быть целым числом МБ";; esac
ct_mb() { du -sm "$CT" | cut -f1; }
USEDMB="$(ct_mb)"
if [ "$USEDMB" -gt "$MAXMB" ]; then
  printf 'каталог cargo %s занимает %s МБ > потолка %s МБ; убираю incremental\n' "$CT" "$USEDMB" "$MAXMB"
  find "$CT" -type d -name incremental -path "*/$PROFILE/incremental" -prune -exec rm -rf {} +
  USEDMB="$(ct_mb)"
  if [ "$USEDMB" -gt "$MAXMB" ]; then
    printf 'каталог cargo %s занимает %s МБ > потолка %s МБ: wipe-пересборки, пересборка с нуля\n' "$CT" "$USEDMB" "$MAXMB"
    rm -rf "$CT"
    mkdir -p "$CT"
  fi
# END_CARGO_DIR_CEILING
fi
if [ "$PROFILE" != release ]; then
  # shellcheck source=scripts/core_shared_tree.sh
  . "$ROOT/scripts/core_shared_tree.sh"
  core_shared_tree "$CT" "$PROFILE" "$ROOT" || die "не удалось подготовить общий каталог cargo $CT"
fi
# Compiler guard (clippy::disallowed_methods, see scripts/check_core_lints.sh): once per core build, on
# the host target only (the lint does not depend on the target); same cargo dir as the build, no clean.
if [ "$TARGET" = "${BARECHAT_CORE_LINT_TARGET:-x86_64-unknown-linux-gnu}" ]; then
  env "${ENVV[@]}" CARGO_TARGET_DIR="$CT" "${PFX[@]}" "$ROOT/scripts/check_core_lints.sh" "$PFLAG" --target "$TARGET" \
    || die "check_core_lints.sh: a disallowed method is called; nothing is published"
fi
env "${ENVV[@]}" CARGO_TARGET_DIR="$CT" "${PFX[@]}" cargo build "$PFLAG" --locked \
  --target "$TARGET" --manifest-path "$ROOT/native/barechat_core/Cargo.toml"
BUILT="$CT/$TARGET/$PROFILE/$LIB"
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
# START_BUILD_TIMING_END
# purpose: Take the finish time and compute the duration.
# intent: Feeds MANIFEST started_at, finished_at, duration_s.
FINISHED_EPOCH="$(date -u +%s)"
FINISHED_AT="$(date -u -d "@$FINISHED_EPOCH" +%Y-%m-%dT%H:%M:%SZ)"
DURATION_S=$(( FINISHED_EPOCH - STARTED_EPOCH ))
# END_BUILD_TIMING_END
{
  printf '%s\n' "$BG_CORE_BUNDLE_HEADER"
  printf 'source_id=%s\ngit_commit=%s\nrust_target=%s\nfile=%s\nsha256=%s\n' \
    "$SOURCE_ID" "$COMMIT" "$TARGET" "$LIB" "$SHA"
  printf 'rustc=%s\ncargo=%s\n' "$HAVE_RUSTC" "$(cargo -V 2>/dev/null || echo unknown)"
  printf 'build_machine=%s\n' "${BARECHAT_BUILD_MACHINE:-unset}"
  printf 'built_at=%s\n' "$FINISHED_AT"
  printf 'started_at=%s\nfinished_at=%s\nduration_s=%s\n' "$STARTED_AT" "$FINISHED_AT" "$DURATION_S"
} > "$TMP/MANIFEST"
rm -rf "$DEST"; mv "$TMP" "$DEST"

if [ -z "$CANDIDATE" ] || [ ! -L "$TSTORE/latest" ]; then
  bg_set_latest "$TSTORE" "$SOURCE_ID"
fi
[ -z "$CANDIDATE" ] || BG_LATEST_NAME=candidate bg_set_latest "$TSTORE" "$SOURCE_ID"

# Keep what both pointers name and what run pins name (the new id is one of them, or it would be
# pruned right after being built).
KEEP=()
for ptr in latest candidate; do
  if [ -L "$TSTORE/$ptr" ]; then KEEP+=("$(readlink "$TSTORE/$ptr")"); fi
done
while IFS= read -r pid; do KEEP+=("$pid"); done < <(core_pinned_ids "$TSTORE")
BG_BUNDLE_MARKER=MANIFEST BG_BUNDLE_HEADER="$BG_CORE_BUNDLE_HEADER" bg_prune_store "$TSTORE" "${KEEP[@]}"
# START_LEGACY_DIR_CLEANUP
# purpose: After a successful publish, remove this target's old-layout cargo dir (and the shared host dir with the last one).
# intent: Never before a success; by-target, cargokit and the store are untouched.
# Legacy layout cleanup, only now that this target built and published: the old
# per-target dir (<target dir>/<target>) is this target's alone and goes; the old
# shared host dir (<target dir>/release) goes with the last legacy per-target dir.
# by-target, cargokit and the store are never touched.
case "$TARGET" in by-target|release|cargokit) ;; *)
  if [ -d "$TARGET_DIR/$TARGET/release" ]; then
    rm -rf "${TARGET_DIR:?}/${TARGET:?}"
    printf 'убран старый каталог cargo %s\n' "$TARGET_DIR/$TARGET"
  fi
  LEFT=""
  for d in "$TARGET_DIR"/*/release; do
    [ -d "$d" ] || continue
    n="$(basename "$(dirname "$d")")"
    case "$n" in by-target|cargokit) ;; *) LEFT=1;; esac
  done
  if [ -z "$LEFT" ] && [ -d "$TARGET_DIR/release/deps" ]; then
    rm -rf "${TARGET_DIR:?}/release"
    printf 'убран старый общий каталог cargo %s\n' "$TARGET_DIR/release"
  fi;;
# END_LEGACY_DIR_CLEANUP
esac
printf 'готово: %s (%s, %s с: %s .. %s)\n' "$DEST/$LIB" "$TARGET" "$DURATION_S" "$STARTED_AT" "$FINISHED_AT"
