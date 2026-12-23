#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later

# START_AI_HEADER
# Module: compile the Rust core for macOS and iOS on a Linux machine.
# Why: the other gates build the core for Linux, Windows and Android only, so a
#   change of the core or of its C dependencies could break the Mac build and be
#   seen only on the Mac.
# What it proves: the static library (the form the apps link) compiles for
#   x86_64-apple-darwin (Intel Macs), aarch64-apple-darwin and
#   aarch64-apple-ios with the features of Cargo.toml,
#   C and assembly dependencies included, and the core object carries the
#   LC_LINKER_OPTION commands for zlib and iconv. It does NOT link an
#   application: that needs Apple's SDK.
# Needs: zig (C compiler and libc headers), clang, llvm-ar and llvm-otool, and
#   `rustup target add x86_64-apple-darwin aarch64-apple-darwin
#   aarch64-apple-ios` for the pinned toolchain. APPLE_CHECK_LLVM names the llvm bin directory.
# Usage: scripts/check_apple_core.sh [rust-target ...]; CARGO_TARGET_DIR is
#   honoured (default native/barechat_core/target-apple).
# Exit: 0 all targets pass, 1 a target fails, 2 the machine lacks a tool.
# END_AI_HEADER
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MANIFEST="$ROOT/native/barechat_core/Cargo.toml"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/native/barechat_core/target-apple}"
PROFILE="${BARECHAT_CORE_PROFILE:-check-fast}"
TARGETS=("$@")
[ "${#TARGETS[@]}" -gt 0 ] || TARGETS=(x86_64-apple-darwin aarch64-apple-darwin aarch64-apple-ios)

lack() { echo "apple-core: $1" >&2; exit 2; }
LLVM="${APPLE_CHECK_LLVM:-$(ls -d /usr/lib/llvm-*/bin 2>/dev/null | sort -V | tail -n 1)}"
for t in clang llvm-ar llvm-otool; do [ -x "$LLVM/$t" ] || lack "no $t in '$LLVM' (install llvm)"; done
ZIG="$(command -v zig)" || lack "no zig"
ZIGLIB="$("$ZIG" env | sed -n 's/^ *"lib_dir": "\(.*\)",$/\1/p')"
HEADERS="$ZIGLIB/libc/include/any-macos-any"
[ -d "$HEADERS" ] || lack "no Apple libc headers in zig ($HEADERS)"
HAVE="$(cd "$ROOT/native/barechat_core" && rustup target list --installed)"
for t in "${TARGETS[@]}"; do
  grep -qx "$t" <<<"$HAVE" || lack "rust target $t is not installed: rustup target add $t"
done

# START_DEPLOYMENT_TARGETS
# purpose: compile for the lowest system versions the app projects declare.
minimum() { sed -n "s/.*$1 = \([0-9.]*\);.*/\1/p" "$ROOT/$2/Runner.xcodeproj/project.pbxproj" 2>/dev/null | head -n 1; }
MACOSX="$(minimum MACOSX_DEPLOYMENT_TARGET macos)"; IOS="$(minimum IPHONEOS_DEPLOYMENT_TARGET ios)"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX:-14.0}" IPHONEOS_DEPLOYMENT_TARGET="${IOS:-16.0}"
# END_DEPLOYMENT_TARGETS

# The wrappers and the empty SDK keep one path from run to run: cargo rebuilds
# every C dependency when CC_<target> or SDKROOT changes.
WORK="$CARGO_TARGET_DIR/apple-tools"
mkdir -p "$WORK/sdk" "$WORK/ios-include/CommonCrypto" || lack "cannot write to $WORK"
export SDKROOT="$WORK/sdk"

# START_IOS_HEADERS
# purpose: declarations iOS has and zig's libc headers lack. Compile only: the
#   symbols come from the system when the application is linked.
# aws-lc takes its random bytes from CommonCrypto on iOS.
cat > "$WORK/ios-include/CommonCrypto/CommonRandom.h" <<'H'
#include <stddef.h>
#include <stdint.h>
typedef int32_t CCRNGStatus;
enum { kCCSuccess = 0 };
CCRNGStatus CCRandomGenerateBytes(void *bytes, size_t count);
H
# END_IOS_HEADERS

# START_CC_WRAPPERS
# purpose: a C compiler per Apple target that takes what cc-rs passes for
#   Apple's clang. macOS: zig cc. iOS: clang with zig's libc headers (zig cc has
#   no iOS libc). libz-sys asks whether the system has zlib by linking smoke.c;
#   a Mac has it, so the answer is yes.
wrapper() {  # <file> <compiler command line>
  {
    echo '#!/usr/bin/env bash'
    echo 'case " $* " in *" src/smoke.c "*) exit 0;; esac'
    echo 'a=(); skip=0'
    echo 'for x in "$@"; do'
    echo '  if [ $skip = 1 ]; then skip=0; continue; fi'
    echo '  case "$x" in'
    echo '    -arch|-isysroot|-target) skip=1;;'
    echo '    --target=*|-mmacosx-version-min=*|-miphoneos-version-min=*|-mios-version-min=*|-gdwarf-*|-fembed-bitcode*) ;;'
    echo '    *) a+=("$x");;'
    echo '  esac'
    echo 'done'
    echo "exec $2 \"\${a[@]}\""
  } > "$1" && chmod +x "$1"
}
printf '#!/bin/sh\nexec "%s" ar "$@"\n' "$ZIG" > "$WORK/ar"
printf '#!/bin/sh\nexec "%s" ranlib "$@"\n' "$ZIG" > "$WORK/ranlib"
chmod +x "$WORK/ar" "$WORK/ranlib"
# END_CC_WRAPPERS

# The merge gate runs this from several work trees with one cargo dir: without
# this a tree could be passed on another tree's build (core_shared_tree.sh).
# shellcheck source=scripts/core_shared_tree.sh
. "$ROOT/scripts/core_shared_tree.sh"
core_shared_tree "$CARGO_TARGET_DIR" "$PROFILE" "$ROOT" || lack "cannot prepare the shared cargo dir $CARGO_TARGET_DIR"

rc=0
for t in "${TARGETS[@]}"; do
  u="${t//-/_}"
  case "$t" in
    x86_64-apple-darwin) wrapper "$WORK/cc-$t" "\"$ZIG\" cc -target x86_64-macos.$MACOSX_DEPLOYMENT_TARGET" ;;
    aarch64-apple-darwin) wrapper "$WORK/cc-$t" "\"$ZIG\" cc -target aarch64-macos.$MACOSX_DEPLOYMENT_TARGET" ;;
    aarch64-apple-ios) wrapper "$WORK/cc-$t" "\"$LLVM/clang\" --target=arm64-apple-ios$IPHONEOS_DEPLOYMENT_TARGET -nostdlibinc -isystem \"$HEADERS\" -isystem \"$WORK/ios-include\"" ;;
    *) echo "apple-core: no C compiler set up for $t" >&2; rc=1; continue ;;
  esac
  started=$(date +%s)
  # staticlib only: a dylib would have to be linked against Apple's SDK
  if ! env "CC_$u=$WORK/cc-$t" "AR_$u=$WORK/ar" "RANLIB_$u=$WORK/ranlib" \
      cargo rustc --locked --manifest-path "$MANIFEST" --lib --crate-type staticlib \
        --profile "$PROFILE" --target "$t"; then
    echo "apple-core: $t FAILED to compile ($(($(date +%s) - started)) s)"; rc=1; continue
  fi
  # START_LINKER_OPTION_CHECK
  # purpose: the app links the archive, which carries none of the link lines of
  #   the dependencies; libgit2 needs zlib and iconv named in the core object.
  lib="$CARGO_TARGET_DIR/$t/$PROFILE/libbarechat_core.a"
  rm -rf "$WORK/obj"; mkdir "$WORK/obj"
  members="$("$LLVM/llvm-ar" t "$lib" | grep '^barechat_core[-.]')"
  # shellcheck disable=SC2086
  [ -n "$members" ] && (cd "$WORK/obj" && "$LLVM/llvm-ar" x "$lib" $members)
  opts="$("$LLVM/llvm-otool" -l "$WORK"/obj/* 2>/dev/null | grep -A3 LC_LINKER_OPTION)"
  missing=""
  for l in -lz -liconv; do grep -qE "string #1 $l\$" <<<"$opts" || missing="$missing $l"; done
  if [ -n "$missing" ]; then
    echo "apple-core: $t FAILED: the core object has no linker option$missing ($lib)"; rc=1; continue
  fi
  # END_LINKER_OPTION_CHECK
  echo "apple-core: $t OK ($(($(date +%s) - started)) s)"
done
exit $rc
