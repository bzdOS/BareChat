# Local fork: flutter_onnxruntime 1.8.5 + Linux bundling fix

## Why this fork exists (REQ-EMOJI-023, Linux desktop half)

REQ-EMOJI-021 wires `image_background_remover` (on top of this package) in
behind a DI/test seam for real ML-based sticker background removal
(`removeBackgroundAutomatically` in
`lib/barechat/features/sticker_background_removal.dart`). A prior
investigation pass found Linux desktop's `flutter build linux --debug`
compiles clean, but the *shipped bundle* is broken:
`build/linux/x64/debug/bundle/lib/libonnxruntime.so` is a **dangling
symlink** — the real ~21MB `libonnxruntime.so.1.22.0` binary (and its
`libonnxruntime_providers_shared.so` companion) never reach the bundle at
all. A real end-user install (no local dev build cache on their machine)
would crash the instant background removal actually tried to run.

## Root cause

The upstream ONNX Runtime 1.22.0 Linux release archive ships a real
3-hop symlink chain in its `lib/` directory:

```
lib/libonnxruntime.so         -> libonnxruntime.so.1        (symlink)
lib/libonnxruntime.so.1       -> libonnxruntime.so.1.22.0   (symlink)
lib/libonnxruntime.so.1.22.0                                (real ~21MB file)
lib/libonnxruntime_providers_shared.so                      (real file, not a symlink)
```

This plugin's own `linux/CMakeLists.txt` (the "Option 2: Download ONNX
Runtime" branch, used whenever no system-installed ONNX Runtime is found
via pkg-config) resolves `ONNXRUNTIME_LIBRARY` to exactly one path —
`${ONNXRUNTIME_EXTRACT_DIR}/lib/libonnxruntime.so`, the *top* symlink —
and that single path is the only thing ever added to
`flutter_onnxruntime_bundled_libraries` (both the one Flutter's own
generated `linux/CMakeLists.txt` reads via
`install(FILES "${bundled_library}" ...)` to populate the shipped
bundle's `lib/` directory, and the one this plugin's own
`add_custom_command(POST_BUILD ... copy_if_different ...)` step uses for
its own build-directory copy).

`install(FILES <symlink-path>)` preserves a symlink source as a symlink
with the same relative target string — it does not dereference it into a
plain content copy. So the shipped bundle ends up with a
`libonnxruntime.so -> libonnxruntime.so.1` symlink whose target,
`libonnxruntime.so.1`, was never itself installed anywhere in the same
directory — a dangling link, exactly as the prior pass's `ldd`
falsification showed (`libonnxruntime.so.1 => not found` once the local
build-cache copy was hidden). The real `libonnxruntime.so.1.22.0` binary
and the `libonnxruntime_providers_shared.so` companion are never even
considered by the CMake logic at all — only the top symlink's `EXISTS`
check runs, and nothing after that walks (or even looks at) what it
points to.

## The patch

`linux/CMakeLists.txt` only, immediately after `ONNXRUNTIME_LIBRARY` is
resolved to the top symlink path:

- Walks the *entire* symlink chain starting from `ONNXRUNTIME_LIBRARY`,
  using CMake's own `IS_SYMLINK` / `file(READ_SYMLINK ...)` primitives
  (not a hardcoded hop count or a literal `libonnxruntime.so.1` name, so
  a future `ONNXRUNTIME_VERSION` bump that changes the chain's depth or
  naming doesn't silently regress this again), collecting every hop —
  both symlinks and the final real file — into a new
  `ONNXRUNTIME_BUNDLE_FILES` list.
- Also adds `libonnxruntime_providers_shared.so` from the same `lib/`
  directory to that list, when the release ships it (it has no `NEEDED`
  entry in `libonnxruntime.so.1.22.0` itself — confirmed with `ldd` — so
  ONNX Runtime dlopen()s it on demand for certain execution providers
  rather than linking it at build time; a missing copy would never
  surface as a build/link failure, only as a runtime failure the first
  time such a provider is actually requested).
- Both places that previously used the single `ONNXRUNTIME_LIBRARY` path
  for bundling (the post-build `copy_if_different` command, and the final
  `flutter_onnxruntime_bundled_libraries`/`bundled_libs` assignment
  consumed by the app's own `linux/CMakeLists.txt`) now use
  `ONNXRUNTIME_BUNDLE_FILES` instead. `target_link_libraries` (linking)
  is untouched — it still links against just the top symlink's name,
  which is correct and unrelated to this bug.

### Patch 2 — `BUILD_RPATH "$ORIGIN"` on the plugin target

Bundling the chain (patch 1) is necessary but not sufficient. CMake gives a
just-built shared library a build-tree RUNPATH containing the absolute
path of everything it was linked against — here, the downloaded ONNX
Runtime's cache directory under this build tree
(`.../build/linux/x64/<mode>/plugins/flutter_onnxruntime/onnxruntime/
onnxruntime-linux-x64-1.22.0/lib`). Flutter's generated `linux/CMakeLists.txt`
bundles plugin shared libraries with `install(FILES "$<TARGET_FILE:...>" ...)`,
never `install(TARGETS ...)`, so that raw build-tree RUNPATH ships inside the
final app bundle byte-for-byte. A real end-user's machine has no such build
tree, so the installed plugin `.so` would keep looking for ONNX Runtime in a
directory that does not exist on their disk instead of falling back to the
sibling files in the bundle's own `lib/`.

`set_target_properties(${PLUGIN_NAME} PROPERTIES BUILD_RPATH "$ORIGIN")`
(`linux/CMakeLists.txt:275`) adds `$ORIGIN` — "this shared library's own
directory at load time" — to that RUNPATH, alongside CMake's automatic
absolute entries rather than replacing them. Local/dev-tree runs via
`flutter run` keep working exactly as before, and an installed bundle (dev
build cache absent) now resolves `libonnxruntime.so.1` from the same `lib/`
directory this plugin's own `.so` ships in.

`BUILD_RPATH`, not `INSTALL_RPATH`: the latter only takes effect through a real
`install(TARGETS ...)` / `cmake --install` rpath rewrite, which never runs in
Flutter's Linux packaging flow.

Nothing else in the plugin changed — the "Option 1: system-installed ONNX
Runtime" path (`USE_SYSTEM_ONNXRUNTIME`) is untouched, since it
deliberately does not bundle anything (the system package manager owns
that copy).

No matching upstream issue was found: searched
github.com/masicai/flutter_onnxruntime's issues (open and closed) for
`linux`, `symlink`, `bundle`, `dangling`, `libonnxruntime.so.1`,
`packaging`, `release build` — nothing describes this defect. None is
linked here because none exists.

## Falsification (same method the prior pass used)

1. `flutter build linux --debug` with this patch — real clang/cmake/ninja
   toolchain, ONNX Runtime 1.22.0 downloaded fresh and linked for real.
2. Inspect `build/linux/x64/debug/bundle/lib/` directly: confirm
   `libonnxruntime.so`, `libonnxruntime.so.1`, and
   `libonnxruntime.so.1.22.0` are all now present (the first two as
   symlinks reconstructing the original chain, the last a real ~21MB
   file), plus `libonnxruntime_providers_shared.so`.
3. Temporarily move aside the local build-cache download directory that
   the *un-patched* plugin would have (silently) depended on for runtime
   resolution
   (`build/linux/x64/debug/plugins/flutter_onnxruntime/onnxruntime/`), so
   only the shipped bundle's own copy could possibly satisfy a dynamic
   link.
4. Run `ldd` against the shipped bundle's binaries with that build-cache
   directory hidden: it now resolves `libonnxruntime.so.1` from the
   bundle's own `lib/` directory instead of reporting "not found".
5. Restore the build-cache directory afterward (this is a real download
   cache other builds may still reuse, not a throwaway).

See this pass's own audit-entry evidence for the exact commands and
output.

## How to remove this fork

Once flutter_onnxruntime upstream ships a Linux `CMakeLists.txt` that
bundles the full symlink chain (or switches to a non-symlinked, single
real `.so` file) and BareChat upgrades past that release, drop
`third_party/flutter_onnxruntime/` and the `dependency_overrides` entry
in the root `pubspec.yaml`, and go back to the plain hosted
`flutter_onnxruntime` version resolved transitively via
`image_background_remover`.

## Android: ONNX Runtime native library is downloaded, not packaged

The app's `android/app/build.gradle.kts` excludes `**/libonnxruntime.so`
from the APK (about 18 MB on arm64). `FlutterOnnxruntimePlugin.kt` is
patched accordingly:

- New method-channel call `preloadNativeRuntime` (argument `path`, an
  absolute file path) runs `System.load(path)`. The library is then
  registered in the process under its soname `libonnxruntime.so`, so the
  `DT_NEEDED` entry of the still-packaged `libonnxruntime4j_jni.so` is
  satisfied when ORT Java's `OnnxRuntime.init()` calls
  `System.loadLibrary("onnxruntime4j_jni")` (on Android it loads nothing
  else; verified in the 1.23.0 `OnnxRuntime.class` bytecode).
- `OrtEnvironment.getEnvironment()` is no longer called in
  `onAttachedToEngine`. The `ortEnvironment` property creates it on first
  use and throws a clear `IllegalStateException` when the runtime was
  neither preloaded nor packaged in the APK.

Dart side: `lib/barechat/features/onnx_runtime_fetch.dart` downloads and
verifies the library, `sticker_background_removal.dart` calls the preload.
