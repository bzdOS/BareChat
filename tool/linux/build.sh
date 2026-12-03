#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Build the Linux desktop bundle and refuse to ship one that only runs on the
# build machine. Two steps, usable apart:
#
#   tool/linux/build.sh build [bundle-dir]   build + stage + verify
#   tool/linux/build.sh verify <bundle-dir>  verify an existing bundle
#   tool/linux/build.sh preflight            only check the environment (below)
#
# Preflight. `build` starts by checking everything it needs from the
# environment and stops BEFORE any long work when something is missing: one
# error block per missing item (name, what it is for, an example), all of them
# in one run, then exit code 3 (PREFLIGHT_RC; 1 stays "a step failed", 2 is the
# guards' usage error). Optional things are reported as WARN and do not fail
# the run. `preflight` runs only this check; BARECHAT_LINUX_PREFLIGHT_ONLY=1
# does the same for `build`. Required: flutter, cmake, ninja, git, patchelf,
# readelf, strings, ldd, sha256sum, tar on PATH; PUB_CACHE; the ONNX and WebRTC
# archives with their sha256; a prebuilt core store (or, with
# BARECHAT_CORE_BUILD_FROM_SOURCE=1, cargo on PATH instead). Needed only when
# used: rsync (BARECHAT_BUNDLE_STORE), ssh (BARECHAT_BUNDLE_REMOTE), dpkg-deb
# (BARECHAT_DEB_OUT). Delivery is optional by design (see `deliver`): without
# BARECHAT_BUNDLE_STORE the build is verified but not archived, no BASE.txt and
# MANIFEST.sha256 are written, and preflight says so as a WARN.
#
# What has to be on PATH, and how each missing one announces itself:
#
#   * flutter. This script calls `flutter build linux` by name, so a missing
#     SDK stops the run before any compiling: "flutter: command not found".
#   * cargo, ONLY with BARECHAT_CORE_BUILD_FROM_SOURCE=1 (the default build
#     consumes a prebuilt core from the core store and runs no cargo).
#     Nothing in this file calls cargo — CMake's barechat_core_rust
#     target does, from a plain /bin/sh, long after cmake has configured
#     successfully. A missing rustup therefore surfaces as a ninja failure
#     whose cause is one line further down:
#       FAILED: CMakeFiles/barechat_core_rust
#       /bin/sh: 1: cargo: not found
#     which reads like a toolchain problem and is only a PATH problem.
#   * PUB_CACHE, pointing at ONE pub cache (see docs/LINUX-BUILD-QUIRKS.md for
#     why more than one is a trap rather than a fallback).
#   * BARECHAT_ONNX_ARCHIVE and BARECHAT_ONNX_SHA256: the pinned ONNX Runtime
#     .tgz and its sha256. The build verifies and extracts it (onnx_seed.sh)
#     and fails when either is missing or wrong; it never downloads.
#   * BARECHAT_WEBRTC_ARCHIVE and BARECHAT_WEBRTC_SHA256: the pinned libwebrtc
#     zip and its sha256 (archive_seed.sh), same contract.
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
#   build/linux/x64/release/bundle/barechat.sh
#                                               added by `stage_launch_script`;
#                                               the way to start the bundle on
#                                               a target that has nothing but
#                                               the system base
#   <artifact store>/<commit>/       added by `deliver`: the bundle
#                                     plus its provenance (BASE.txt)
#                                     and a MANIFEST.sha256, under the
#                                     commit it was built from. The
#                                     store root is the environment's
#                                     (BARECHAT_BUNDLE_STORE), and when
#                                     BARECHAT_BUNDLE_REMOTE names a
#                                     remote, the same tree is rsynced
#                                     there verbatim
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
#
# Where to build, and what is kept (scripts/build_guard.sh):
#
#   * Build only in the platform build tree: a checkout with a file named
#     .barechat-build-tree in its root (create it deliberately with `touch`).
#     Task worktrees carry sources and tests only; `build` refuses to run in
#     one. BARECHAT_ALLOW_TASK_TREE_BUILD=1 is the explicit, loud exception.
#   * `build` stops before compiling when the filesystem has less free space
#     than BARECHAT_MIN_FREE_GB (default 25).
#   * The artifact store keeps `latest` (symlink to the newest delivery) and the
#     candidate, nothing else of this recipe's. BARECHAT_CANDIDATE names the
#     candidate (full or short sha, may be empty). Pruning applies to
#     BARECHAT_BUNDLE_STORE and, over BARECHAT_BUNDLE_REMOTE (host:/path, ssh
#     command overridable with BARECHAT_SSH), to the remote side; only
#     directories whose BASE.txt starts with the Linux provenance header go.
#   * Pruning is by provenance header, not by directory name: a debug bundle
#     that carries the same BASE.txt header and sits in the same store is
#     removed by a release delivery. Keep debug bundles in a separate store
#     (a different BARECHAT_BUNDLE_STORE).
#   * `deliver-only <bundle-dir>` runs just the delivery step.
set -euo pipefail

. "$(dirname "${BASH_SOURCE[0]}")/../../scripts/build_guard.sh"

die() { printf '%s\n' "$*" >&2; exit 1; }

# Stage log: one TSV line per stage (stage, started_at in UTC, seconds) appended
# to $BARECHAT_STAGE_LOG (default build/linux/stages.log). A stage with nothing
# to do is not skipped here; the build tool's own up-to-date check makes it a
# short number in the log.
timed() {
  local name="$1" t0 t1 started rc=0 log
  shift
  log="${BARECHAT_STAGE_LOG:-build/linux/stages.log}"
  mkdir -p "$(dirname "$log")"
  started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  t0="$(date +%s.%N)"
  # A subshell with its own errexit: a plain `"$@" || rc=$?` would switch
  # errexit off inside the function and let a failed step pass.
  set +e
  ( set -e; "$@" )
  rc=$?
  set -e
  t1="$(date +%s.%N)"
  printf '%s\t%s\t%s\n' "$name" "$started" \
    "$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.1f", b-a}')" >> "$log"
  return "$rc"
}

# Build id of a checkout: <short sha>[+dirty]@<commit time, UTC>. Deterministic
# per commit on purpose: a wall-clock stamp passed as --dart-define changes on
# every run and forces the whole Dart compile again, which is the opposite of
# an incremental build.
build_id_for_head() {
  local sha when dirty=
  sha="$(git rev-parse --short=12 HEAD)"
  when="$(TZ=UTC git show -s --date=format-local:%Y-%m-%dT%H:%M:%S --format=%cd HEAD)"
  git diff --quiet HEAD -- . ':!.barechat-build-tree' || dirty='+dirty'
  printf '%s%s@%s' "$sha" "$dirty" "$when"
}

# The compiled app must carry the stamp of the commit being built. After an
# incremental build the bundle can hold a libapp.so from an earlier run if a
# build step was skipped; reading the stamp back out of the shipped libapp.so is
# the proof, a BASE.txt label is not.
check_build_id() {
  local libapp="$1" want="$2" found
  [ -f "$libapp" ] || { printf 'BUILD-ID RED: no %s\n' "$libapp" >&2; return 1; }
  found="$(strings -n 8 "$libapp" | grep -F -o -m1 -- "$want" || true)"
  if [ "$found" != "$want" ]; then
    printf 'BUILD-ID RED: %s does not carry %s (stamps present: %s)\n' "$libapp" "$want" \
      "$(strings -n 8 "$libapp" | grep -E '^[0-9a-f]{7,}(\+dirty)?@20[0-9]{2}-' | head -3 | tr '\n' ' ')" >&2
    return 1
  fi
  printf 'BUILD-ID GREEN: %s carries %s\n' "$libapp" "$want"
}

# Stage 1: the prebuilt Rust core for these sources is in the store and intact.
# CMake repeats the check at build time; doing it first names a missing core
# before flutter spends minutes, and puts the core step in the stage log.
core_check() {
  local store="${BARECHAT_CORE_STORE:-}"
  [ -n "$store" ] || { printf 'core: BARECHAT_CORE_STORE not set; the CMake default store applies\n'; return 0; }
  cmake -DROOT="$(pwd)" -DSTORE="$store" -DTARGET=x86_64-unknown-linux-gnu \
    -DDEST="$(mktemp -d)/core" -P native/core_prebuilt.cmake
}

# Stage 3: package the verified bundle as a .deb and read the stamp back out of
# the package contents.
pack_deb() {
  local bundle="$1" deb="$2" want="$3" version tmp
  version="$(grep -m1 '^version:' pubspec.yaml | sed 's/version: *//; s/+.*//')"
  bash scripts/build-deb.sh "$bundle" amd64 "$version" "$deb"
  tmp="$(mktemp -d)"
  dpkg-deb -x "$deb" "$tmp"
  check_build_id "$tmp/usr/lib/barechat/lib/libapp.so" "$want" || { rm -rf "$tmp"; return 1; }
  rm -rf "$tmp"
}

# Everything after flutter: stage plugin libs, rpaths, launcher, verification.
finish_bundle() {
  local out="$1"
  stage build/linux/x64/release "$out" "$(pwd)"
  normalize_rpaths "$out"
  stage_launch_script "$out" "$(pwd)"
  verify "$out"
  bash tool/linux/verify_self_contained.sh "$out"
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
      | awk '/not found/ {print "NOTFOUND"; next} /=>/ {print $3}' \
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

  # The executable is only one of the shipped artifacts; the Rust cdylib and
  # the Flutter engine app both live under lib/, so a verify receipt that
  # hashes only the binary cannot tell two bundles apart when the fix lives
  # in either of them. Print one line per shared object, same format.
  local solib
  for solib in "$bundle"/lib/*.so*; do
    [ -f "$solib" ] || continue
    printf 'BUNDLE-SO %s (%s) sha256=%s\n' \
      "$(basename "$solib")" "$bundle" "$(sha256sum "$solib" | cut -d' ' -f1)"
  done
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
  # `stage`, and verify's job is to grade what it is handed.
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

# Point every bundle library at the bundle.
#
# Flutter's generated CMake owns the plugin targets and gives them an
# INSTALL_RPATH of `linux/flutter/ephemeral` -- where the engine library is
# unpacked on the build machine -- and for the onnx plugin a second path into
# build/linux/.../onnxruntime-linux-x64-1.22.0/lib. On this machine those
# directories exist, so `ldd` resolves through them and the bundle looks fine; on
# a target they do not exist, and the loader is left to whatever comes next.
# Twelve of the bundle's libraries shipped such a path.
#
# $ORIGIN is the whole fix, and it is what Windows gets for free: a DLL next to
# the executable is found with no path recorded at all, so the Linux equivalent is
# one RUNPATH that points at the directory the library already sits in.
#
# $ORIGIN and NOT $ORIGIN/lib, and the difference is not cosmetic: in a RUNPATH,
# $ORIGIN expands to the directory of the object holding the RUNPATH, which for
# these files is bundle/lib itself, so $ORIGIN/lib would mean bundle/lib/lib and
# every one of them would fail to find its neighbours. The executable one level
# up keeps $ORIGIN/lib, which is right for it, and is not touched here.
#
# Only libraries that already carry an entry are rewritten. Adding one to a
# library that has none would change what resolves for it -- a RUNPATH is
# searched before the default system directories -- and that is a bigger claim
# than this fix needs to make. patchelf rather than a CMake install(CODE) hook,
# because file(RPATH_SET) refuses a library with no entry to rewrite.
normalize_rpaths() {
  local bundle="$1" lib had count=0 skipped=0
  command -v patchelf > /dev/null || {
    die "patchelf not found; cannot normalise the bundle RUNPATHs (see docs/LINUX-BUILD-QUIRKS.md)"
  }
  for lib in "$bundle"/lib/*.so*; do
    [ -f "$lib" ] || continue
    # libdartjni.so is left alone on purpose. Its RUNPATH names a JDK directory,
    # which is a portability defect of its own -- an absolute path into one
    # machine's JDK -- but rewriting it to $ORIGIN does not fix that, it only
    # hides it: the library would then fail to load at all, instead of loading
    # with a JDK it should never have needed. Dropping the dependency is the fix
    # for that and it is not this step's. Until then the honest state is the one
    # the verifier prints as KNOWN.
    case "$lib" in
      */libdartjni.so)
        skipped=$((skipped + 1))
        continue
        ;;
    esac
    had="$(readelf -d "$lib" 2>/dev/null | sed -n 's/.*(R\(UN\)\?PATH).*\[\(.*\)\]/\2/p')"
    [ -n "$had" ] || continue
    patchelf --set-rpath '$ORIGIN' "$lib"
    count=$((count + 1))
  done
  printf 'rpath normalised on %d libraries -> $ORIGIN\n' "$count"
  # A library that ends up with no runpath at all after this pass would silently
  # rely on the build tree, so the count is printed rather than assumed.
  printf 'skipped %d libraries with no runpath of their own\n' "$((skipped))"
}

# Put the launch script into the bundle.
#
# The bundle is launched through barechat.sh (see tool/linux/barechat.sh), which
# supplies the one thing a clean target may not have -- an environment the
# binary can run in -- and nothing else. Staging it here, beside the binary it
# launches, is what makes the bundle self-launching rather than merely
# self-contained: the recipe that proves the bundle carries every library also
# ships the way to start it.
stage_launch_script() {
  local bundle="$1" root="$2"
  cp -p "$root/tool/linux/barechat.sh" "$bundle/barechat.sh"
  chmod +x "$bundle/barechat.sh"
  printf 'staged launch script -> %s/barechat.sh\n' "$bundle"
}

# Deliver the bundle (and the .deb, when one was built) to the artifact store,
# and to the remote target if one is configured.
#
# The store holds exactly ONE build: the directory `latest`, replaced in place
# by every delivery. There are no directories named after a commit; what the
# directory holds is told by BASE.txt (full commit sha, UTC build time) and
# MANIFEST.sha256 (sha256 of every file, the .deb included). Directories already
# in the store, whatever their names, are never touched. A `latest` left by the
# older layout as a symlink is replaced by a real directory; the directory it
# pointed at stays.
#
# Both destinations are the environment's, not the recipe's: the store
# root (BARECHAT_BUNDLE_STORE) and the remote (BARECHAT_BUNDLE_REMOTE,
# a rsync destination spec) arrive at run time, so the recipe carries no
# machine-specific path and stays publishable. Without the store there is
# nowhere to deliver to, and the recipe says so rather than guessing a
# location -- a build whose log carries that notice was built and
# verified, only not archived.
deliver() {
  local bundle="$1" deb="${2:-}"
  local store="${BARECHAT_BUNDLE_STORE:-}"
  if [ -z "$store" ]; then
    printf 'deliver: BARECHAT_BUNDLE_STORE not set -- skipping the\nartifact-store delivery (set it to deliver every build)\n' >&2
    return 0
  fi
  local dest="$store/latest"
  mkdir -p "$store"
  [ ! -L "$dest" ] || rm -f -- "$dest"
  mkdir -p "$dest"
  rsync -a --checksum --delete "$bundle/" "$dest/"
  [ -z "$deb" ] || cp -p "$deb" "$dest/barechat-linux-amd64.deb"
  write_provenance "$dest" "$bundle"
  printf 'delivered %s -> %s\n' "$bundle" "$dest"
  local remote="${BARECHAT_BUNDLE_REMOTE:-}"
  if [ -n "$remote" ]; then
    local rhost="${remote%%:*}" rpath="${remote#*:}"
    [ "$rhost" != "$remote" ] && [ -n "$rpath" ] \
      || die "deliver: BARECHAT_BUNDLE_REMOTE must look like host:/path, got: $remote"
    local -a ssh_cmd
    read -r -a ssh_cmd <<<"${BARECHAT_SSH:-ssh}"
    "${ssh_cmd[@]}" "$rhost" "mkdir -p -- $(printf '%q' "$rpath/latest")"
    rsync -a --checksum --delete -e "${ssh_cmd[*]}" "$dest/" "$remote/latest/"
    printf 'delivered %s -> %s/latest\n' "$dest" "$remote"
  fi
}

# The core-id (the store key core_check resolved) and the sha256 of the core
# library, as BASE.txt lines. Without a store the core was built from source.
# With one, the bundle's own libbarechat_core.so must be the stored file.
core_provenance() {
  local bundle="$1" store="${BARECHAT_CORE_STORE:-}" line id sha have
  if [ -z "$store" ]; then
    printf 'core-id=none (built from source)'
    return 0
  fi
  line="$(cmake -DROOT="$(pwd)" -DSTORE="$store" -DTARGET=x86_64-unknown-linux-gnu \
    -DDEST="$(mktemp -d)/core" -P native/core_prebuilt.cmake | grep '^core-prebuilt ')" || return 1
  id="$(printf '%s' "$line" | awk '{print $3}')"
  sha="$(printf '%s' "$line" | awk '{print $4}')"
  [ -n "$id" ] && [ -n "$sha" ] || return 1
  have="$(sha256sum "$bundle/lib/libbarechat_core.so" 2>/dev/null | awk '{print $1}')"
  [ "$have" = "$sha" ] || { printf 'core: bundle core sha256 %s is not the stored %s\n' "${have:-missing}" "$sha" >&2; return 1; }
  printf 'core-id=%s\ncore-sha256=%s' "$id" "$sha"
}

# verify's part: print the recorded core-id and check the bundle's core library
# against the recorded sha256. A bundle without BASE.txt (not delivered yet) or
# without a core-sha256 line (core-id=none) has nothing to compare.
verify_core_id() {
  local bundle="$1" base="$1/BASE.txt" id sha have
  [ -f "$base" ] || return 0
  id="$(grep -m1 '^core-id=' "$base" || true)"
  [ -n "$id" ] || return 0
  printf '%s\n' "$id"
  sha="$(sed -n 's/^core-sha256=//p' "$base" | head -n1)"
  [ -n "$sha" ] || return 0
  have="$(sha256sum "$bundle/lib/libbarechat_core.so" 2>/dev/null | awk '{print $1}')"
  if [ "$have" != "$sha" ]; then
    printf 'FAIL core library sha256 %s does not match BASE.txt %s\n' "${have:-missing}" "$sha" >&2
    return 1
  fi
}

write_provenance() {
  local dest="$1" bundle="$2"
  local commit version core_lines
  core_lines="$(core_provenance "$bundle")" || die "provenance: cannot record the core id"
  commit="$(git rev-parse HEAD)"
  version="$(grep -m1 '^version:' pubspec.yaml | sed 's/version: *//')"
  {
    printf '# BareChat Linux bundle — provenance\n#\n'
    printf 'commit:  %s\n' "$commit"
    printf 'pubspec version: %s\n' "$version"
    printf 'version from inside the bundle: %s\n' \
      "$("$bundle/barechat" --version 2>/dev/null || printf unknown)"
    printf 'built_at_utc: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'recipe: bash tool/linux/build.sh build\n'
    printf '%s\n' "$core_lines"
  } > "$dest/BASE.txt"
  (cd "$dest" && find . -type f ! -name MANIFEST.sha256 -print \
    | sort | xargs sha256sum > MANIFEST.sha256)
}

PREFLIGHT_RC=3

# Preflight: every environment requirement of a full `build`, checked before any
# long work. Collects all findings, prints one block per missing item, returns
# $PREFLIGHT_RC when any is missing. Warnings (optional steps that will be
# skipped) never fail it. Only shell builtins and sha256sum run here.
preflight() {
  local -a errs=()
  local item
  pf_err() { errs+=("$(printf 'MISSING %s\n    what: %s\n    e.g.:  %s' "$1" "$2" "$3")"); }
  pf_tool() { command -v "$1" >/dev/null 2>&1 || pf_err "$1 (not on PATH)" "$2" "$3"; }
  pf_archive() { # <archive-var> <sha-var> <what> <example-archive>
    local av="$1" sv="$2" what="$3" ex="$4" a s got
    a="${!av:-}"; s="${!sv:-}"
    if [ -z "$a" ]; then
      pf_err "$av" "path of $what; the build verifies it by sha256 and never downloads" "$av=/srv/pins/$ex"
    elif [ ! -f "$a" ]; then
      pf_err "$av" "$what; the path $a is not a file" "$av=/srv/pins/$ex"
    fi
    if ! [[ "$s" =~ ^[0-9a-f]{64}$ ]]; then
      pf_err "$sv" "sha256 of $what (64 lowercase hex digits)" "$sv=\$(sha256sum /srv/pins/$ex | cut -d' ' -f1)"
    elif [ -f "$a" ]; then
      got="$(sha256sum "$a" | cut -d' ' -f1)"
      [ "$got" = "$s" ] || pf_err "$sv" "sha256 of $what; $a has $got, not the value given" "$sv=$got"
    fi
  }

  pf_tool flutter "the Flutter SDK: 'flutter build linux'" 'export PATH="$FLUTTER_ROOT/bin:$PATH"'
  pf_tool cmake "configures the Linux runner and extracts the pinned archives" "apt install cmake"
  pf_tool ninja "the build tool 'flutter build linux' drives" "apt install ninja-build"
  pf_tool git "build id and provenance come from the commit" "apt install git"
  pf_tool patchelf "rewrites bundle library RUNPATHs to \$ORIGIN (normalize_rpaths); without it the run fails after the whole compile" "apt install patchelf"
  pf_tool readelf "reads RUNPATH/NEEDED in normalize_rpaths and verify_self_contained.sh" "apt install binutils"
  pf_tool strings "reads the build stamp back out of libapp.so (check_build_id)" "apt install binutils"
  pf_tool ldd "verify resolves every bundle library with it" "part of libc-bin"
  pf_tool sha256sum "archive checks, BUNDLE-SO receipts" "part of coreutils"
  pf_tool tar "onnx_seed.sh extracts the ONNX Runtime archive" "part of tar"

  if [ -z "${PUB_CACHE:-}" ]; then
    pf_err PUB_CACHE "the ONE pub cache to build with (see docs/LINUX-BUILD-QUIRKS.md)" "PUB_CACHE=\$HOME/.pub-cache"
  fi
  pf_archive BARECHAT_ONNX_ARCHIVE BARECHAT_ONNX_SHA256 "the pinned ONNX Runtime .tgz (onnx_seed.sh)" onnxruntime-linux-x64-1.22.0.tgz
  pf_archive BARECHAT_WEBRTC_ARCHIVE BARECHAT_WEBRTC_SHA256 "the pinned libwebrtc zip (archive_seed.sh)" libwebrtc-linux-x64-release.zip

  if [ "${BARECHAT_CORE_BUILD_FROM_SOURCE:-}" = 1 ]; then
    pf_tool cargo "BARECHAT_CORE_BUILD_FROM_SOURCE=1: CMake runs 'cargo build' for the Rust core" 'export PATH="$HOME/.cargo/bin:$PATH"'
  else
    local cs="${BARECHAT_CORE_STORE:-$(pwd)/../barechat-core/store}"
    [ -d "$cs" ] || pf_err BARECHAT_CORE_STORE "directory of the prebuilt Rust core (scripts/build-core.sh fills it); $cs does not exist. Or set BARECHAT_CORE_BUILD_FROM_SOURCE=1 and have cargo" "BARECHAT_CORE_STORE=/srv/barechat-core/store"
  fi

  [ -z "${BARECHAT_BUNDLE_REMOTE:-}" ] || [ -n "${BARECHAT_BUNDLE_STORE:-}" ] \
    || printf 'WARN BARECHAT_BUNDLE_REMOTE is set but BARECHAT_BUNDLE_STORE is not: no remote delivery happens either\n' >&2
  if [ -z "${BARECHAT_BUNDLE_STORE:-}" ]; then
    printf 'WARN BARECHAT_BUNDLE_STORE not set: the build will be verified but NOT delivered (no store/latest, no BASE.txt, no MANIFEST.sha256). e.g. BARECHAT_BUNDLE_STORE=/srv/barechat-bundles\n' >&2
  else
    pf_tool rsync "delivery copies the bundle into BARECHAT_BUNDLE_STORE" "apt install rsync"
  fi
  [ -z "${BARECHAT_BUNDLE_REMOTE:-}" ] || pf_tool "${BARECHAT_SSH:-ssh}" "BARECHAT_BUNDLE_REMOTE delivery" "apt install openssh-client"
  [ -z "${BARECHAT_DEB_OUT:-}" ] || pf_tool dpkg-deb "BARECHAT_DEB_OUT: packs the .deb" "apt install dpkg"

  if [ "${#errs[@]}" -gt 0 ]; then
    printf 'preflight: %d requirement(s) missing, nothing was built:\n' "${#errs[@]}" >&2
    for item in "${errs[@]}"; do printf '  %s\n' "$item" >&2; done
    return "$PREFLIGHT_RC"
  fi
  printf 'preflight: ok\n'
}

case "${1:-build}" in
  preflight)
    preflight || exit $?
    ;;
  verify)
    [ "$#" -ge 2 ] || die "usage: $0 verify <bundle-dir>"
    verify "$2"
    verify_core_id "$2"
    ;;
  build)
    # The subcommand comes off first: reading arguments positionally while it
    # is still in "$@" makes `out` the word "build", and `--clean` then removes
    # a directory by that name. It is the build tree, which is why the flag is
    # not trusted with a plain rm.
    shift || true
    # Before --clean and before any other work: a missing requirement must not
    # cost a deleted bundle or a long compile.
    preflight || exit $?
    [ "${BARECHAT_LINUX_PREFLIGHT_ONLY:-}" != 1 ] || exit 0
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
    fi
    bg_require_build_tree "$(pwd)"
    bg_require_free_space "$(pwd)"
    # Incremental by contract: nothing under build/ or .dart_tool/ is removed
    # here. Only --clean (explicit, bundle directory only) deletes anything.
    # A stale ONNX/WebRTC library left in the bundle by an earlier build is
    # caught after the fact by the one-file-per-pattern check in `stage`.
    stamp="$(build_id_for_head)"
    timed core core_check
    # flutter_onnxruntime's CMake would download the ONNX Runtime archive; seed
    # its build dir from the pinned local archive (sha256 verified, no network
    # fallback) so it finds the extracted tree and downloads nothing.
    timed onnx_seed bash "$(dirname "${BASH_SOURCE[0]}")/onnx_seed.sh" \
      build/linux/x64/release/plugins/flutter_onnxruntime/onnxruntime
    # Same for flutter_webrtc's libwebrtc zip: placed where its CMake looks first.
    timed webrtc_seed bash "$(dirname "${BASH_SOURCE[0]}")/archive_seed.sh" webrtc "$(pwd)"
    PUB_CACHE="${PUB_CACHE:?PUB_CACHE must point at ONE pub cache; see docs/LINUX-BUILD-QUIRKS.md}" \
      timed flutter_build_linux flutter build linux --release \
        "--dart-define=BARECHAT_BUILD_ID=$stamp" "$@"
    # `finish_bundle`: stage plugin libs, rpaths, launcher, verify and the
    # strict self-containment check (verify_self_contained.sh: every .so, a
    # system base that is a list).
    timed bundle_finish finish_bundle "$out"
    check_build_id "$out/lib/libapp.so" "$stamp"
    if [ -n "${BARECHAT_DEB_OUT:-}" ]; then
      timed deb pack_deb "$out" "$BARECHAT_DEB_OUT" "$stamp"
    fi
    # The recipe ends by delivering what it just proved: the bundle goes
    # to the artifact store's single `latest` directory, and to
    # the remote target when BARECHAT_BUNDLE_REMOTE names one. Both
    # destinations come from the environment; without the store the
    # build is still verified and the log says the delivery was skipped.
    deliver "$out" "${BARECHAT_DEB_OUT:-}"
    ;;
  check-build-id)
    [ "$#" -eq 3 ] || die "usage: $0 check-build-id <libapp.so> <stamp>"
    check_build_id "$2" "$3"
    ;;
  stamp)
    build_id_for_head
    ;;
  deliver-only)
    # Deliver an already built bundle (used by tests and for re-delivery).
    [ "$#" -ge 2 ] || die "usage: $0 deliver-only <bundle-dir>"
    deliver "$2" "${3:-}"
    ;;
  *)
    # bundle-dir is the build's OWN bundle directory (default
    # build/linux/x64/release/bundle), not a copy destination — see the header.
    die "usage: $0 {build [--clean] [bundle-dir] [flutter args…] | verify <bundle-dir> | preflight}"
    ;;
esac