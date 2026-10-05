#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Build the Linux desktop bundle and refuse to ship one that only runs on the
# build machine. Two steps, usable apart:
#
#   tool/linux/build.sh build [bundle-dir]   build + stage + verify
#   tool/linux/build.sh verify <bundle-dir>  verify an existing bundle
#
# What has to be on PATH, and how each missing one announces itself:
#
#   * flutter. This script calls `flutter build linux` by name, so a missing
#     SDK stops the run before any compiling: "flutter: command not found".
#   * cargo. Nothing in this file calls cargo — CMake's barechat_core_rust
#     target does, from a plain /bin/sh, long after cmake has configured
#     successfully. A missing rustup therefore surfaces as a ninja failure
#     whose cause is one line further down:
#       FAILED: CMakeFiles/barechat_core_rust
#       /bin/sh: 1: cargo: not found
#     which reads like a toolchain problem and is only a PATH problem.
#   * PUB_CACHE, pointing at ONE pub cache (see docs/LINUX-BUILD-QUIRKS.md for
#     why more than one is a trap rather than a fallback).
#
#   export PATH="$FLUTTER_ROOT/bin:$HOME/.cargo/bin:$PATH"
#   export PUB_CACHE=<the single pub cache>
#
# The second argument is NOT a destination to copy the bundle into. It is the
# bundle directory itself — the one the Flutter build has already populated —
# and it defaults to that directory, so the common case passes no argument:
#
#   build [bundle-dir]   bundle-dir defaults to build/linux/x64/release/bundle
#
# Naming a fresh directory instead (`build.sh build .bundles/<sha>`) compiles
# and links everything, then fails in the last second of an otherwise good
# build:
#
#   cp: cannot create regular file '<dir>/lib/libonnxruntime.so.1.22.0':
#   No such file or directory
#
# Nothing has created <dir>/lib, because the Flutter build stages the whole
# bundle into its own output and `stage` only ADDS the two plugin libraries
# described below. To keep a copy under a version name, build with no argument
# and copy build/linux/x64/release/bundle afterwards.
#
# Where things land:
#
#   build/linux/x64/release/bundle/            the bundle: barechat, data/, lib/
#   build/linux/x64/release/bundle/lib/libonnxruntime.so.*
#                                               added by `stage`; the real file
#                                               from the plugin's own build
#                                               directory, because CMake hands
#                                               over a symlink chain
#   build/linux/x64/release/bundle/lib/libwebrtc.so
#                                               added by `stage`; the real file
#                                               from the plugin symlink tree
#                                               under linux/flutter
#
# The "staged onnx=... webrtc=..." line is the receipt worth keeping in the log:
# verify passes on a bundle that still carries a plugin library from an earlier
# build, so only that line proves THIS build placed both.
#
# `verify` is the part that matters. A bundle can carry dangling symlinks and
# dev-only RUNPATHs and still start on the machine that built it, because that
# machine still has the build tree and the plugin download caches on disk. So a
# check that only asks "does it run?" answers the wrong question here: it has to
# ask "does every shared object it needs resolve INSIDE the bundle?".
set -euo pipefail

die() { printf '%s\n' "$*" >&2; exit 1; }

# Is the bundle directory about to be reused for a fresh build?
#
# `flutter build linux` stages the whole bundle into its own output directory, and
# `stage` then ADDS the two plugin libraries by COPYING them in. A copy overwrites
# a file of the same name and quietly keeps a file of any other name -- so a
# leftover `libonnxruntime.so.1.16.0` from an earlier plugin version survives into
# a bundle whose `libonnxruntime.so.1.22.0` is this build's, and the two differ in
# more than a digit. Nothing downstream notices: `verify` walks the bundle and
# finds a real library at every path, the receipt prints the tree it staged from,
# and the cross-machine run still fails on the target. Deleting the directory by
# hand before each run was what kept the recipe honest, which makes the recipe
# unreproducible by exactly the command it is meant to document.
#
# So the directory this script writes into is checked BEFORE the build, not after:
# once a stale library is in the output tree, the build has already inherited it.
# Only the two files `stage` ever puts there by hand are grounds for refusal --
# everything else under lib/ is the Flutter build's own output and is expected to
# be present on a rebuild. A refusal names every offending file and points at
# --clean, which is the same contract the webrtc lookup below follows when it
# finds nothing to stage.
assert_bundle_clean() {
  local bundle="$1" listed='' file
  [ -d "$bundle/lib" ] || return 0
  for file in "$bundle"/lib/libonnxruntime.so* "$bundle"/lib/libwebrtc.so; do
    [ -f "$file" ] || continue
    listed="$listed${listed:+
}$(basename "$file")"
  done
  [ -n "$listed" ] || return 0
  printf 'stage: bundle/lib already holds libraries this recipe stages by hand:\n%s\n' \
    "$(printf '%s\n' "$listed" | sed 's/^/  /')" >&2
  printf 'A build into this directory would inherit them, and `verify` would pass\non the leftovers rather than on this build. Re-run with --clean, or pick a\nfresh bundle directory.\n' >&2
  return 1
}

# Every dependency of the shipped binary and of every plugin .so must resolve to
# a path inside the bundle. `ldd` is asked with the build tree still reachable,
# because that is the honest hard case: if a plugin's RUNPATH still names the
# build directory, ldd will happily resolve it there and the check must call
# that a failure rather than a pass.
verify() {
  local bundle="$1"
  [ -d "$bundle" ] || die "no such bundle dir: $bundle"
  local bin="$bundle/barechat"
  [ -x "$bin" ] || die "no barechat executable in $bundle"
  bundle="$(cd "$bundle" && pwd)"

  local dangling
  dangling="$(find "$bundle" -xtype l -printf '%P -> %l\n' || true)"
  if [ -n "$dangling" ]; then
    printf 'FAIL dangling symlinks in bundle:\n%s\n' "$dangling" >&2
    return 1
  fi

  # System libraries are the target's business, not the bundle's: a Flutter
  # Linux app links GTK, glib, gstreamer and pulse from the system, and the
  # recipe is not vendoring those. What must never resolve outside the bundle is
  # a library the PLUGINS brought with them -- which is exactly the case that
  # runs on the build machine and dies on the target.
  #
  # A plugin whose RUNPATH still names the build tree is graded by whether the
  # bundle carries that library itself. If it does, the executable's own
  # $ORIGIN/lib is still in the link map and the target resolves it from there:
  # worth printing, not worth failing over. If the bundle does NOT carry it,
  # there is nothing left on the target and the app dies at load time, so that
  # is the failure this exists to catch.
  local outside found soname warned=
  for found in "$bin" "$bundle"/lib/*.so; do
    [ -f "$found" ] || continue
    outside="$(LD_LIBRARY_PATH= ldd "$found" 2>/dev/null \
      | awk '/=>/ {print $3} /not found/ {print "NOTFOUND"}' \
      | grep -v "^$bundle" \
      | grep -vE '^(/usr)?/lib(64)?/|/usr/local/lib/' || true)"
    [ -n "$outside" ] || continue
    while read -r path; do
      [ -n "$path" ] || continue
      soname="$(basename "$path")"
      if [ "$soname" = NOTFOUND ] || [ ! -e "$bundle/lib/$soname" ]; then
        printf 'FAIL %s needs %s, which the bundle does not carry:\n%s\n' \
          "${found#"$bundle"/}" "$soname" "$path" >&2
        return 1
      fi
      warned="$warned${found#"$bundle"/} -> $soname (carried, resolved from
    the build tree here)\n"
    done <<<"$outside"
  done
  [ -n "$warned" ] && printf 'WARN dev-only RUNPATH, bundle carries the library: %b' \
    "$warned" >&2

  local out rc
  out="$(env -u LD_LIBRARY_PATH HOME="${TMPDIR:-/tmp}" "$bin" --version 2>&1)" \
    || rc=$?
  rc="${rc:-0}"
  if [ "$rc" -ne 0 ]; then
    printf 'FAIL %s --version exited %s:\n%s\n' barechat "$rc" "$out" >&2
    return 1
  fi
  printf 'SELFCONTAINED %s (%s) sha256=%s\n' \
    "$bundle" "$out" "$(sha256sum "$bin" | cut -d' ' -f1)"
}

# `flutter build` installs what the plugin's own CMake hands it, which for the
# ONNX Runtime plugin is the top hop of a 3-hop symlink chain and for the WebRTC
# plugin is nothing at all -- its library lives beside the plugin source, in a
# build-cache directory, and only a dev-only RUNPATH points there. Both are
# filled in from the build tree here, from the same files CMake used, so the
# bundle stops depending on the machine that made it.
stage() {
  local build="$1" bundle="$2" root="$3"
  local onnx webrtc

  # ONNX Runtime: CMake hands its own bundled library to the install step, and
  # the plugin's fork walks the whole symlink chain, so the real file is next to
  # the symlinks in the plugin's build directory.
  onnx="$(find "$build"/plugins -name 'libonnxruntime.so.*' -type f 2>/dev/null \
    | sort | tail -1 || true)"
  # WebRTC: the plugin keeps its library beside its own source, in a directory
  # flutter generates under the project's `linux/` tree. Looked up by walking up
  # from the build directory rather than by a fixed `../flutter`, because that
  # guess points at build/linux/x64/flutter, which does not exist -- the plugin
  # symlink tree lives at <project>/linux/flutter.
  #
  # `-L` is load-bearing: every entry under .plugin_symlinks is a symlink into
  # the pub cache, and find does not descend into a symlinked directory unless
  # told to. Without it the search silently finds nothing and the stage prints
  # "webrtc=none", which is how the gate came to pass on a file left inside the
  # bundle by an earlier build.
  webrtc=""
  local candidate
  for candidate in "$root"/linux/flutter/ephemeral/.plugin_symlinks/flutter_webrtc \
                   "$build"/../flutter/ephemeral/.plugin_symlinks/flutter_webrtc; do
    if [ -d "$candidate" ]; then
      webrtc="$(find -L "$candidate" -name 'libwebrtc.so*' -type f 2>/dev/null \
        | sort | tail -1 || true)"
    fi
    [ -n "$webrtc" ] && break
  done

  # A library that could not be staged is a hard failure here, not a note. The
  # gate below would still pass -- the bundle may carry the file from an earlier
  # build -- and a gate that passes on leftovers proves nothing about this one.
  [ -n "$onnx" ] || die "stage: libonnxruntime.so.* not found under $build/plugins"
  [ -n "$webrtc" ] || die "stage: libwebrtc.so not found under $root/linux/flutter/ephemeral/.plugin_symlinks/flutter_webrtc"

  cp -p "$onnx" "$bundle/lib/$(basename "$onnx")"
  cp -p "$webrtc" "$bundle/lib/libwebrtc.so"

  # One runtime, one version: a bundle carrying two ONNX builds of different
  # versions is not stale, it is ambiguous, and which one loads is the dynamic
  # linker's choice rather than the recipe's. This is also the half that still
  # bites `verify` on its own -- a bundle polluted by hand has never been through
  # assert_bundle_clean, and verify's job is to grade what it is handed.
  #
  # `-type f` is doing real work here. A correctly staged ONNX runtime is a trio
  # -- libonnxruntime.so, libonnxruntime.so.1 and libonnxruntime.so.1.22.0 --
  # where only the last is a file and the first two are symlinks to it. Counting
  # entries instead of files would read that trio as three builds and refuse
  # every honest bundle.
  local dupes count
  for pattern in 'libonnxruntime.so*' 'libwebrtc.so*'; do
    count="$(find "$bundle/lib" -maxdepth 1 -name "$pattern" -type f 2>/dev/null | wc -l)"
    [ "$count" -le 1 ] && continue
    dupes="$(find "$bundle/lib" -maxdepth 1 -name "$pattern" -type f 2>/dev/null \
      | sed "s#^$bundle/lib/##" | sort | tr '\n' ' ')"
    die "stage: bundle/lib holds $count files for $pattern, one per run is the contract: $dupes"
  done

  printf 'staged onnx=%s webrtc=%s\n' "$onnx" "$webrtc"
}

case "${1:-build}" in
  verify)
    [ "$#" -ge 2 ] || die "usage: $0 verify <bundle-dir>"
    verify "$2"
    ;;
  build)
    # The subcommand comes off first: reading arguments positionally while it
    # is still in "$@" makes `out` the word "build", and `--clean` then removes
    # a directory by that name. It is the build tree, which is why the flag is
    # not trusted with a plain rm.
    shift || true
    clean=
    rest=()
    for arg in "$@"; do
      if [ "$arg" = --clean ]; then
        clean=1
      else
        rest+=("$arg")
      fi
    done
    [ "${#rest[@]}" -ge 1 ] || set --
    [ "${#rest[@]}" -ge 1 ] && set -- "${rest[@]}"
    out="${1:-build/linux/x64/release/bundle}"
    [ "$#" -ge 1 ] && shift
    if [ -n "$clean" ]; then
      # A bundle directory has lib/ inside it. Anything else is a path this
      # script did not create, and the cost of guessing wrong here is the whole
      # build tree rather than one stale output -- so the shape is checked, not
      # the name.
      [ -n "$out" ] || die "--clean: refusing to remove an empty path"
      if [ -e "$out" ] && [ ! -d "$out/lib" ]; then
        die "--clean: refusing to remove $out: no lib/ inside, so it is not a bundle directory"
      fi
      # Only the bundle, never the whole release tree: the CMake and plugin
      # objects up to it are what makes a rebuild cheap, and wiping them turns
      # --clean into "rebuild the world" by accident.
      rm -rf -- "$out"
      printf 'cleaned %s\n' "$out"
    else
      assert_bundle_clean "$out"
    fi
    PUB_CACHE="${PUB_CACHE:?PUB_CACHE must point at ONE pub cache; see docs/LINUX-BUILD-QUIRKS.md}" \
      flutter build linux --release "$@"
    stage build/linux/x64/release "$out" "$(pwd)"
    verify "$out"
    ;;
  *)
    # bundle-dir is the build's OWN bundle directory (default
    # build/linux/x64/release/bundle), not a copy destination — see the header.
    die "usage: $0 {build [--clean] [bundle-dir] [flutter args…] | verify <bundle-dir>}"
    ;;
esac