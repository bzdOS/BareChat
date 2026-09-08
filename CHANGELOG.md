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
