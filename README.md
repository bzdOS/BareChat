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

![A chat in the dark theme: the chat list beside an end-to-end encrypted conversation with a picture, a file and a reply](docs/screenshots/chat-dark.png)

<p>
<img src="docs/screenshots/phone-chats.png" width="32%" alt="The chat list on a phone: the AI agent, the hub and five chats">
<img src="docs/screenshots/phone-chat.png" width="32%" alt="An end-to-end encrypted chat on a phone, with a picture, a file and a reply">
<img src="docs/screenshots/phone-hub.png" width="32%" alt="The task hub on a phone: projects, a board and the dependency graph">
</p>

It began as a fork of [FluffyChat](https://github.com/krille-chan/fluffychat)
and keeps its AGPL license, its Matrix feature depth, and much of its UI
lineage. What changed is the engine room: the pure-Dart `package:matrix` SDK was
replaced wholesale by `matrix-rust-sdk` behind a single FFI boundary
(`lib/barechat/backend/rust_sdk_backend.dart`), and the app layer was rebuilt
around it in `lib/barechat/`.

---

## First start

BareChat is a client: the account lives on a Matrix server that you choose, as mail
does. There is no BareChat server and no account to create with the project.

<img src="docs/screenshots/phone-login.png" width="32%" align="right" alt="The sign-in screen on a phone: homeserver, username, password, and buttons to go on without an account or to the hub">

**You have a Matrix account.** Type your homeserver, your username and password, and
sign in. If the server signs people in through a browser, use the single sign-on button
under the form.

**You do not have one.** Type the address of a server that lets people register, tap
**No account? Register**, choose a name and a password. If the server gives out
registration tokens, there is a field for one. Large public servers such as matrix.org
do not take registrations from this form: create the account on their site, then sign in
here. To run a server of your own, see [mrgd](https://github.com/bzdOS/mrgd#run).

**You want only the AI agent or the task hub.** Tap **Continue without an account**.
You can add an account later.

Then save your **recovery key** when the app offers it. It opens your earlier encrypted
messages on a new device, and nobody can restore it for you.

## Privacy

[PRIVACY.md](PRIVACY.md) states what the app stores, what it sends, and to whom
— per platform, including the cases where the answer is uncomfortable. On a
Linux desktop the app needs a running keyring service; in a session with no
D-Bus session bus at all, message history and agent conversations are stored
unencrypted; that is written down there rather than left for someone to discover. The same goes for the
agents: whatever an agent reads or you tell it goes to the model provider you
configured, and PRIVACY.md says exactly what, and how to keep it from happening.

## Why

- **One Matrix implementation, in Rust.** Sync, E2EE (vodozemac), cross-signing,
  key backup, and the sqlite store all live in `matrix-rust-sdk` — not in a
  second, independently-maintained Dart reimplementation of the spec.
- **Small surface.** No web target, no analytics, no telemetry, no crash
  reporter phoning home, no Google Play Services — push goes through UnifiedPush.
  The app has no server of its own. [PRIVACY.md](PRIVACY.md#who-else) lists every
  other place it can connect to and when.
- **Agents that ask first.** The built-in agent runs on your own key. It reads a
  chat only after you opened that chat to it, and it sends a message only after
  you saw the exact room and text and pressed Send.
- **Every claim is checked.** The `requirements/` tree holds a machine-readable
  requirement map and a code audit with an explicit verdict and cited evidence
  for each entry. See [Requirements audit](#requirements-audit) below.

## Features

- 📩 Messages, images, files, replies, edits, reactions, threads, send later
- 🔐 End-to-end encryption, emoji verification, cross-signing, encrypted key backup
- 🎙️ Voice messages (tap, or hold to record) · 📹 video & voice calls (WebRTC)
- 📍 One-shot location pins and live location sharing on an embedded OpenStreetMap view
- 🔔 Push notifications via UnifiedPush — no Google Play Services dependency
- 💬 Unlimited private/public group chats, public channels, 🌌 Spaces
- 🛠️ Full group moderation — power levels, bans, ignores, room settings
- 🔍 Server-side and local search, message filtering
- 🌙 Light and dark themes, OLED pure black, 🎨 your own accent color, custom wallpapers
- 🧭 A side rail in a wide window, tabs on a phone: chats, hub, discover, settings
- 😄 Custom emotes and sticker packs
- 🔒 App lock with biometrics (Android, iOS and macOS; none on Windows and Linux)
- 🤖 Built-in AI agents with your own key: several providers and models, reminders,
  reading chats you open to them, sending only after you confirm — see [Agents](#agents)
- 🗂️ A task hub inside the app: a board of projects and tasks on your own device,
  optionally shared through a hubd hub; its page is a plugin you can change
  while the app runs — see [Task hub](#task-hub)
- 🔄 Interoperable with Element, Nheko, NeoChat, and every other Matrix client

## Agents

BareChat has a built-in AI agent: a chat inside the app with a language model,
which can also act through a few tools. It talks to a model provider **directly
from your device, with your own API key**. There is no BareChat service in
between and no account to create with the project.

**What it can do.** The built-in tools are: tell the model the device's local
date and time; set, list and cancel reminders; list your chats; read the latest
messages of one chat; search your messages; send a text into an existing room
for you; and read the task hub and, after you confirm, add or change tasks and
write reports. Reading messages and sending need a signed-in Matrix account;
without one the agent still works (the login screen has a button to it) but
sees only its own conversations. Several conversations are kept, each with its own provider and
model, and an agent reply can be turned into a task for the hub inside the app
(below).

**Providers and models.** Anthropic (the Messages API; the offered models are a
fixed list, default `claude-sonnet-5-5`), OpenRouter, OpenCode Zen, OpenCode Go,
Command Code, Z.ai, Z.ai Coding Plan, and any OpenAI-compatible server you give a
base URL for (`https://`, or plain `http://` for a loopback address such as a
local Ollama or LM Studio). For the OpenAI-style providers the model list is
loaded from the provider once a key is saved; you can also type a model name.
Reasoning effort and the reply limit are settings. The model and provider are
chosen per conversation from the chip in the chat header.

<img src="docs/screenshots/phone-agent.png" width="32%" align="right" alt="A chat with the agent on a phone: it read a chat opened to it, answered, and set a reminder">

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
message. Three things are guarded by a card you must answer:

- *Sending.* `send_message_to_contact` never runs on its own. The card shows the
  exact room and the exact text; **Send** sends it, **Decline** tells the model
  you declined and nothing is sent.
- *Reading.* A Matrix room is closed to the agent until you say yes the first
  time it asks to read it; the answer is remembered per room and can be taken
  back in the agent settings. Your own conversations with the agent are always
  open to it.
- *Writing to the task hub.* Adding or changing a task and writing a report
  show a card first.

Listing chats, telling the time and reminders do not ask. The chat list the
agent gets holds the names and unread counts of all your chats, and a message
preview only for chats you opened to it. Message text that the
agent reads is marked to the model as untrusted data, but a model can still be
fooled by text in a chat; that is why sending a message has its own confirmation that you can read before anything leaves.

**Storage.** Conversations, the model chosen for each and reminders are stored
encrypted on the device, the same way as messages. On Linux the app needs a
running keyring service; only in a session with no D-Bus session bus at all are
they stored unencrypted.

**Reminders.** A reminder the agent sets is stored on the device and rings as a
local notification: scheduled in the system on Android, iOS and macOS (it may be
a few minutes late in doze), and by a timer that only works while the app is
running on Linux and Windows.

**MCP (desktop).** On desktop, *MCP tools* in the app settings (and an icon in
the agent chat) lets you start a local MCP server from a command you type, list
its tools and call one by hand; every call asks for confirmation with the exact
arguments. The server is an ordinary process running with your user's rights.

**Turning it off.** The agent does nothing until you save a key. Remove the key
in *AI agents / API key* and no request can be made. *Delete* on a conversation
removes it from the device; the room access list in the same settings screen can
be emptied one chat at a time. The agent is part of the app on every platform it is built for;
MCP exists on desktop only.

## Task hub

The app carries a task hub inside its core, with no account on a server of ours
and no other program to install: the *Hub* row in the chat list and on the login
screen, the hub in the side rail or the tabs, or the hub button in the agent
chat opens your projects and their tasks. The page is a board: work columns with
review marks, people, pace, machines, reports, the task graph, laws, the journal
and the hub's resource cards with their links.
Each device keeps its own copy, readable without a network.

![The hub page in the light theme: a board of tasks in columns, the dependency graph, laws and the project journal](docs/screenshots/hub-light.png)

### Change the hub while the app runs

The hub page is not compiled into the app. It is a plugin: one Lua file that says what
the page shows and what its buttons do. The app draws it with its own widgets. Put a
newer version of that file into your hub, and every connected device switches to it at
its next exchange: no new build, no app store, no restart.

You need a hub that the app is [connected to](#connect-the-app-to-your-hub). On a machine
that has the hub (`~/.hubd` by default):

1. Copy the plugin that this app carries, from a clone of this repository:

   ```bash
   mkdir -p ~/.hubd/plugins/hub
   cp native/barechat_core/vendor/hubd-plugin/{manifest.toml,hub.lua,widgets.md} ~/.hubd/plugins/hub/
   ```

2. Change `hub.lua`: the words, the order of the columns, what a card shows. The parts a
   page can be built from are listed in [`WIDGETS.md`](lib/widgets/hub/WIDGETS.md).
3. Raise `version` in `manifest.toml`. The app takes only a version newer than its own
   and than the one it runs.
4. Commit and sync the hub as you usually do. Open the hub page: it is the new one.

An agent can do all four steps for you: ask it for the page you want.

**If something is wrong with it,** the app keeps the page it had. A new version is first
tried in a sandbox: it must load, draw the whole hub within limits of memory and time, and
ask for no more rights than the version the app came with. It cannot reach the network,
your chats or your files; it reads the hub and writes to it only through the actions it
declares.

**What still needs a new version of the app:** a kind of widget the app does not have yet.

### Connect the app to your hub

A new hub on this device works by itself. To see the hub your agents write to:

1. On the machine that has the hub, set it up as
   [hubd describes](https://github.com/bzdOS/hubd/blob/main/docs/self-hosting.md#a-device-that-carries-its-own-hub):
   the hub is a git repository there, and `scripts/device-gate.sh` issues a connection code
   for one device. A plain git hosting service is not enough: hubd merges what the device sends.
2. In the app open the hub page, choose **Connect the fleet hub** and paste the whole code at
   once. It holds the address, the server's key and a key for this device: treat it as a password.

The device then exchanges with that repository after you change something, when you open or
refresh the hub, and every 30 seconds while the hub page is open.

The agent reads the hub without asking; adding or changing a task and writing a
report ask first.

## Platform support

| Platform | State |
| --- | --- |
| **Android** | Supported. Primary development and test target. APK for arm64-v8a, armeabi-v7a and x86_64. |
| **Linux** | Supported. Packages are published for x86_64: `.deb`, `.rpm` (EL9 and SUSE) and an Arch package, built against glibc 2.34. |
| **Windows** | Supported, x86_64. Installer and portable zip. Packaging: see [`windows/README-packaging.md`](windows/README-packaging.md). |
| **macOS** | Builds from source. A release carries a macOS download only when its page lists one. |
| **iOS / iPadOS** | Builds from source in Xcode. A release carries an unsigned IPA only when its page lists one. |
| **Web** | **Not supported** — the FFI backend has no web implementation. See [Web](#web-not-supported). |

## Installation

Releases are on the [GitHub Releases](https://github.com/bzdOS/BareChat/releases)
page. The Android APK is signed with the project's own key (not through Google
Play); the Windows installer and zip have no Authenticode certificate and Linux packages are not
GPG-signed, so your system may warn on the first launch. Check the downloads
against the `SHA256SUMS` file of the release before installing:

```bash
sha256sum -c SHA256SUMS --ignore-missing
```

### Android

Download `app-arm64-v8a-release-<version>.apk` (most phones; `armeabi-v7a` for
32-bit ARM, `x86_64` for emulators) and open it. Android asks to allow installs
from the app you opened it with (browser or file manager): allow it, then
install. The APK is signed with the project's own release key, so later
versions install over it as updates; an APK signed with a different key
(for example one you built yourself with the debug key) cannot update it —
uninstall first.

### Windows

1. Download `BareChat-Setup-<version>.exe` and run it; it installs for the
   current user. Or download `barechat-windows-x64-<version>.zip` and extract it
   to a folder of your choice (the app runs from that folder).
2. Start BareChat (`barechat.exe` for the zip). SmartScreen shows "Windows protected your PC"
   («Система Windows защитила ваш компьютер»).
3. Click **More info** («Подробнее»), then **Run anyway** («Выполнить в любом
   случае»). Windows remembers the choice for this file.

### macOS and iOS / iPadOS

See [docs/install-apple-unsigned.md](docs/install-apple-unsigned.md).

### Linux

Install the file for your distribution with the local-file form of your package
manager:

| Distribution | File | Command |
| --- | --- | --- |
| Debian, Ubuntu | `barechat_<version>-<build>_amd64.deb` | `sudo apt install ./barechat_<version>-<build>_amd64.deb` |
| AlmaLinux 9, Rocky Linux 9 and other dnf systems with glibc 2.34+ | `barechat-<version>-<build>.el9.x86_64.rpm` | `sudo dnf install ./barechat-<version>-<build>.el9.x86_64.rpm` |
| openSUSE | `barechat-<version>-<build>.suse.x86_64.rpm` | `sudo zypper install --allow-unsigned-rpm ./barechat-<version>-<build>.suse.x86_64.rpm` |
| Arch Linux | `barechat-<version>-<build>-x86_64.pkg.tar.zst` | `sudo pacman -U ./barechat-<version>-<build>-x86_64.pkg.tar.zst` |

AlmaLinux and Rocky Linux need EPEL and CRB enabled first
(`sudo dnf install epel-release && sudo crb enable`) for the tray library.
Remove with the same package manager.

### Known limitations

* iOS: no notifications while the app is closed.
* Windows: the first-launch warning described above, because the release carries
  no paid code-signing certificate.

## Code signing policy

Free code signing provided by [SignPath.io](https://about.signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).

This applies to the Windows build and takes effect once the project's application to SignPath Foundation is accepted. Releases up to and including 0.7.1 are not Authenticode-signed.

- Committers and reviewers: [apbodrov](https://github.com/apbodrov)
- Approvers: [apbodrov](https://github.com/apbodrov)

Privacy policy: [PRIVACY.md](PRIVACY.md), including [every place the app can connect to](PRIVACY.md#who-else).

## How to build

You need [Flutter](https://flutter.dev) `3.44.7` (the version pinned in
[`.tool_versions.yaml`](.tool_versions.yaml)) and a [Rust](https://www.rust-lang.org/tools/install)
stable toolchain. The Rust core lives in `native/barechat_core`. To have the
Flutter build compile it, set `BARECHAT_CORE_BUILD_FROM_SOURCE=1`; without it the
build takes a library that `scripts/build-core.sh` has built beforehand and stops
if there is none. Everything else it needs is in this repository or downloaded
from public package registries and GitHub releases.

```bash
git clone https://github.com/bzdOS/BareChat.git
cd BareChat
flutter pub get
export BARECHAT_CORE_BUILD_FROM_SOURCE=1   # PowerShell: $env:BARECHAT_CORE_BUILD_FROM_SOURCE="1"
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
(`android/app/build.gradle.kts`). Without your own `android/key.properties` a
release build is signed with the debug key.

### Linux

```bash
sudo apt install build-essential clang cmake ninja-build pkg-config libgtk-3-dev libjsoncpp-dev libsecret-1-dev librhash-dev libwebkit2gtk-4.1-dev lld libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libpulse-dev libayatana-appindicator3-dev
flutter build linux --release
```

Without `libpulse-dev` the build has no system audio when sharing the screen, and
without `libayatana-appindicator3-dev` no tray icon.

`scripts/build-deb.sh` turns that output into a `.deb`.

### Windows

Needs Visual Studio 2022 with the "Desktop development with C++" workload, plus
[NASM](https://www.nasm.us/) on `PATH` (`choco install nasm`) — vodozemac's
assembly backend requires it.

```powershell
flutter build windows --release
```

With `BARECHAT_CORE_BUILD_FROM_SOURCE=1` set, `windows/CMakeLists.txt` drives
`cargo build` and installs `barechat_core.dll`
next to the executable, so no separate Rust step is needed. For zip / installer
/ MSIX packaging see [`windows/README-packaging.md`](windows/README-packaging.md).

### macOS and iOS / iPadOS

A Mac with Xcode. `scripts/build-macos.sh` makes an ad-hoc signed macOS app;
`scripts/build-ios.sh` builds the iOS project with your own signing settings.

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

## Requirements

`requirements/map/*.xml` states each requirement as Actor–Action–Goal–Verify,
with a `<verify>` text that says how to see the requirement hold. A requirement
counts as done only when there is a test or a recorded check that shows it
working, not merely code that looks plausible; anything unverified stays open.
`python3 scripts/check_requirements_index.py` prints the current state.

The in-app "What's New" feature list is `requirements/features.xml`, one
`<feature>` per shipped capability, written by hand; `dart run tool/gen.dart`
turns it into Dart.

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
