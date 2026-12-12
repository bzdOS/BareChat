<!--
SPDX-FileCopyrightText: 2019-Present Christian Kußowski
SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# BareChat

**A no-nonsense [Matrix](https://matrix.org) client with built-in AI agents.**

BareChat is a Matrix client written in [Flutter](https://flutter.dev) on top of
[`matrix-rust-sdk`](https://github.com/matrix-org/matrix-rust-sdk), reached
through hand-written `dart:ffi` bindings. No web view, no Electron, no
JavaScript bridge — a Flutter UI talking directly to the same Rust SDK that
Element's own clients use.

It is also more than a client: it has built-in AI agents. You bring your own
API key for a model provider you choose, and chat with an agent that can set
reminders, look at the chats *you* open to it and, only after you confirm, write
a message for you. The agent is optional: nothing is sent to any model provider
until you save a key and ask it something. See [Agents](#agents).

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
down there rather than left for someone to discover. The same goes for the
agents: whatever an agent reads or you tell it goes to the model provider you
configured, and PRIVACY.md says exactly what, and how to keep it from happening.

## Why

- **One Matrix implementation, in Rust.** Sync, E2EE (vodozemac), cross-signing,
  key backup, and the sqlite store all live in `matrix-rust-sdk` — not in a
  second, independently-maintained Dart reimplementation of the spec.
- **Small surface.** No web target, no analytics, no telemetry, no crash
  reporter phoning home, no Google Play Services — push goes through UnifiedPush.
  The app has no server of its own: it talks to your homeserver and, if you turn
  an agent on, to the model provider you picked.
- **Agents that ask first.** The built-in agent runs on your own key. It reads a
  chat only after you opened that chat to it, and it sends a message only after
  you saw the exact room and text and pressed Send.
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
- 🤖 Built-in AI agents with your own key: several providers and models, reminders,
  reading chats you open to them, sending only after you confirm — see [Agents](#agents)
- 🔄 Interoperable with Element, Nheko, NeoChat, and every other Matrix client

## Agents

BareChat has a built-in AI agent: a chat inside the app with a language model,
which can also act through a few tools. It talks to a model provider **directly
from your device, with your own API key**. There is no BareChat service in
between and no account to create with the project.

**What it can do.** The built-in tools are: tell the model the device's local
date and time; set, list and cancel reminders; list your chats; read the latest
messages of one chat; search your messages; and send a text into an existing
room for you. The last two need a signed-in Matrix account; without one the
agent still works (the login screen has a button to it) but sees only its own
conversations. Several conversations are kept, each with its own provider and
model, and an agent reply can be turned into a task for a local hub (desktop,
below).

**Providers and models.** Anthropic (the Messages API; the offered models are a
fixed list, default `claude-sonnet-5-5`), OpenRouter, OpenCode Zen, OpenCode Go,
Command Code, Z.ai, Z.ai Coding Plan, and any OpenAI-compatible server you give a
base URL for (`https://`, or plain `http://` for a loopback address such as a
local Ollama or LM Studio). For the OpenAI-style providers the model list is
loaded from the provider once a key is saved; you can also type a model name.
Reasoning effort and the reply limit are settings. The model and provider are
chosen per conversation from the chip in the chat header.

**Setting up a key.** Open the app settings and tap *AI agents / API key*, pick a
provider, paste its key and save. A separate key is kept for each provider. The
key is stored in the platform secure storage (the same mechanism that holds the
store key and the app-lock PIN: Android Keystore, Windows DPAPI, the login
keyring on desktop Linux, the keychain on macOS and iOS), not in the app's
ordinary preferences. After writing, the app reads the key back; if the secure
storage refused it, the app says so and nothing is saved. The key is put only in
the authorization header of requests to the provider you chose.

**What leaves the device, and to whom.** Every request goes to the base URL of
the provider selected for that conversation (and, for a custom provider, to the
server you typed). It carries the conversation (what you wrote and what the
agent answered earlier), the descriptions of the available tools, the model name,
and the results of tools the agent ran in this request: for example the text of
messages it was allowed to read. Reading a chat sends that text to the provider;
the provider's own retention and training terms then apply, and BareChat cannot
vouch for them. Details and the uncomfortable cases are in
[PRIVACY.md](PRIVACY.md#agents).

**Tool use and confirmation.** The model asks to use a tool; the app runs it,
gives the result back to the model, and repeats, at most eight rounds per
message. Two things are guarded by a card you must answer:

- *Sending.* `send_message_to_contact` never runs on its own. The card shows the
  exact room and the exact text; **Send** sends it, **Decline** tells the model
  you declined and nothing is sent.
- *Reading.* A Matrix room is closed to the agent until you say yes the first
  time it asks to read it; the answer is remembered per room and can be taken
  back in the agent settings. Your own conversations with the agent are always
  open to it.

Listing chats, telling the time and reminders do not ask. The chat list the
agent gets holds the names and unread counts of all your chats, and a message
preview only for chats you opened to it. Message text that the
agent reads is marked to the model as untrusted data, but a model can still be
fooled by text in a chat; that is why the one outward action, sending, has its
own confirmation that you can read before anything leaves.

**Reminders.** A reminder the agent sets is stored on the device and rings as a
local notification: scheduled in the system on Android, iOS and macOS (it may be
a few minutes late in doze), and by a timer that only works while the app is
running on Linux and Windows.

**MCP (desktop).** On desktop, *MCP tools* in the app settings (and an icon in
the agent chat) lets you start a local MCP server from a command you type, list
its tools and call one by hand; every call asks for confirmation with the exact
arguments. The server is an ordinary process running with your user's rights.
The same MCP client connects the agent to a local task-and-journal hub program
on desktop: if one is installed on the machine (found through an environment
variable, a folder in your home directory, or the app's own folder), the agent
can read its tasks, journal and queue state without asking, and adding a task or
sending to a queue asks first. BareChat does not ship, require or contact any
hub server; a "whole hub" overview screen exists behind a build-time flag
(`BARECHAT_HUB_VIEW`) and is off in a default build.

**Turning it off.** The agent does nothing until you save a key. Remove the key
in *AI agents / API key* and no request can be made. *Delete* on a conversation
removes it from the device; the room access list in the same settings screen can
be emptied one chat at a time. The agent is part of the app on every platform it is built for;
MCP and the hub integration exist on desktop only.

## Platform support

| Platform | State |
| --- | --- |
| **Android** | Supported. Primary development and test target. APK. |
| **Linux** | Supported, x86_64 and aarch64: `.deb` (Debian 12/13, Ubuntu 22.04/24.04), `.rpm` (Fedora, AlmaLinux/Rocky 9, openSUSE Leap/Tumbleweed), Arch package. Built against the oldest supported glibc (2.34). |
| **Windows** | Supported. Zip. Packaging: see [`windows/README-packaging.md`](windows/README-packaging.md). |
| **macOS** | App bundle, signed with an Apple Developer ID and notarized by Apple. |
| **iOS / iPadOS** | Unsigned IPA for sideloading, or build from source in Xcode. |
| **FreeBSD** | Native build; whether a given version ships a FreeBSD package is stated in its release notes. |
| **Web** | **Not supported** — the FFI backend has no web implementation. See [Web](#web-not-supported). |

## Installation

Releases are on the [GitHub Releases](https://github.com/bzdOS/BareChat/releases)
page. **Only the macOS app carries a paid signature**: it is signed with an Apple
Developer ID and notarized by Apple. The Android APK is signed with the project's
own key (not through Google Play), the Windows zip has no Authenticode
certificate and the iOS IPA is unsigned, so those platforms show a warning or
need your own signature on the first launch; the steps below get past it once.
Check the SHA-256 sums published with each release before installing.

### Android

Download the `.apk` asset of the release and open it. Android asks to allow installs
from the app you opened it with (browser or file manager): allow it, then
install. The APK is signed with the project's own release key, so later
versions install over it as updates; an APK signed with a different key
(for example one you built yourself with the debug key) cannot update it —
uninstall first.

### Windows

1. Download `BareChat-<version>-windows-x64.zip` and extract it to a folder
   of your choice (the app runs from that folder; it needs no installer).
2. Run `barechat.exe`. SmartScreen shows "Windows protected your PC"
   («Система Windows защитила ваш компьютер»).
3. Click **More info** («Подробнее»), then **Run anyway** («Выполнить в любом
   случае»). Windows remembers the choice for this file.

### macOS

The app of a release is signed with an Apple Developer ID and notarized by
Apple, so Gatekeeper opens it without an override.

1. Open the downloaded archive and drag **BareChat** to **Applications**.
2. Open BareChat. macOS may say the app was downloaded from the Internet;
   click **Open**.

A copy you build yourself with `scripts/build-macos.sh` is only ad-hoc signed
and not notarized. Gatekeeper blocks its first launch: open **System Settings →
Privacy & Security**, scroll to the message about BareChat and click **Open
Anyway**, then confirm with your password (on macOS 14 and older, Control-click
the app in Finder and choose **Open**).

### iOS / iPadOS

The IPA is unsigned; it must be signed with your own Apple ID when installed.
Use [SideStore](https://sidestore.io), [AltStore](https://altstore.io) or
[Sideloadly](https://sideloadly.io):

1. Install one of them on your computer/device as its documentation describes.
2. Open `barechat-<version>.ipa` with it and sign in with your Apple ID.
3. On the device, trust your Apple ID under **Settings → General → VPN &
   Device Management**.

With a free Apple ID the signature expires after 7 days; SideStore/AltStore
refresh it for you. The IPA contains the Share extension and the notification
service extension; each needs its own App ID, which counts towards the free
account's App ID limit. Alternatively, build from source in Xcode with your own
team (see [iOS / iPadOS](#ios--ipados-1) below).

### Linux

Packages are not GPG-signed. Install the file for your distribution and
architecture (`amd64`/`x86_64` or `arm64`/`aarch64`) with the local-file form
of your package manager:

| Distribution | File | Command |
| --- | --- | --- |
| Debian 12/13, Ubuntu 22.04/24.04 | `barechat_<version>_amd64.deb` | `sudo apt install ./barechat_<version>_amd64.deb` |
| Fedora, AlmaLinux 9, Rocky Linux 9 | `barechat-<version>-<release>.el9.x86_64.rpm` | `sudo dnf install ./barechat-<version>-<release>.el9.x86_64.rpm` |
| openSUSE Leap 15.6, Tumbleweed | `barechat-<version>-<release>.suse.x86_64.rpm` | `sudo zypper install --allow-unsigned-rpm ./barechat-<version>-<release>.suse.x86_64.rpm` |
| Arch Linux | `barechat-<version>-<release>-x86_64.pkg.tar.zst` | `sudo pacman -U ./barechat-<version>-<release>-x86_64.pkg.tar.zst` |

AlmaLinux and Rocky Linux need EPEL and CRB enabled first
(`sudo dnf install epel-release && sudo crb enable`) for the tray library.
A `PKGBUILD` is published next to the Arch package. Remove with the same
package manager (`apt remove barechat`, `dnf remove barechat`,
`zypper remove barechat`, `pacman -R barechat`).

### Known limitations

* iOS: no notifications while the app is closed.
* Windows and macOS: the first-launch warnings described above, because the
  release carries no paid code-signing certificate.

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
│  ├─ agent/               the built-in AI agents: providers, tools, reminders, MCP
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
callback is ever invoked from a Rust thread. New native behaviour is
added as a job that Dart starts and polls, not as a callback.

## Requirements audit

`requirements/map/*.xml` states each requirement as Actor–Action–Goal–Verify.
`requirements/audit/*.xml` gives each one a verdict — `implemented`, `missing`,
`closed`, or `unclear` — with quoted code evidence and, where relevant, an
explicit gap. A requirement is only `implemented` when there is evidence it
actually works, not merely that plausible-looking code exists; anything
unverified stays `missing`. There is no `partial` verdict: every requirement is
split until each half can be answered decisively.

Current state, as printed by `python3 scripts/check_requirements_index.py`:
**529 requirements in the map; 487 of them audited — 401 implemented, 58 missing,
13 closed, 15 unclear, 0 partial.** The other 42 have no audit entry yet.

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
