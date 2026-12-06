<!-- SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!--

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Changelog

## v1.0.1 — unreleased

The first BareChat version. BareChat forked from
[FluffyChat](https://github.com/krille-chan/fluffychat) v2.x and replaced its
Matrix engine, so this is a new 1.x line rather than a continuation of
FluffyChat's version numbers.

### Added

- **New look (design system 0.9).** Three columns on wide windows, bottom tabs
  on phones, one theme with bundled Inter, JetBrains Mono and Unbounded fonts.
- **Redesigned message bubbles.** Your messages get a soft accent fill, incoming
  ones a bordered surface; status colours, call buttons and settings follow the
  theme.
- **Wide windows:** the new-chat button opens the full menu (join, direct chat,
  group, space), and an open chat stays open when the window turns narrow.
- **Chat list filters** are now All and Unread chips plus a "More filters" menu,
  so the list starts right under the search field.
- **AI agents.** An agent row in the chat list opens a chat with an assistant that
  calls the model from your device with your own key.
- **One key per provider.** Agent settings keep a separate key for each provider
  (Anthropic, OpenRouter, OpenCode Zen, Command Code, Z.ai or any
  OpenAI-compatible server), with a model and reasoning effort per agent.
- **Agent tools.** Agents can list your rooms, set reminders and send a message
  only after you confirm; one button turns an agent reply into a task.
- **MCP tools (desktop).** Agents can use any MCP server you configure, with a
  confirmation before every tool call.
- **Local hub page (desktop)** with open tasks, journal and presence.
- **Media of every kind** can be sent and received: files, archives, files with
  non-Latin names, photos, several photos in one message, video and voice.
- **Photos keep their EXIF data** when sent.
- **Voice messages** carry the standard voice marker (MSC3245), so other clients
  show them as voice; recording is now also available on Linux and Windows.
- **Round video notes** can be recorded and sent on Android and show as circles.
- **Stickers** are sent and shown as standard sticker events, and you can make a
  sticker pack from your own photos (JPEG or PNG).
- **Optional sticker background removal.** The Android app is about 18 MB
  smaller; the model library downloads on first use.
- **Auto-save to the gallery.** A per-room switch (off by default) saves incoming
  photos and videos to the gallery.
- **Permanent media archive.** Sent and received media survive cache cleanup.
- **Cancel an upload** that is still sending or queued.
- **Offline send queue.** A message sent while offline is delivered once when the
  network returns, as one bubble.
- **Startup progress** is shown in the chat list while the first sync runs.
- **Messages fold behind "Show more"** only past 8 lines by default.
- **Add account** opens a sign-in page from the chat list or settings, with
  Close returning to your current account.
- **Translations:** 12 more languages now cover every message, and the recent
  agent, hub, camera and video-note strings are translated everywhere.

### Changed

- **The Matrix backend is now [`matrix-rust-sdk`](https://github.com/matrix-org/matrix-rust-sdk),
  reached through hand-written `dart:ffi` bindings.** The pure-Dart
  `package:matrix` SDK is gone. Sync, end-to-end encryption (vodozemac),
  cross-signing, key backup, and the local store all live in Rust now, behind
  one narrow FFI boundary (`lib/barechat/backend/`). Rust owns every
  long-running operation as a job and Dart polls it, so no native code runs on
  Dart's main isolate.
- Requirements and their verification status are tracked in-repo under
  `requirements/`, as a requirement map plus a code audit that records an
  explicit verdict and quoted evidence per entry.

### Removed

- **Web support.** `dart:ffi` has no web implementation, so `flutter build web`
  does not compile. FluffyChat's Vodozemac-WASM web bridge was removed as dead
  code with the old SDK and was not replaced. See the README for what bringing
  it back would involve.
- **Firebase Cloud Messaging.** Push is UnifiedPush-only; there is no Google
  Play Services dependency. `scripts/add-firebase-messaging.sh` is kept for
  reference but no longer functions.

### Fixed

- **Logging out and signing into a different account on the same install** no
  longer fails with `crypto store the account in the store doesn't match the
  account in the constructor: expected @u1, got @u2`. `_logout` now wipes the
  on-disk matrix-sdk store (state, crypto identity, event cache, media cache,
  at-rest-encryption marker) and forgets its key before discarding the account,
  so the next login re-creates the store from scratch with the new account's
  identity. The wipe is exposed as a `barechat_wipe_store` FFI helper in
  `native/barechat_core/src/lib.rs` and as `BareChatBackend.wipeStore` /
  `MatrixBackend.wipeStore` on the Dart side; see `test/barechat/wipe_store_test.dart`
  for the regression test that pins both halves.
- **Post-login navigation in release builds** no longer strands the user on
  the login form after a successful 200/login + token-in-hand + sync-loop-running
  round trip. `_completeAuthSuccess` now navigates to `/bc/rooms`
  *unconditionally* and moves the sync-start / account-registration /
  SharedPreferences bookkeeping to fire-and-forget. The post-login steps
  were the only thing left that could swallow a release-mode failure and
  block the route change — and on a clean install they were exactly what
  did.
- **M_FORBIDDEN error messages** now distinguish "wrong password" from a
  real permission failure, instead of the single generic "You don't have
  permission to do that" that hid both. `M_UNKNOWN_TOKEN` gets its own
  "Session expired — please sign in again" line, and `M_UNRECOGNIZED`
  (which used to crash the Settings screen via `getOwnDisplayName`) now
  surfaces as "This server doesn't support that yet".
- **Revoked sign-in** (token no longer accepted) stops the sync loop and returns
  to the sign-in screen instead of retrying forever.
- **Restart opens the account you last used**, not always the first one.
- **Sign-in with a backup this device cannot open** stays on the chat list and
  offers Restore in a snack bar.
- **Faster app and room opening.** Network and store calls moved off the UI
  isolate, so a slow server no longer freezes the app (room open, chat list,
  sending, leaving, tags, devices, settings).
- **Large accounts:** the chat list renders from synced data without waiting for
  the network, and a burst of messages redraws it only a few times a second.
- **Idle redraws removed:** the app no longer rebuilds every sync tick, and the
  chat list ignores updates that change nothing visible.
- **Edits, replies, thread replies and polls** show at once, not after the server
  answers.
- **Deleting your own message** shows the removed stub at once, even while it is
  still sending or queued.
- **Notifications** follow your account's real push rules and skip deleted messages.
- **Saved files keep non-Latin names.**
- **Voice messages:** unplayed ones show a play button instead of an endless
  spinner, fit any width, and a recording that fails to start says so.
- **Media auto-save** no longer fails when the open chat decrypts the same file.
- **Screen readers on Windows and Linux** keep a complete accessibility tree:
  hover tips and timestamps no longer drop nodes, and the chat list, files,
  stickers and media carry readable labels.
- **Sending a sticker** from the picker keeps the chat open.
- **Received stickers and video** render properly instead of as unsupported
  messages.
- **Android and Linux packaging:** the release build refuses an APK without the
  core library, and the Linux .deb is install-tested.

### Security

- The local message/crypto store and the session tokens beside it are
  **encrypted at rest** under a 256-bit key held in the platform secure
  storage, one key per account. See [`PRIVACY.md`](PRIVACY.md#storage) for the
  threat model this does and does not cover, and for the two limitations: a
  store created by an earlier build stays unencrypted (it cannot be converted
  in place without discarding the local cache and the device's crypto
  identity), and a new store falls back to unencrypted if the platform secure
  storage is unavailable.
- **Every password-typed field** (login password, login-with-token access
  token, recovery-key passphrase, change-password old/new/confirm, delete-
  device confirmation, export passphrases) is now wrapped in
  `Semantics(excludeSemantics: true, …)` via the new
  `hideValueFromSemantics` helper in `lib/barechat/ui/utils.dart`, so the
  live field value is no longer readable out of the platform accessibility
  tree by any other app holding the `BIND_ACCESSIBILITY_SERVICE` permission
  on Android. `obscureText: true` only affects visual rendering — a
  TalkBack / AT-SPI dump still includes the actual text via
  `attributedValue`, so the `excludeSemantics` wrapper is the only thing
  that actually closes the leak. The surrounding label and node
  geometry are still exposed, so screen-reader users and automated
  testers can still find and operate the field by its label.

### Known gaps

- No public release channel exists yet. Windows has no CI job; see
  [`windows/README-packaging.md`](windows/README-packaging.md).
- The Windows executable and its resource strings still carry FluffyChat
  branding (`fluffychat.exe`, `chat.fluffy`).
- iOS and macOS are unverified: the build scaffolding is present, but no release
  has been produced or tested.

---

## Before the fork

Versions up to and including FluffyChat v2.8.0 are FluffyChat's own releases,
not BareChat's, and their changelog lives with the project that made them:

https://github.com/krille-chan/fluffychat/blob/main/CHANGELOG.md

BareChat inherits that work and its AGPL-3.0-or-later license; per-file
`SPDX-FileCopyrightText` headers record the original authorship throughout this
repository.
