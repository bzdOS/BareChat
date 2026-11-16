<!--
SPDX-FileCopyrightText: 2019-Present Christian Kußowski
SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Privacy

BareChat runs on Android, Linux, and Windows. There is no web version. iOS and
macOS build scaffolding exists but no release has been produced.

BareChat contains no analytics, no telemetry, no crash reporter, no advertising
identifier, and no Google Play Services dependency. Nothing in this app reports
anything to its developers.

*   [Matrix](#matrix)
*   [Who else the app talks to](#who-else)
*   [Local storage](#storage)
*   [Encryption](#encryption)
*   [App permissions](#app-permissions)
*   [Push notifications](#push-notifications)
*   [Play Store safety standards](#playstore-safety)

## <a id="matrix" href="#matrix">#</a> Matrix

BareChat speaks the [Matrix](https://matrix.org) protocol. It is only a client:
it connects to whatever compatible Matrix server the user chooses, and that
server's own data protection terms are what govern the user's data. The
developers of BareChat do not run a server, do not see any traffic, and cannot
vouch for any server's trustworthiness. The server being connected to is shown
before the first login.

The Matrix protocol layer is [`matrix-rust-sdk`](https://github.com/matrix-org/matrix-rust-sdk),
not a reimplementation in this repository.

## <a id="who-else" href="#who-else">#</a> Who else the app talks to

Beyond the chosen homeserver, BareChat can make requests to these hosts. All of
them are listed here because each one learns the device's IP address when it is
contacted.

| Host | When | Avoidable |
| --- | --- | --- |
| `raw.githubusercontent.com` | Fetching the recommended-homeserver list shown on the login screen. The list is currently still hosted in upstream FluffyChat's repository (`krille-chan/fluffychat/recommended_homeservers.json`). | Only by typing a homeserver address manually instead of opening the list. |
| `tile.openstreetmap.org` | Rendering map tiles for a location pin or a live location share, in the in-app map view. | Yes — don't open a location message. |
| the linked website itself | Building a link preview card. See below. | Yes — the setting is off by default. |
| Tenor (`tenor.googleapis.com`) | GIF search, **only** if the build was compiled with a `TENOR_API_KEY`. No key is committed, so a build from this repository makes no Tenor requests at all and GIF search reports itself unavailable. | Yes. |
| a UnifiedPush distributor | Push notifications, if the user set one up. See [Push notifications](#push-notifications). | Yes — no distributor means no push. |

### Link previews

Link previews are **off by default**, and the setting is honoured before any
network request is made, not merely when drawing the card.

This matters more than it sounds. BareChat builds preview cards by requesting
the linked page directly from the site that hosts it — there is no
homeserver-side `/preview_url` indirection to hide behind. So fetching a preview
tells that site the user's IP address and the moment they saw the link, for a
link that somebody else chose to send them. With previews off, a message
containing a link shows a muted "Show preview" row instead of a card, and only
tapping it fetches that one link.

## <a id="storage" href="#storage">#</a> Local storage

BareChat caches messages, room state, and cryptographic state on the device, in
the sqlite store belonging to `matrix-rust-sdk`. Session tokens are stored
alongside it in a `session.json` file, because that store does not hold them
itself.

**Both are encrypted at rest.** On first use the app generates 256 bits from
the platform's cryptographic random source, stores that key in the platform
secure storage ([`flutter_secure_storage`](https://pub.dev/packages/flutter_secure_storage)),
and hands it to `matrix-rust-sdk`, which encrypts the values in the store and
hashes their keys. `session.json` is encrypted with the same key
(ChaCha20-Poly1305), so the access and refresh tokens are not readable either.
Each account gets its own key, so one compromised key does not expose the rest.

What this does and does not protect against, since it is easy to overstate.
The key is held by the platform secure storage, so this defends against reading
the app's data directory *without* being able to read that storage: a stolen or
unencrypted disk, a careless backup, another app on a device whose sandbox
holds, forensic recovery of deleted files. It does **not** defend against code
running as you on an unlocked device, which can ask the secure storage for the
key exactly as the app does. How strong the storage itself is varies by
platform — Android uses the Keystore (hardware-backed where the device supports
it), Windows uses DPAPI, and desktop Linux uses the login keyring, which any
process running as your user can read once it is unlocked.

Two honest limitations:

- A store created by a build from before this existed is **not** upgraded in
  place, and keeps running unencrypted. It cannot be converted: the encryption
  applies per value as each is written, so switching a populated store over
  would orphan everything already in it. Converting means discarding the local
  cache and the device's crypto identity — after which encrypted rooms stop
  decrypting until keys return from key backup — so the app does not do it
  silently. It logs the situation instead.
- If the platform secure storage is unavailable when a *new* store is created
  (a Linux session with no keyring daemon, for instance), the app logs that
  loudly and creates the store unencrypted rather than refusing to start.

The secure storage also holds the app-lock PIN.

Session *exports* (the explicit "export session" action) are a separate matter
and are always encrypted: PBKDF2-HMAC-SHA256 over a user-supplied passphrase
with a random salt, then AEAD. An export is never written in plaintext.

## <a id="encryption" href="#encryption">#</a> Encryption

All communication with a server uses transport encryption (HTTPS).

End-to-end encryption uses [vodozemac](https://github.com/matrix-org/vodozemac)
through `matrix-sdk-crypto`, and is enabled by default for private chats.
Cross-signing, emoji (SAS) device verification, and encrypted key backup are
supported.

In an end-to-end encrypted room, message text, edits, replies, and file
contents are encrypted — the server cannot read them. The server still sees
structural metadata: who sent an event, when, and in which room. Because
`matrix-sdk` 0.18 leaves `m.reaction` events and every `m.relates_to` link
outside the encrypted payload (see
`native/vendor/matrix-sdk-0.18.0/src/room/futures.rs`), the server also sees
every reaction in full and the linkage that says which message a reply, an
edit, or a reaction targets. The text of the reply/edit itself stays
encrypted, but its existence and target do not.

## <a id="app-permissions" href="#app-permissions">#</a> App permissions

These are the Android permissions; iOS names differ where an iOS build exists.

| Permission | Why |
| --- | --- |
| `INTERNET` | Talking to the Matrix server. |
| `VIBRATE` | Vibration for local notifications. |
| `RECORD_AUDIO` | Voice messages, and voice/video calls. |
| `READ_EXTERNAL_STORAGE` | Sending files from the device. |
| `WRITE_EXTERNAL_STORAGE` | Saving received files. |
| `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION` | Sharing the current location, and live location sharing. Read only while a share is active. |
| `CAMERA` | Video calls, taking a photo to send, scanning a QR code. |
| `BLUETOOTH`, `MODIFY_AUDIO_SETTINGS` | Audio routing during calls (headset, speaker). |
| `WAKE_LOCK` | Keeping a call or an active live-location share alive. |
| `USE_BIOMETRIC` | Unlocking the app lock with a fingerprint or face. |

Location is only read while the user is actively sharing it. Nothing on this
list is used for anything beyond the feature it is named for.

## <a id="push-notifications" href="#push-notifications">#</a> Push notifications

BareChat uses [UnifiedPush](https://unifiedpush.org), and only UnifiedPush.
There is no Firebase Cloud Messaging path — upstream FluffyChat's optional FCM
support did not survive the rewrite to `matrix-rust-sdk`, and no Google push
service is contacted.

With UnifiedPush the user chooses their own distributor (for example ntfy, which
can be self-hosted). BareChat registers a Matrix pusher pointing at that
distributor's own Matrix gateway, following UnifiedPush's
[gateway-discovery convention](https://unifiedpush.org/users/gateway/), and the
homeserver posts notifications there. The app id registered is
`chat.barechat.barechat`.

The push payload is whatever the homeserver sends to that gateway. Anyone
running the distributor sees the notification traffic, which is why
self-hosting, or picking a distributor the user trusts, is the point of the
design. With no distributor installed, the app simply has no push and relies on
syncing while it is running.

## <a id="playstore-safety" href="#playstore-safety">#</a> Play Store safety standards

BareChat is a Matrix client. It connects users to servers it does not host or
administer, so it cannot enforce content moderation or delete content itself.

To help protect against abuse, including the sexual abuse and exploitation of
children, BareChat lets users report content to the administrators of the server
involved:

1. Long-press the message you want to report.
2. Choose "Report".
3. Give a reason and a score from 1–100 indicating how offensive the content is.
4. The server administrator is notified.

Users can be reported the same way. Server administrators are encouraged to hold
to strict safety standards; see the Matrix project's
[moderation documentation](https://matrix.org/docs/older/moderation/).

## Contact

Security issues: see [`SECURITY.md`](SECURITY.md) — please report them privately
rather than in a public issue.

Anything else: https://github.com/bzdOS/BareChat/issues
