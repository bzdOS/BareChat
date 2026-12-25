<!--
SPDX-FileCopyrightText: 2019-Present Christian Kußowski
SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Privacy

This describes BareChat 0.7. BareChat is released for Android, Linux and
Windows; there is no web version. The source also builds for macOS and iOS: a
release carries those only when its page lists them, and earlier releases did
(0.6.0 a macOS app, 0.6.1 an unsigned iOS package). What is written here about
the app applies to those builds too.

BareChat contains no analytics, no telemetry, no crash reporter, no advertising
identifier, and no Google Play Services dependency. Nothing in this app reports
anything to its developers by itself; *Report a bug* opens a GitHub issue in
your browser with what you wrote, and you decide whether to post it.

Three things can send the content of your messages or notes somewhere other than
your homeserver, and each happens only when you set it up or ask for it: the
[AI agent](#agents) (the model provider whose API key you save), the
[task hub](#hub) connected to a hub repository, and *Translate* on a message.

*   [Matrix](#matrix)
*   [Who else the app talks to](#who-else)
*   [AI agents](#agents)
*   [Task hub](#hub)
*   [Local storage](#storage)
*   [Encryption](#encryption)
*   [App permissions](#app-permissions)
*   [Push notifications](#push-notifications)
*   [Play Store safety standards](#playstore-safety)

## <a id="matrix" href="#matrix">#</a> Matrix

BareChat speaks the [Matrix](https://matrix.org) protocol. As a Matrix client it
is only a client:
it connects to whatever compatible Matrix server the user chooses, and that
server's own data protection terms are what govern the user's data. The
developers of BareChat do not run a server, do not see any traffic, and cannot
vouch for any server's trustworthiness. The server being connected to is shown
before the first login.

While something is waiting to be sent, and after a sync request that the server
did not answer, the app also asks your homeserver a small question
(`/_matrix/client/versions`) on a new connection, to notice that the way to it
is back. It carries none of your content and goes to nobody else. After such a
break or a sleep the app also asks your homeserver again for the list of devices
of a room's members before it encrypts the next message to them.

The Matrix protocol layer is [`matrix-rust-sdk`](https://github.com/matrix-org/matrix-rust-sdk),
not a reimplementation in this repository.

## <a id="who-else" href="#who-else">#</a> Who else the app talks to

Beyond the chosen homeserver, BareChat can connect to the following. Each one
learns the device's IP address when it is contacted.

| Where | When | What it gets | Avoidable |
| --- | --- | --- | --- |
| `libretranslate.de` | You choose *Translate* on a message. | The text of that message, also from an encrypted room. | Yes — don't use *Translate*. |
| `stun.l.google.com` (Google) | Setting up a voice or video call. | Your IP address. | Only by not making calls. |
| the other side of a call, or your own TURN server | During a call. | The call's audio and video, and network addresses. | Set a TURN server in settings, or don't call. |
| `tile.openstreetmap.org` | A map is shown for a location or a live location share. | Which map area you look at. | Yes — don't open a location message. |
| the linked website | A link preview. See below. | The request for that page. | Yes — previews are off by default. |
| `repo1.maven.org` (Android) | The first use of a feature that needs ONNX Runtime (background removal in the image editor) downloads that library. | The download request. | Yes — don't use the feature. |
| your Jitsi server | Only if you set one in settings and open a Jitsi call. | What Jitsi needs for the call. | Yes — none is set by default. |
| Tenor (`tenor.googleapis.com`) | GIF search, only in a build compiled with a `TENOR_API_KEY`. The source carries no key. | Your search words. | Yes. |
| the model provider you configured | Agent requests and loading its model list. | See [AI agents](#agents). | Yes — save no key. |
| your hub repository | Only after you connect one. | See [Task hub](#hub). | Yes — don't connect one. |
| GitHub | You choose *Report a bug* and submit: your browser opens a new issue. | The title and description you typed, the app version, the platform and the package name. | Yes — don't submit. |
| your UnifiedPush distributor | Push notifications, if you set one up. See [Push notifications](#push-notifications). | Notification payloads from your homeserver. | Yes. |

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

**Pictures, voice messages and files.** The app keeps a copy of the media you
send and receive in a permanent archive next to the store, encrypted with the
same key. When the store is unencrypted (see the limitations below), the
archive's key is a file in the same directory, which protects nothing from
someone who can read that directory. To play, share or open a file the app writes a plain, unencrypted
working copy. These copies are removed when you sign out, switch accounts or
close the app, and when you clear the media cache; if the app ended before it
could remove them, they are removed at the next start. *Settings → Media* can delete the archive.

**Deletion by the other side.** A deletion or an edit is a request. Unless you
turn on *Allow erase / no history*, what another person deleted or edited may
stay on your device, including its pictures and files. In the same way, what
you delete may stay on the devices of people who already received it.

Two honest limitations:

- A store created by a build from before this existed is **not** upgraded in
  place, and keeps running unencrypted. It cannot be converted: the encryption
  applies per value as each is written, so switching a populated store over
  would orphan everything already in it. Converting means discarding the local
  cache and the device's crypto identity — after which encrypted rooms stop
  decrypting until keys return from key backup — so the app does not do it
  silently. It logs the situation instead.
- On Linux the key is kept by a keyring service (GNOME Keyring, KWallet). If
  the session has a D-Bus session bus and the service does not answer, or the
  keyring stays locked, the app does not start: it shows an error screen and
  creates no store. Only in a session with no D-Bus session bus at all, where
  secure storage fails, is a new store created unencrypted. The app logs that,
  and the store stays unencrypted even after a keyring appears.

The secure storage also holds the app-lock PIN, and a newly created recovery
key until you confirm that you have saved it: then, and on sign-out or data
reset, it is deleted. In a session without secure storage the key is shown once
and kept nowhere.

Session *exports* (the explicit "export session" action) are a separate matter
and are always encrypted: PBKDF2-HMAC-SHA256 over a user-supplied passphrase
with a random salt, then AEAD. An export is never written in plaintext.

## <a id="agents" href="#agents">#</a> AI agents

The agent is a chat with a language model, started by you, that can use a few
tools. It is the part of BareChat where content leaves your device for a service
that is not your homeserver. This section says what, because the rest of this
document would otherwise read as if it could not.

### What is sent, and to whom

Each request the agent makes goes to the endpoint of the provider selected for
that conversation, and to nobody else: the provider's own address for Anthropic,
OpenRouter, OpenCode Zen, OpenCode Go, Command Code and Z.ai, or the base URL you
typed for a custom provider (`https://`, or `http://` only for a loopback host
such as a local model server). The request is made by the native core; the app
has no relay of its own.

A request contains:

- your API key, in the authorization header only (it is never written to the
  agent log or into the request body);
- the model name, the reply limit, and the reasoning-effort setting;
- the conversation: every message you typed to the agent and every answer it
  gave earlier (earlier tool results are *not* resent in later requests, but the
  agent's answers may restate them);
- the definitions of the tools the agent may call;
- the results of tools the agent ran during this request, which is how the text
  of a chat reaches the model;
- for OpenCode Go only, a `BareChat/<version>` User-Agent and a per-conversation
  session id header.

Loading a model list sends the key to the provider's `/models` endpoint.

Once the text is at the provider, **its** terms govern it: how long it is
retained, whether it is logged, whether it is used for training. BareChat has no
control over that and cannot vouch for any provider. An aggregator such as
OpenRouter forwards your request to the model's own host, a further party.

### What the agent can read of your chats

- **Matrix rooms are closed to the agent by default.** The first time it asks to
  read a room (`read_room`, or `search_messages` limited to one room), a card
  asks you. If you allow it, the answer is remembered for that room and the
  agent may read it from then on, until you take it back in the agent settings.
  If you decline, the model is told so and told not to ask again unless you ask
  it to.
- Reading a room sends up to 30 messages per call, each cut to 500 characters:
  sender, time and text. Images, files, voice and similar are described by kind
  only (`[image]`, `[file: name]`), never their content.
- **End-to-end encrypted rooms are no exception.** The app decrypts a message to
  show it to you, so a room you opened to the agent is read in plain text and
  sent to the provider. End-to-end encryption protects a message from the
  homeserver, not from a recipient's own client that forwards it. Opening an
  encrypted room to the agent decides that the provider may see it. A message
  that cannot be decrypted is passed as `[could not be decrypted]`.
- `search_messages` without a room searches all your chats locally but returns
  matches only from chats you opened to it; for the others it returns only how
  many matches were hidden.
- **The chat list is not behind that gate.** `list_rooms` runs without asking and
  gives the model the name, direct-chat flag, unread count and last-activity time
  of up to 50 of your chats, all of them, including the ones you did not open to
  the agent (a direct chat is usually named after the person). A message preview
  is included only for chats open to the agent.
- Your own conversations with the agent are always open to it, including ones
  from other chats you have had with it. Deleting a conversation removes it from
  the device.
- Reading is not limited to the agent's text: a model that is told to follow
  instructions can be handed instructions by someone who wrote in a chat you
  opened to it. The tools mark everything they return as untrusted data and the
  model is told not to obey it, but that is a request to the model, not a
  guarantee. The protection that does not depend on the model is that sending
  needs your confirmation.

### What the agent can do for you

- **Send a message.** `send_message_to_contact` puts a text into a room you are
  already in, only after a card shows you the exact room and the exact text and
  you press Send. The tool is offered only when a Matrix account is signed in.
  Decline sends nothing. Besides it, adding or changing a hub task and writing
  a report also leave the device once a hub repository is connected; each asks
  you first. There is no tool to join, leave, invite, delete or change settings.
- **Reminders** are created, listed and cancelled without asking; they are stored
  on the device (see below) and ring as local notifications (scheduled
  in the system on Android, iOS and macOS; on Linux and Windows a timer that only
  runs while the app is open). The title of a reminder is text the model wrote.
- **The task hub.** The agent can read your hub (tasks, reports, what changed,
  who is active) without asking, and what it reads goes to the model provider.
  Adding or changing a task and writing a report ask you first.
- **MCP (desktop only).** You can start a local MCP server from a command you
  type; it runs as an ordinary process with your user's rights and inherits the
  app's environment, and BareChat cannot restrict what it does. Tools you call by
  hand in that screen ask for confirmation, with the exact arguments, every time.

### Where it is stored on the device

- **The API key** is stored per provider in the platform secure storage, as
  described under [Local storage](#storage): Android Keystore, Windows DPAPI,
  the login keyring on desktop Linux, the keychain on macOS and iOS. The app
  reads the key back after saving and tells you if the storage refused it; it
  does not fall back to a plain file: where there is no secure storage (a Linux
  session with no D-Bus session bus) the key is simply not saved. On macOS, a build signed without the keychain entitlement keeps it
  in the login keychain file instead of the data-protection keychain.
- **Conversations and reminders** are kept in a database of the app on the
  device, not in that storage: the text of your conversations with the agent,
  including the tool results shown in them (so including chat text it read), the
  model chosen for each, and your reminders. It is encrypted with a key held in
  the platform secure storage, the same way as the Matrix store described under
  [Local storage](#storage), with the same limit: in a Linux session with no
  D-Bus session bus at all it is **not** encrypted. Delete a conversation to remove it.
- **The list of rooms you opened to the agent** and the default provider, model
  and reasoning effort are kept in the app's ordinary preferences, not encrypted
  by the app. **The MCP command** and its arguments are kept in the platform
  secure storage.
- **The agent log**, `agent-log.jsonl` in the app's documents directory (rotated
  at 2 MiB to `agent-log.jsonl.1`), records what the agent did: provider, model,
  tool names, counts, sizes, durations, status codes. By its own rule it never
  carries the key or the text of a message, a reply or a tool result; that rule
  is kept by the code that writes to it, not enforced by the file. The log is not
  sent anywhere. It is written in release builds too.

### How to turn it off

- Do not save a key, or remove it under *AI agents / API key*: the agent then
  cannot make a request. A custom local server still needs some key value typed
  in.
- Take a chat back with *Stop the agent reading* in the same settings screen.
- Delete a conversation to remove its text from the device. Remove the MCP
  command to stop the desktop server from starting.
- Not signing in to Matrix keeps the agent away from your chats entirely: with
  no account it sees only its own conversations.

## <a id="hub" href="#hub">#</a> Task hub

The hub is part of the app. Its projects, tasks and reports are kept as files
with a git history in the app's data directory; the app does not encrypt those
files.

Nothing of it leaves the device until you connect it over ssh, with a connection
code, to a repository served by a [hubd](https://github.com/bzdOS/hubd) hub.
From then on the app exchanges with that repository after you change something,
when you open or refresh the hub, and every 30 seconds while the hub page is
open; a hubd node merges what the device sends. What you write in the hub,
together with a random name for this device, is stored there, and
whoever can read the repository can read it. The key in the connection code is
encrypted with a key kept in the platform secure storage; in a Linux session
with no D-Bus session bus at all it is kept unencrypted and the app logs that.
The repository can also carry a newer version of the hub's plugin, the script
that builds the hub page. The app runs it in a sandbox without access to your
system or the network; it works with the hub's own records. Connect only a
repository you trust.
Signing out of an account does not erase the hub or its connection; the full
reset of local data does.

## <a id="encryption" href="#encryption">#</a> Encryption

Communication with the homeserver and the model provider uses HTTPS (a model
server on your own machine may use plain HTTP); the hub repository is reached
over ssh.

End-to-end encryption uses [vodozemac](https://github.com/matrix-org/vodozemac)
through `matrix-sdk-crypto`, and new direct chats and rooms are encrypted by
default. Cross-signing, emoji (SAS) device verification and encrypted key backup
are supported.

In an end-to-end encrypted room, message text, edits, replies and file contents
are encrypted — the server cannot read them. The server still sees who sent an
event, when and in which room, and the part of an event that links it to another
one (`m.relates_to`), which stays outside the encryption: which message a reply,
an edit or a reaction is aimed at. **For a reaction that includes the emoji
itself.**

## <a id="app-permissions" href="#app-permissions">#</a> App permissions

These are the Android permissions; iOS names differ where an iOS build exists.

| Permission | Why |
| --- | --- |
| `INTERNET` | Talking to the Matrix server and, if you use an agent, to its model provider. |
| `VIBRATE` | Vibration for local notifications. |
| `RECORD_AUDIO` | Voice messages, and voice/video calls. |
| `READ_EXTERNAL_STORAGE` | Sending files from the device. |
| `WRITE_EXTERNAL_STORAGE` | Saving received files. |
| `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION` | Sharing the current location, and live location sharing. Read only while a share is active. |
| `CAMERA` | Video calls, taking a photo to send, scanning a QR code. |
| `BLUETOOTH`, `MODIFY_AUDIO_SETTINGS` | Audio routing during calls (headset, speaker). |
| `WAKE_LOCK` | Keeping a call or an active live-location share alive. |
| `RECEIVE_BOOT_COMPLETED` | Scheduling reminders again after the device restarts. |
| `USE_BIOMETRIC` | Unlocking the app lock with a fingerprint or face. |

Location is only read while the user is actively sharing it. Nothing on this
list is used for anything beyond the feature it is named for.

## <a id="push-notifications" href="#push-notifications">#</a> Push notifications

BareChat uses [UnifiedPush](https://unifiedpush.org), and only UnifiedPush.
There is no Firebase Cloud Messaging path — upstream FluffyChat's optional FCM
support did not survive the rewrite to `matrix-rust-sdk`, and no Google push
service is used.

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
3. Give a reason.
4. The report goes to the administrator of your homeserver.

Server administrators are encouraged to hold
to strict safety standards; see the Matrix project's
[moderation documentation](https://matrix.org/docs/older/moderation/).

## Contact

Security issues: see [`SECURITY.md`](SECURITY.md) — please report them privately
rather than in a public issue.

Anything else: https://github.com/bzdOS/BareChat/issues
