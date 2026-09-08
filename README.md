<!--
SPDX-FileCopyrightText: 2019-Present Christian Kußowski
SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# BareChat

**The no-nonsense [Matrix](https://matrix.org) client.**

BareChat is a Matrix client written in [Flutter](https://flutter.dev) on top of
[`matrix-rust-sdk`](https://github.com/matrix-org/matrix-rust-sdk), reached
through hand-written `dart:ffi` bindings. No web view, no Electron, no
JavaScript bridge — a Flutter UI talking directly to the same Rust SDK that
Element's own clients use.

It began as a fork of [FluffyChat](https://github.com/krille-chan/fluffychat)
and keeps its AGPL license, its Matrix feature depth, and much of its UI
lineage. What changed is the engine room: the pure-Dart `package:matrix` SDK was
replaced wholesale by `matrix-rust-sdk` behind a single FFI boundary
(`lib/barechat/backend/rust_sdk_backend.dart`), and the app layer was rebuilt
around it in `lib/barechat/`.

---

## Privacy

[PRIVACY.md](PRIVACY.md) states what the app stores, what it sends, and to whom
— per platform, including the cases where the answer is uncomfortable. On a
desktop with no keyring, message history is stored unencrypted; that is written
down there rather than left for someone to discover.

## Why

- **One Matrix implementation, in Rust.** Sync, E2EE (vodozemac), cross-signing,
  key backup, and the sqlite store all live in `matrix-rust-sdk` — not in a
  second, independently-maintained Dart reimplementation of the spec.
- **Small surface.** No web target, no analytics, no telemetry, no crash
  reporter phoning home, no Google Play Services — push goes through UnifiedPush.
- **Every claim is checked.** The `requirements/` tree holds a machine-readable
  requirement map and a code audit with an explicit verdict and cited evidence
  for each entry. See [Requirements audit](#requirements-audit) below.

## Features

- 📩 Messages, images, files, replies, edits, reactions, threads
- 🔐 End-to-end encryption, emoji verification, cross-signing, encrypted key backup
- 🎙️ Voice messages · 📹 video & voice calls (WebRTC)
- 📍 One-shot location pins and live location sharing on an embedded OpenStreetMap view
- 🔔 Push notifications via UnifiedPush — no Google Play Services dependency
- 💬 Unlimited private/public group chats, public channels, 🌌 Spaces
- 🛠️ Full group moderation — power levels, bans, ignores, room settings
- 🔍 Server-side and local search, message filtering
- 🌙 Dark mode, OLED pure-black theme, 🎨 Material You dynamic color, custom wallpapers
- 😄 Custom emotes and sticker packs
- 🔒 App lock with biometrics
- 🔄 Interoperable with Element, Nheko, NeoChat, and every other Matrix client

## Platform support

| Platform | State |
| --- | --- |
| **Android** | Supported. Primary development and test target. |
| **Linux** | Supported (x64 + arm64; tar.gz, `.deb`, snap). |
| **Windows** | Supported. Builds and runs; login/sync/send verified against a live homeserver. Packaging: see [`windows/README-packaging.md`](windows/README-packaging.md). |
| **iOS / macOS** | Build scaffolding is present and the Rust core cross-compiles, but no release has been produced or verified. Treat as unsupported. |
| **Web** | **Not supported** — the FFI backend has no web implementation. See [Web](#web-not-supported). |

## Installation

No public release channel exists yet. Build from source (below) until one does.

## How to build

You need [Flutter](https://flutter.dev) `3.44.7` (the version pinned in
[`.tool_versions.yaml`](.tool_versions.yaml)) and a [Rust](https://www.rust-lang.org/tools/install)
stable toolchain. The Rust core is built automatically as part of the Flutter
build on Android, Linux, and Windows — you do not need to run `cargo` yourself.

```bash
git clone https://github.com/bzdOS/BareChat.git
cd BareChat
flutter pub get
flutter run           # debug, on whatever device is attached
```

Push notifications go through [UnifiedPush](https://unifiedpush.org) only.
FluffyChat's optional Firebase Cloud Messaging path did not survive the Rust
rewrite — `scripts/add-firebase-messaging.sh` is kept for reference but no longer
works, and `android/app/src/main/kotlin/im/barechat/FcmPushService.kt` is
commented out with no Dart counterpart. No Google Play Services dependency, and
nothing to enable.

### Android

```bash
flutter build apk --release
```

Release builds are minified and resource-shrunk by R8
(`android/app/build.gradle.kts`). Signing falls back to a checked-in
`dummy.keystore` unless you supply your own `android/key.properties`; real
release signing happens in CI from repository secrets.

### Linux

```bash
sudo apt install libjsoncpp-dev libsecret-1-dev librhash-dev libwebkit2gtk-4.1-dev lld
flutter build linux --release
```

`scripts/build-deb.sh` turns that output into a `.deb`.

### Windows

Needs Visual Studio 2022 with the "Desktop development with C++" workload, plus
[NASM](https://www.nasm.us/) on `PATH` (`choco install nasm`) — vodozemac's
assembly backend requires it.

```powershell
flutter build windows --release
```

`windows/CMakeLists.txt` drives `cargo build` and installs `barechat_core.dll`
next to the executable, so no separate Rust step is needed. For zip / installer
/ MSIX packaging see [`windows/README-packaging.md`](windows/README-packaging.md).

### iOS / iPadOS

* A Mac with Xcode, set up for Xcode-managed app signing
* For automatic install to connected devices, Apple Configurator with the
  Automation Tools (`cfgutil`) enabled
* Environment variables:
    * `FLUFFYCHAT_NEW_TEAM` — the Apple Developer team your certificates live under
    * `FLUFFYCHAT_NEW_GROUP` — the group App IDs live under (e.g. `com.example.barechat`)
    * `FLUFFYCHAT_INSTALL_IPA` — set to `1` to deploy the IPA to connected devices
* Run `./scripts/build-ios.sh`

Untested on this fork — see the platform table above.

### Web (not supported)

BareChat does **not** support `flutter build web`, and running that command will
fail to compile. The Matrix backend is implemented via hand-written `dart:ffi`
bindings to `matrix-rust-sdk` (`lib/barechat/backend/rust_sdk_backend.dart`), and
`dart:ffi` has no implementation on Flutter's web target — nor does `dart:io`,
which several other modules (voice messages, image download, EXIF stripping,
account storage) also depend on unconditionally. Reaching either import while
compiling for web is a hard compile-time failure, not a runtime bug.

Upstream FluffyChat used a pure-Dart Matrix SDK with a separate web bridge
(`web/native_executor.dart` + vodozemac WASM bindings); that bridge was removed
as dead code when BareChat moved to the Rust/FFI backend, and was never
replaced. Supporting web again would mean shipping a real WASM build of
`matrix-rust-sdk` with a `package:js`-style bridge — a second backend
implementation, not a small fix. The `web/` directory and its icons/manifest are
left in place as harmless platform scaffolding, not wired to a working build.

## Architecture

```
lib/                       Flutter app
├─ barechat/
│  ├─ backend/             the FFI boundary — every call into Rust goes here
│  ├─ features/            feature-level logic (deep links, push, media, …)
│  ├─ ui/                  BareChat's own screens and widgets
│  └─ generated/           generated code (feature list, …) — do not hand-edit
└─ …                       UI inherited from FluffyChat, progressively replaced

native/barechat_core/      Rust crate: cdylib over matrix-rust-sdk
requirements/              requirement map + code audit (see below)
test/barechat/             widget/unit tests for the BareChat layer
```

The FFI boundary is deliberately narrow and synchronous-plus-polling: Rust owns
every long-running task (sync loops, sends, uploads) and Dart polls for
completion, so no Rust code ever runs on Dart's main isolate and no Dart
callback is ever invoked from a Rust thread. [`HANDOFF.md`](HANDOFF.md) documents
the FFI patterns, the async-job convention, and how to add a feature.

## Requirements audit

`requirements/map/*.xml` states each requirement as Actor–Action–Goal–Verify.
`requirements/audit/*.xml` gives each one a verdict — `implemented`, `missing`,
`closed`, or `unclear` — with quoted code evidence and, where relevant, an
explicit gap. A requirement is only `implemented` when there is evidence it
actually works, not merely that plausible-looking code exists; anything
unverified stays `missing`. There is no `partial` verdict: every requirement is
split until each half can be answered decisively.

Current state — **385 requirements: 327 implemented, 42 missing, 10 closed, 6 unclear, 0 partial.**

The `implemented` set is what generates the in-app "What's New" feature list:

```bash
python3 scripts/regen_features.py --write   # audit -> requirements/features.xml
dart run tool/gen.dart                      # features.xml -> Dart
```

## Tests

```bash
flutter test              # unit + widget tests
flutter analyze lib/barechat/
cargo test --manifest-path native/barechat_core/Cargo.toml
```

Integration tests need Docker (they spin up a real Synapse homeserver):

```bash
./scripts/prepare_integration_test.sh
flutter test integration_test/mobile_test.dart
```

## Contributing

See [`CONTRIBUTING.md`](CONTRIBUTING.md). Security issues: [`SECURITY.md`](SECURITY.md).

## License

AGPL-3.0-or-later. See [`LICENSE`](LICENSE) and the per-file `SPDX-FileCopyrightText`
headers; the repository is [REUSE](https://reuse.software/)-compliant.

BareChat is a fork of [FluffyChat](https://github.com/krille-chan/fluffychat) by
Christian Kußowski and the FluffyChat contributors, and inherits their copyright
alongside its own.

## Special thanks

* [Fabiyamada](https://github.com/fabiyamada) — graphics design, the original logo and banner
* [Advocatux](https://github.com/advocatux) — Spanish translation
* MTRNord and Sorunome — development
* Every FluffyChat translator and tester
* [WoodenBeaver](https://github.com/madsrh/WoodenBeaver) sound theme — notification sound
* The Matrix Foundation, for the [SAS emoji translations](https://github.com/matrix-org/matrix-spec/blob/main/data-definitions/sas-emoji.json) used in emoji verification (Apache-2.0)
* The `matrix-rust-sdk` team, whose SDK this app is built on
