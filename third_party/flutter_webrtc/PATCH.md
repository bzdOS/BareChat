# Local fork: flutter_webrtc 1.6.0 + Windows close-crash fix

## Origin and exact list of differences

The base is the unmodified flutter_webrtc 1.6.0 package from pub.dev, the
archive with sha256 `e997161d7da3adedd3d430691b20931b0b4d96fa48bb60938d9ba0bf6fca98be`
(the value `pubspec.lock` carried for it before the override; it is also what
the pub cache stored as the archive hash). Compared with that package, the
fork differs in exactly these ways, checked with a recursive diff:

Changed files (three, all C++):
- `common/cpp/include/flutter_common.h` (anchor `BARECHAT_PLUGIN_SHUTDOWN_FLAG`:
  declaration of `SetPluginShuttingDown`)
- `common/cpp/src/flutter_common.cc` (anchors `BARECHAT_PLUGIN_SHUTDOWN_FLAG`:
  the flag and its setter; `BARECHAT_CHANNEL_DTOR_GUARD`: the destructor check)
- `windows/flutter_webrtc_plugin.cc` (anchors `BARECHAT_PLUGIN_DTOR_SETS_FLAG`
  and `BARECHAT_PLUGIN_CTOR_CLEARS_FLAG`)

Each anchor is a pair of `START_<name>` / `END_<name>` comment markers around
BareChat's lines, with a short contract. The markers are comments only; a
refresh (see below) can find the three places by searching for `BARECHAT_`.
The Windows build step that supplies the libwebrtc zip is marked the same way
in `tool/windows/build.ps1` (`VENDOR_LIBWEBRTC_ZIP`).

Added: this `PATCH.md`.

Left out of the copy (build products that the package's own CMake fetches at
configure time): `third_party/downloads/` and `third_party/libwebrtc/`.
Nothing else was removed. In particular the `example/` tree is untouched
(its `generated*` registrant files are the package's own), and `ios/Assets` is
an empty directory in the original as well (git does not keep an empty
directory, so it is absent here).

`LICENSE` and `NOTICE` of the package are unchanged and stay in the fork.

## Why this fork exists

Every close of the BareChat window on Windows crashed the process:
exception 0xc0000005 in `flutter_windows.dll` at offset 0x14f27, then exit
code 0xc000041d, and a pair of Application-log events (id 1000, faulting
module `flutter_windows.dll`). It happened on every close, not intermittently.

### Where it was narrowed down

A minimal Flutter app (`bc_min`) with plugins switched on and off:

- with the single plugin flutter_webrtc 1.6.0: crashes on every close;
- with the 17 other native plugins and without flutter_webrtc: no crash.

The Windows runner of BareChat is not involved. With the unpatched 1.6.0 as
the control, three closes in a row gave three crashes (exit code 0xc000041d,
six id-1000 events, offset 0x14f27 each time).

### Root cause (from the source, confirmed by the test below)

The only change in the shared C++ code between flutter_webrtc 1.5.2 and 1.6.0
that touches the engine during teardown is in `common/cpp/src/flutter_common.cc`:

```
1.5.2:  virtual ~EventChannelProxyImpl() {}
1.6.0:  virtual ~EventChannelProxyImpl() { channel_->SetStreamHandler(nullptr); }
```

The plugin object is owned by the plugin registrar and is destroyed while the
engine itself is being destroyed. Its members are destroyed from `webrtc_`
downwards, which destroys every `EventChannelProxy` (the global event channel,
one per peer connection, per video renderer, per frame cryptor). Each one now
calls `SetStreamHandler(nullptr)`, which goes through the engine's messenger
to unregister the channel handler, when no engine is behind the messenger any
more. That call is what faults inside `flutter_windows.dll`.

What is and is not proven: the fault offset 0x14f27 is inside the engine DLL
and no symbols for it were available, so the faulting call was not read from a
stack. What is proven by experiment is that the crash disappears with exactly
this change (and only this change) in the plugin, and returns with the
unpatched 1.6.0; see Evidence.

## The patch

The unregistering is not simply removed: while the engine is alive it is
needed, because a peer connection, renderer or cryptor can be closed mid-session
and its channel destroyed, and Dart must not be left holding a handler that
points at freed memory.

- `common/cpp/include/flutter_common.h`, `common/cpp/src/flutter_common.cc`:
  a process-wide atomic flag and a static `EventChannelProxy::SetPluginShuttingDown(bool)`.
  `~EventChannelProxyImpl` still calls `channel_->SetStreamHandler(nullptr)`,
  but skips it while the flag is set.
- `windows/flutter_webrtc_plugin.cc`: the plugin constructor clears the flag
  and the plugin destructor sets it first, before any member is destroyed.

Call path of the normal (engine alive) unregistering, unchanged from 1.6.0:
`FlutterWebRTC` -> `PeerConnectionObserver` / `FlutterVideoRenderer` /
`FlutterFrameCryptor` destroyed (for example `RemovePeerConnectionForId`,
renderer dispose) -> `~EventChannelProxyImpl` -> flag is false ->
`SetStreamHandler(nullptr)`.

Only the plugin destructor sets the flag, so the Linux plugin, which has its
own plugin class, behaves exactly as upstream.

## Evidence

See the table of runs in the task report: bc_min with the unpatched 1.6.0
crashes on every close; bc_min with this fork closes cleanly (exit code 0, no
id-1000 events); the full BareChat build from this branch closes cleanly too.

## Build note: where the libwebrtc prebuilt zip comes from

The fork contains no libwebrtc binaries (the pub.dev package does not either;
its `third_party/CMakeLists.txt` fetches them at configure time). With the
`path:` override that CMake now lives in this directory, so the zip has to be
at `third_party/flutter_webrtc/third_party/downloads/<asset>.zip`, or the
configure step tries the network. Downloaded and extracted files are
git-ignored (`/third_party/flutter_webrtc/third_party/downloads/` and
`.../libwebrtc/` in the root `.gitignore`).

| Platform | Asset | Where it is placed |
| --- | --- | --- |
| Windows (offline guest) | `libwebrtc-win-x64-release.zip` | `tool/windows/build.ps1` copies it from the pub cache, `hosted\pub.dev\flutter_webrtc-<version from this pubspec>\third_party\downloads`, into the fork's `third_party\downloads` before `flutter build`, logs the copy, and stops with an explicit error if neither the fork nor the pub cache has it. No download. |
| Flatpak (offline sandbox) | `libwebrtc-linux-x64-release.zip` | `flatpak/im.barechat.BareChat.yml` fetches the upstream `libwebrtc-linux-x64-release.zip` (sha256-pinned) into `flatpak/vendor/` and stages it into `third_party/flutter_webrtc/third_party/downloads` (and into a pub-cache `flutter_webrtc-*` directory if one ever exists again); the `staged=1` check still fails the build loudly if no directory matched. `flatpak/vendor/pubspec-sources.json` was regenerated from `pubspec.lock` with `pubspec_to_flatpak_sources.py`: the only change is that the two `flutter_webrtc-1.6.0` entries (hosted archive and its hash) are gone, because a `path` dependency is not fetched from pub.dev (the same way `flutter_onnxruntime` and `receive_sharing_intent` already are not). The fork itself reaches the sandbox with the source tree (`path: ..`). |
| Linux (host or CI with network) | `libwebrtc-linux-x64-release.zip` | Downloaded by the fork's CMake into `third_party/flutter_webrtc/third_party/downloads` on first configure. `tool/linux/build.sh` was not changed by this patch; it looks for the plugin under `linux/flutter/ephemeral/.plugin_symlinks/flutter_webrtc`, which now resolves to this directory. |
| Android | none | The plugin's Android part is Gradle/Kotlin and is unchanged. |
| iOS | out of scope | `ios/Assets` is empty in the original 1.6.0 package too (git does not track an empty directory, so it is absent in the fork). The fork was verified for Windows only; nothing was changed in the iOS part. |

The Linux plugin class does not call the new flag function, so Linux behaves
exactly as upstream.

## Licensing

The package is MIT (copyright line as in its `LICENSE`). A few files carry
another license in their own header (the Apache-2.0 files named in `NOTICE`
and two LiveKit helpers, the Flutter-authors BSD files, svpng, the WebRTC
project header, the Sony example runner); `REUSE.toml` annotates those
separately and every other file with the package-wide MIT entry. This
`PATCH.md` is BareChat's own text (AGPL-3.0-or-later). The three edited C++
files stay MIT: the edits are small additions to MIT files.

## How to refresh the copy

1. Take the new version from the pub cache (`flutter_webrtc-<version>`), copy it
   over this directory the same way as now: everything except
   `third_party/downloads` and `third_party/libwebrtc`, keeping this `PATCH.md`.
2. Re-apply the change in the three places listed above: the flag and
   `SetPluginShuttingDown` in `flutter_common.h`/`flutter_common.cc` with the
   check in `~EventChannelProxyImpl`, and the flag calls in the constructor and
   destructor of `FlutterWebRTCPluginImpl` in `windows/flutter_webrtc_plugin.cc`.
   If upstream already skips the handler removal during teardown, remove the
   fork instead (see below).
3. Update `pubspec.lock` (`flutter pub get --offline`) and the version in
   `pubspec.yaml` if it changed; regenerate `flatpak/vendor/pubspec-sources.json`
   with `flatpak/vendor/pubspec_to_flatpak_sources.py` from the new lock.
4. Check the libwebrtc zips: the version in
   `third_party/libwebrtc_version.ini` may have changed, so the Windows zip in
   the guest pub cache and the libwebrtc URL and sha256 in
   `flatpak/im.barechat.BareChat.yml` must match it; the Windows step in `tool/windows/build.ps1` looks the zip up
   by this pubspec's version.
5. Re-check `REUSE.toml` (new files with their own license headers) with
   `reuse lint --lines`: no line for `third_party/flutter_webrtc/`.
6. On Windows run a minimal app with only this plugin and the unpatched package
   as the control (the control must still crash on close, otherwise the run
   proves nothing), then the full BareChat: 5 window closes in a row, exit code
   0 each time, no Application-log event 1000.

## When this can be removed

When upstream flutter_webrtc fixes the teardown of `EventChannelProxyImpl`
(skips or reorders the handler removal during plugin destruction) in a
published release, and bumps past 1.6.0. Then delete this directory, the
`flutter_webrtc` entry in `dependency_overrides`, the `.gitignore` lines and
the libwebrtc step in `tool/windows/build.ps1`. No upstream issue was located
from this environment (no network), so none is linked.
