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

## Rule for anything outside the tree

Do not mutate `~/.pub-cache` (or any other out-of-tree shared state) to make a build
pass. Vendor a fork under `third_party/` and add an override, as done for
`flutter_onnxruntime` and `receive_sharing_intent`. A pub-cache edit is invisible to
`git`, disappears on `flutter pub cache repair`, and makes the next clean machine
fail for no visible reason.
