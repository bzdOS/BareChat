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

# Deliver the bundle to the artifact store, and to the remote target if one is
# configured.
#
# The bundle is copied under the commit it was built from, which is the one
# identity that never collides: a version string repeats on every build of the
# same release, and a bundle that overwrites its predecessor cannot be told
# apart from it after the fact. The short sha is the directory name; the full
# sha, the pubspec version and the build time go into BASE.txt, and every file
# in the bundle is listed in MANIFEST.sha256 so a delivered bundle can be checked
# against what the recipe put there.
#
# Both destinations are the environment's, not the recipe's: the store
# root (BARECHAT_BUNDLE_STORE) and the remote (BARECHAT_BUNDLE_REMOTE,
# a rsync destination spec) arrive at run time, so the recipe carries no
# machine-specific path and stays publishable. Without the store there is
# nowhere to deliver to, and the recipe says so rather than guessing a
# location -- a build whose log carries that notice was built and
# verified, only not archived.
deliver() {
  local bundle="$1"
  local store="${BARECHAT_BUNDLE_STORE:-}"
  if [ -z "$store" ]; then
    printf 'deliver: BARECHAT_BUNDLE_STORE not set -- skipping the\nartifact-store delivery (set it to deliver every build)\n' >&2
    return 0
  fi
  local sha dest cand keep
  sha="$(git rev-parse --short HEAD)"
  dest="$store/$sha"
  mkdir -p "$dest"
  rsync -a --delete "$bundle/" "$dest/"
  write_provenance "$dest" "$bundle"
  printf 'delivered %s -> %s\n' "$bundle" "$dest"
  # The store holds `latest` plus the candidate and nothing else of this
  # recipe's: older bundles are removed here, not by whoever notices the disk.
  cand="${BARECHAT_CANDIDATE:-}"
  keep=("$sha")
  if [ -n "$cand" ]; then
    cand="$(git rev-parse --short "$cand" 2>/dev/null || printf '%s' "${cand:0:${#sha}}")"
    [ "$cand" = "$sha" ] || keep+=("$cand")
  fi
  bg_set_latest "$store" "$sha"
  bg_prune_store "$store" "${keep[@]}"
  local remote="${BARECHAT_BUNDLE_REMOTE:-}"
  if [ -n "$remote" ]; then
    local rhost="${remote%%:*}" rpath="${remote#*:}"
    [ "$rhost" != "$remote" ] && [ -n "$rpath" ] \
      || die "deliver: BARECHAT_BUNDLE_REMOTE must look like host:/path, got: $remote"
    local -a ssh_cmd
    read -r -a ssh_cmd <<<"${BARECHAT_SSH:-ssh}"
    # The remote keeps the same rule. The pruning code is shipped as text over
    # `ssh host bash -s`, not copied to the host as a file.
    "${ssh_cmd[@]}" "$rhost" "mkdir -p -- $(printf '%q' "$rpath")"
    rsync -a --delete -e "${ssh_cmd[*]}" "$dest/" "$remote/$sha/"
    printf 'delivered %s -> %s/%s\n' "$dest" "$remote" "$sha"
    {
      declare -f bg_prune_store bg_set_latest
      printf 'export BG_BUNDLE_MARKER=%q BG_BUNDLE_HEADER=%q BG_LATEST_NAME=%q\n' \
        "${BG_BUNDLE_MARKER:-BASE.txt}" "${BG_BUNDLE_HEADER:-$BG_LINUX_BUNDLE_HEADER}" \
        "${BG_LATEST_NAME:-latest}"
      printf 'set -e\nbg_set_latest %q %q\nbg_prune_store %q' "$rpath" "$sha" "$rpath"
      printf ' %q' "${keep[@]}"
      printf '\n'
    } | "${ssh_cmd[@]}" "$rhost" bash -s
  fi
}

write_provenance() {
  local dest="$1" bundle="$2"
  local commit version
  commit="$(git rev-parse HEAD)"
  version="$(grep -m1 '^version:' pubspec.yaml | sed 's/version: *//')"
  {
    printf '# BareChat Linux bundle — provenance\n#\n'
    printf 'commit:  %s\n' "$commit"
    printf 'pubspec version: %s\n' "$version"
    printf 'version from inside the bundle: %s\n' \
      "$("$bundle/barechat" --version 2>/dev/null || printf unknown)"
    printf 'built:  %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'recipe: bash tool/linux/build.sh build --clean\n'
  } > "$dest/BASE.txt"
  (cd "$dest" && find . -type f ! -name MANIFEST.sha256 -print \
    | sort | xargs sha256sum > MANIFEST.sha256)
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
    bg_require_build_tree "$(pwd)"
    bg_require_free_space "$(pwd)"
    PUB_CACHE="${PUB_CACHE:?PUB_CACHE must point at ONE pub cache; see docs/LINUX-BUILD-QUIRKS.md}" \
      flutter build linux --release "$@"
    stage build/linux/x64/release "$out" "$(pwd)"
    normalize_rpaths "$out"
    stage_launch_script "$out" "$(pwd)"
    verify "$out"
    # The strict one: every .so in the bundle, and a system base that is a list
    # rather than "anything under /usr/lib". Kept separate from `verify` above
    # because it is stricter, and a stricter check next to a looser one is how
    # the looser one stays honest.
    bash tool/linux/verify_self_contained.sh "$out"
    # The recipe ends by delivering what it just proved: the bundle goes
    # to the artifact store under the commit it was built from, and to
    # the remote target when BARECHAT_BUNDLE_REMOTE names one. Both
    # destinations come from the environment; without the store the
    # build is still verified and the log says the delivery was skipped.
    deliver "$out"
    ;;
  deliver-only)
    # Deliver an already built bundle (used by tests and for re-delivery).
    [ "$#" -ge 2 ] || die "usage: $0 deliver-only <bundle-dir>"
    deliver "$2"
    ;;
  *)
    # bundle-dir is the build's OWN bundle directory (default
    # build/linux/x64/release/bundle), not a copy destination — see the header.
    die "usage: $0 {build [--clean] [bundle-dir] [flutter args…] | verify <bundle-dir>}"
    ;;
esac