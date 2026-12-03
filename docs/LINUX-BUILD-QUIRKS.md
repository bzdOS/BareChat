<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# Linux build quirks

Things that make the Linux desktop bundle behave differently from a local
`flutter run`, and that a headless/CI verification pass must know about. Kept
short on purpose: each entry names the artifact, the failing observation, and
where the fix lives.

## flutter_onnxruntime 1.8.5 — the shipped bundle loses the ONNX Runtime binary

**Symptom.** `flutter build linux --debug` compiles clean. The *installed bundle*
does not: `build/linux/x64/debug/bundle/lib/libonnxruntime.so` is a **dangling
symlink**, and a real end-user install (no local dev build cache) would crash the
instant sticker background removal — which sits on this package via
`image_background_remover`, REQ-EMOJI-021/023 — actually tried to load ONNX
Runtime.

**Root cause (upstream).** The ONNX Runtime 1.22.0 Linux release archive ships a
real 3-hop symlink chain:

```
lib/libonnxruntime.so        -> libonnxruntime.so.1        (symlink)
lib/libonnxruntime.so.1      -> libonnxruntime.so.1.22.0   (symlink)
lib/libonnxruntime.so.1.22.0                               (real ~21MB file)
lib/libonnxruntime_providers_shared.so                     (real file)
```

The plugin's `linux/CMakeLists.txt` resolves `ONNXRUNTIME_LIBRARY` to the top
symlink only, and that single path is the only thing added to the bundled-libraries
list. Flutter's generated `linux/CMakeLists.txt` populates the bundle with
`install(FILES <bundled_library> ...)`, which **preserves a symlink source as a
symlink** — it does not dereference it. So the bundle gets
`libonnxruntime.so -> libonnxruntime.so.1` whose target was never installed
anywhere: a dangling link. The real ~21MB binary is never even considered.

**Second, independent half of the same failure.** Even once the files are present
in the bundle, the plugin's own `.so` only worked on the dev machine: CMake gives a
just-built shared library a build-tree RUNPATH pointing at the downloaded ONNX
Runtime cache directory, and Flutter ships plugin `.so`s byte-for-byte (via
`install(FILES)`, not `install(TARGETS)`), so that dev-only RUNPATH is what clings
to the installed bundle. Without a fix the installed plugin keeps looking in a
directory that does not exist on the user's disk.

**Our fork (two patches).** Vendored at `third_party/flutter_onnxruntime`, wired in
via `dependency_overrides` in the root `pubspec.yaml` (REQ-EMOJI-023). Full writeup,
patch-by-patch, in `third_party/flutter_onnxruntime/PATCH.md`:

1. `linux/CMakeLists.txt` walks the *entire* symlink chain (CMake `IS_SYMLINK` /
   `file(READ_SYMLINK)`, no hardcoded hop count or literal `.so.1` name) and also
   bundles `libonnxruntime_providers_shared.so`, so the full chain reaches the
   bundle.
2. `set_target_properties(${PLUGIN_NAME} PROPERTIES BUILD_RPATH "$ORIGIN")` adds
   the plugin's own directory to its RUNPATH so the installed bundle resolves
   `libonnxruntime.so.1` from its sibling files instead of the absent dev build
   tree. `BUILD_RPATH`, not `INSTALL_RPATH`: the latter only takes effect through a
   real `install(TARGETS ...)` rpath rewrite, which Flutter never runs here.

**Falsification (must be reproduced, not assumed).** Build, then **hide the local
build-cache ONNX Runtime download directory** and run `ldd` against the shipped
bundle's binaries: the pre-patch state reports `libonnxruntime.so.1 => not found`;
with the patch it resolves from the bundle's own `lib/`. Restore the cache afterward
— real builds reuse it.

**Upstream status.** No matching upstream issue was found when the fork was made
(searched open and closed issues of `github.com/masicai/flutter_onnxruntime` for
`linux`, `symlink`, `bundle`, `dangling`, `libonnxruntime.so.1`, `packaging`,
`release build`). A draft issue is kept locally at
`docs/UPSTREAM-ISSUE-flutter_onnxruntime-linux-bundle.md`; it is **not sent** —
external communication goes through the owner only.

## flutter_webrtc 1.6.0 — the shipped bundle has no libwebrtc.so at all

**Symptom.** The bundle builds and runs on the machine that built it. On a clean
target the same bundle dies before it draws anything:

```
./barechat: error while loading shared libraries: libwebrtc.so: cannot open shared object file
```

`build/linux/x64/release/bundle/lib/` contains `libflutter_webrtc_plugin.so` and no
`libwebrtc.so` beside it.

**Root cause.** The WebRTC plugin keeps its library next to the plugin source, in a
build-cache directory it downloads itself, and links against it from there. Its
`RUNPATH` is `$ORIGIN` plus the absolute path of that directory on the build
machine. Flutter installs plugin `.so`s byte-for-byte, so the dev-only `RUNPATH`
rides along into the bundle — and because the build machine still has the download
directory, the library is found there and the failure stays invisible until the
bundle is copied somewhere else.

**Where the fix lives.** `tool/linux/build.sh` — `build` stages the library into
`bundle/lib/` from the same file the plugin linked against, and `verify` is the gate
(see below). Same class as the ONNX Runtime entry above: a plugin library that must
come along, and a `RUNPATH` that must not depend on the build machine.

## The gate: a bundle is verified by where it resolves, not by whether it runs

`tool/linux/build.sh verify <bundle-dir>` exists because "it starts here" answers
the wrong question. A build machine has the build tree, the plugin download caches
and the pub cache on disk, so it resolves libraries the target does not have.
Measured on the bundle above: one and the same bundle printed its version and
exited 0 on the build machine, and exited 127 on a clean target, over
`libwebrtc.so`.

So `verify` asks whether every dependency resolves **inside** the bundle, graded in
three tiers:

* system libraries (GTK, glib, gstreamer, pulse) are the target's business;
* a plugin library that resolves from the build tree is a **failure** only when the
  bundle does not carry that library itself — then there is nothing left to fall
  back to on the target;
* a dangling symlink, a `not found`, or a non-zero `--version` is always a failure.

Verified in both directions on the bundle that shipped: staged, it reports
`SELFCONTAINED` with the binary's sha256; with `libwebrtc.so` removed it fails
naming that library; with the ONNX symlink target removed it fails on the dangling
link.

## Open: the ONNX Runtime fork's chain-walk did not reach this build

The fork's patch 1 is described above as bundling the whole symlink chain plus
`libonnxruntime_providers_shared.so`. A release bundle built at `2d5b03d` with that
fork wired in (`flutter pub get` resolved `flutter_onnxruntime` to
`third_party/flutter_onnxruntime`) shipped neither: `bundle/lib/` held
`libonnxruntime.so -> libonnxruntime.so.1 -> libonnxruntime.so.1.22.0` with the
target absent, and no `libonnxruntime_providers_shared.so`, while the build tree's
`plugins/flutter_onnxruntime/` had all of them as real files. Whether the patch
regressed, or a step after it undoes the install, is not established — the bundle
was repaired by staging, not by rebuilding. Until someone reproduces it from a clean
build tree, treat the entry above as **unverified on this platform** and let
`verify` be the thing that decides.

## Clean node: what `tool/linux/build.sh build` needs before it starts

A fresh machine fails late and quietly without these. `build` now checks all of
them first, prints one block per missing item and exits with code 3 before any
compiling; `bash tool/linux/build.sh preflight` (or
`BARECHAT_LINUX_PREFLIGHT_ONLY=1 ... build`) runs only that check.

* On PATH: `flutter`, `cmake`, `ninja`, `git`, `patchelf` (RUNPATH
  normalisation; without it the run dies after the whole compile), `readelf`,
  `strings` (binutils), `ldd`, `sha256sum`, `tar`.
* `PUB_CACHE`: the one pub cache.
* `BARECHAT_ONNX_ARCHIVE` + `BARECHAT_ONNX_SHA256` and
  `BARECHAT_WEBRTC_ARCHIVE` + `BARECHAT_WEBRTC_SHA256`: the pinned archives and
  their sha256 (64 lowercase hex). Never downloaded.
* The prebuilt Rust core: `BARECHAT_CORE_STORE` (default
  `<repo>/../barechat-core/store`) must exist. Only with
  `BARECHAT_CORE_BUILD_FROM_SOURCE=1` is `cargo` needed on PATH instead.
* Optional, reported as WARN: `BARECHAT_BUNDLE_STORE`. Without it the bundle is
  built and verified but not delivered: no `latest/`, no `BASE.txt`, no
  `MANIFEST.sha256`. Set it (needs `rsync`) to archive every build.
  `rsync`, `ssh` and `dpkg-deb` are required only when
  `BARECHAT_BUNDLE_STORE`, `BARECHAT_BUNDLE_REMOTE` or `BARECHAT_DEB_OUT` ask
  for them.

Test: `bash tool/linux/test_build_preflight.sh`.

## Rule for anything outside the tree

Do not mutate `~/.pub-cache` (or any other out-of-tree shared state) to make a build
pass. Vendor a fork under `third_party/` and add an override, as done for
`flutter_onnxruntime` and `receive_sharing_intent`. A pub-cache edit is invisible to
`git`, disappears on `flutter pub cache repair`, and makes the next clean machine
fail for no visible reason.

## Accepting a branch

Leads accept branches only through `scripts/accept_in_tree.sh <rev> -- <command...>`.
It runs the command in a detached throwaway worktree and always removes it with
`git worktree remove` (never `rm -rf`), printing one `ACCEPT-TREE:` summary line.
Hand-made trees are not allowed: one could not be deleted and left 177 MB behind.

## Smoke-testing the .deb

`scripts/deb-in-container.sh <path.deb> [image]` installs the .deb into a throwaway, network-less container from a locally present image (default ubuntu:24.04, never pulled) and checks dpkg status, the binary, `ldd`, desktop file and icon. Test: `scripts/test_deb_in_container.py` (fake docker).
