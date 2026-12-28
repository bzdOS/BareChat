<!-- SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
<!--

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Changelog

## 0.7.1

**Security update. Install it now.** It concerns 0.7.0 and earlier. After
updating, sign out and sign in again on every device and with every account:
this replaces your old sign-in key.

It also brings a new design and navigation, a hub board, encrypted storage for
AI chats and reminders, and fixes for people with more than one account.

### Security

- A call starts only from a button in the app.
- Media saved automatically gets an extension of its kind.
- An encrypted attachment is opened under its checked name.
- A downloaded attachment is shown only for the message it was sent with.
- Translating a message asks first and names the server its text goes to.
- A picture in someone else's message or invitation could reveal your sign-in to
  another server.
- A link or an attachment in a message could open something other than a web
  page on your device.
- On Android another app could reach BareChat's own files through "Share".
- A message sent without encryption into an encrypted chat looked encrypted. It
  is now marked "Not encrypted", and an unencrypted edit no longer changes an
  encrypted message. In a chat where encryption was turned on later, the older
  messages stand above a dividing line without that mark, if the server lists
  the change among the messages. mrgd does not yet: there the older messages
  keep the mark.
- A server address typed without `https://` could be tried without encryption.
  For a server other than your own computer that now happens only if you type
  `http://`.
- A file could be sent unencrypted into an encrypted chat before the app knew
  the chat was encrypted. It is now not sent until the app knows.
- A sign-in link opened from outside the app could sign it into an account you
  did not choose.
- On a Mac the app lock did not come back after the window was hidden or
  minimized.
- The app lock allowed any number of PIN attempts, showed message text in
  notifications with a reply button, and did not apply without an account.
- Before the agent sends a message, the confirmation now shows the address of
  the chat and says when another chat has the same name.
- The agent's message search counted matches in chats you had not opened to it.
- The key of your own AI provider could be sent to an address you had used
  before.
- Files with your sign-in are now readable by your user only.
- A hub repository with unusual file names is refused, and links inside the hub
  are not read.
- Libraries with known flaws are updated.
- A server's answer to signing in could move the app to an unencrypted
  connection. The address you signed in to now stays.
- A damaged storage key or a crafted session file is now refused, instead of
  saving your sign-in unencrypted or hanging the app.

### Upgrading from 0.7.0

- Before signing out, make sure you have your recovery key: signing out erases
  the store of this device, and without the key older encrypted messages cannot
  be read again.
- Sign out while the server can be reached. If the app says "Signed out on this
  device. The server could not be reached, so the session may still be active
  there", the old key still works: sign in again and, on the Devices page, sign
  out the old BareChat device.

- 0.7.0 has no button to schedule a message. If messages scheduled by an older
  build are still waiting, they are no longer sent by themselves: they were saved
  without the account they belong to. Open the list of scheduled messages and
  send each one from the right account, or cancel it.

### Added

- **Send later.** Hold the send button (the right button with a mouse) and pick
  a date and a time.
- **Voice messages by holding.** Hold the microphone to record, release to send;
  a short tap starts and stops as before.
- **The hub page is a board.** Work columns whose names, order and card marks
  come from the hub (waiting for review, for build and tests, external review),
  the people and what they are doing, pace, machines, the morning report and what is new, the
  task graph, laws and the project journal. A tapped task tells its history.
  The board says where a task stands: awaiting review, awaiting build and
  tests, returned, merged and awaiting a release, or waiting for you.
- **Resources of the hub.** The most linked resource and its neighbours beside
  the projects, and a screen of all resource cards by kind with a search and the
  links of a chosen card.

- **Start over when a key is lost.** If the key of the encrypted store of AI
  chats and reminders is lost, the chat offers to start over after a
  confirmation. The old file stays on the device, unread.
- **Navigation.** A rail in a wide window and tabs on a phone: chats, hub,
  discover and settings.
- A close button in the chat header when the chat list is shown beside it.
- Day labels in threads.
- A new app icon.
- The app lock: a growing pause after wrong PINs; a forgotten PIN can be
  replaced without an account after the device confirms it is you. The app lock
  exists on phones and Mac; Windows and Linux have none.
- The devices page says why another person cannot be verified before
  cross-signing is set up.

### Changed

- **New design.** The light theme redrawn with a white work area, one layout of
  surfaces in both themes, new icons, message bubbles and chat list, and settings
  in cards with sections beside the page in a wide window.
- Buttons, fields, cards and dialogs have one shape and size in every screen.
- The default text size is now 13 on a computer and 14 on a phone (was 14.5); a
  size you chose yourself stays.
- **AI chats, reminders, their histories and nicknames are stored encrypted**,
  in the same way as messages (only in a Linux session with no D-Bus session
  bus at all is neither encrypted); they were kept as plain text in the app preferences. What you had
  moves once, by itself. The MCP server command is now kept in the platform
  secure storage.
- Session export asks for a passphrase of at least 12 characters (at least 5 of
  them different, not digits only) and writes a file only you can read. Files
  exported earlier still open.
- Files from chats: "Save" keeps the name and the extension as sent. "Open" in a
  chat works for pictures, video, audio, documents and archives; for anything else the
  app offers to save it. What was downloaded for viewing is removed.
- One's own reaction is shown as final at once, and a refused add or removal
  is said.
- With the app lock on, notifications carry neither text nor buttons.
- The devices page says that unverified devices can read new messages.
- Text contrast on the hub page is higher in both themes; the room menu and
  the attach button are tidied on a phone width.

### Removed

- The unused code of a hybrid post-quantum key backup and device signature. No
  version of the app ever turned either on: key backup is and was the standard
  Matrix one, and backups and local stores made by 0.6 and 0.7.0 open and restore
  as before. The post-quantum key exchange of TLS stays.
- The page that chose who sees your stories: nothing in the app opened stories.

### Fixed

- A message to the chat you have open no longer shows a notice over that chat.
- On Windows the app could lose the key to its own storage while signing in for
  the first time. After the next start it then said "BareChat could not start",
  and the sign-in and the message keys on that computer were gone. The key is
  now written safely and checked at once.
- The number of unread messages and the Unread filter follow what you have
  read, here or on another device. They kept the old count until the app was
  started again.
- With the app in Esperanto, Interlingua, Interlingue, Kabyle, Cantonese or
  Tibetan, messages and the chat list could not be drawn. Now they are, with
  dates and built-in buttons in a close language where one's own is missing.
- "Save file" in the notice about a file that is not opened could save the file
  refused before the one just tapped. The notice now names its file.
- On Windows and Linux a link to a chat, or back from a browser sign-in, opens
  BareChat when it is closed; before, it quit at once.
- Videos, video notes, voice and audio messages sent without encryption play on
  servers that ask for sign-in to fetch media. The "Copy … URL" actions and
  Markdown and quote copies now give a link to the message.
- Links to a chat or a user (`matrix:`, matrix.to, `im.barechat:`) open it, and
  one that cannot be opened says so.
- Signing in through the browser is finished even if the system closed the app
  meanwhile.
- On Android 11 and later links in messages, the map, mail addresses and the
  button for signing in through the browser did nothing. They open now, and the
  app says so if they cannot.
- On Android a file shared from the system Files app is sent. It used to end in
  "Permission denied", and a text file arrived as a message with its path.
- Connecting a hub for the first time loads its current state without the
  history, in small exchanges.
- A new conversation with the agent that has no model now says so and offers the
  choice in one tap. The model window opens at once, and if the list does not
  load it says why and lets you retry.
- On Android a link into the app, or a sign-in returning from the browser, no
  longer opens Share.
- A message waiting to be sent now leaves within seconds once the server is
  reachable again, instead of waiting out the old connection.
- In encrypted rooms, a device the recipient had only just added could be unable
  to read a message. It now can, including one typed without a network.
- A photo or a video being sent is shown at once instead of "Image
  unavailable".
- A picture or a video sent without a network keeps its picture while it waits;
  it could show as a name and a size, or as a plain file.
- After an account switch the chat list could stop taking the mouse: no click,
  wheel or highlight worked until another screen was opened.
- With more than one account, the one you switched to could look signed out
  until it was opened again. On a poor connection a switch could also end on the
  sign-in page.
- Linux packages name every library the app needs to start.
- On a system without root certificates the app says so instead of crashing;
  plain http and the local agent keep working.
- The accent color chosen in the settings now takes effect (in 0.7.0 the choice
  changed nothing). A color that would be hard to read is adjusted until it is
  readable.
- A deletion of a selected message that the server refuses is now said.
- Blocking a server in a room could replace the list of servers already blocked
  there, and always reset the list of allowed ones. Both are kept now.
- An Android device without a UnifiedPush distributor could stand for seconds at
  start.
- The key backup page no longer says "off" while its state is not yet known.
- A failed call now shows its error.
- A chat that was open when you switched accounts stayed on screen, and what you
  typed in it was sent by the account you had switched to. The screens of the
  previous account now close before the other one opens.
- An action started on a screen (after picking a file, answering a dialog or a
  timer) could be carried out by another account. It now runs only for the
  account the screen was opened under, and fails with an error otherwise.
- Declining an invite, leaving a room, removing or banning a member or deleting
  a message during an account switch, a sign-out or the closing of the window
  crashed the app. The action is now refused and you are told it was not done.
- A scheduled message (left from an older build) was sent by whichever account
  was active when its time came, could be queued twice and was lost if sending
  failed. It now waits for its own account and is handed over once; a permanent
  refusal stays in the list with its reason and can be retried or cancelled.
- A file being sent could be lost on an account switch, a restart or the closing
  of the window. It now stays in its chat: sent, or shown as not sent with retry
  and cancel (by name only, without retry, if the app no longer has the file).
  Signing out erases the store, so you are told first how many files would be
  lost.
- A reply or "mark as read" from a notification now goes from the account the
  notification was shown for. A reply that cannot be sent stays as a draft.
- Calls, live location and the agent's reading tools no longer carry over to
  another account, and calls arrive for the account you switched to.
- With an encrypted store, the other accounts' sync in the background, replies
  from a notification and push registration opened it without its key and
  failed without saying so.
- The devices page now marks the device you are using.
- Tapping the words "Not sent — tap to retry" now sends the message again; in
  0.7.0 only the icon beside them did.
- Messages that piled up for more than 12 hours arrive as one notification.
- New messages arrive within seconds after your computer or phone wakes from
  sleep. A network change without sleep is noticed too, but with some servers
  new messages can still take up to 45 seconds.
- Unsent messages and files no longer disappear from a chat while the app is
  busy saving, retrying a waiting file no longer removes it, and a file being
  sent no longer shows up twice.
- On first start the sign-in form appears without waiting for the system's
  password storage.
- Long words in translations are no longer shrunk until unreadable: the Unread
  filter, the phone tabs and quoted replies.
- If the app was closed or you switched accounts just as a file had gone out, its
  chat could stop sending: every later message stayed "sending" without an
  error, after a restart too. This no longer happens, and a chat stuck in this
  way sends again after the update.
- On a Mac a PIN for the app lock could not be set.
- Delete dialogs and the self-destruct hint no longer promise more than happens:
  other apps are asked to delete, and copies may remain.
- Linux: the app starts on a system without the `xdg-user-dir` program.
- A screen reader can press the close button of What's new and the copy buttons
  of the room settings.
- Retry on the start-up error screen works after the keyring did not answer.
- On Windows a sign-in through the browser and `matrix:` links from outside did
  not come back to the app: nothing registered it for them.
- The reaction bar and the selection box that appear under the mouse covered
  the message, so a link in a one-line message could not be clicked.

### Known

- Once in many test runs a 20 MB file did not go out by itself during an account
  switch; the cause is not found. The file stays in the chat as not sent, with
  retry.
- Retrying can post a second copy if the server had accepted the first and does
  not recognise repeats (mrgd 0.1.0 does not; 0.1.1 does).
- Unsent text is kept separately for each account and room while the app is
  open. Signing out of an account erases its drafts and its scheduled messages.
- On Linux the app needs a running keyring service (GNOME Keyring, KWallet);
  without one it shows an error screen at start.

## 0.7.0

BareChat now carries its own task hub: projects and tasks live inside the app,
each device has its own copy, and no account, server of ours or installed program
is needed. Much of the rest of this release is the app no longer stopping while
it waits for a disk, a server or a busy core.

### Upgrading from 0.6

- Install 0.7.0 over 0.6: the same application id, a higher build number and the
  same release signing key, so Android and the Linux package managers treat it
  as an update.
- The new Matrix libraries convert the local store on first start. Going back to
  0.6 afterwards is not supported.
- Before upgrading, make sure you have your recovery key. In 0.6, pressing Show,
  Copy or Test on the backup page replaces it: if you press one, save the key
  shown last. 0.7 cannot show that key again: on the key backup page use "Test
  recovery key" to check the one you have, or "Create a new key" (on a device
  that still holds your encryption keys) if you do not have it. 0.6 did not show
  the key it made at sign-in: if you never opened that page, create a new one.
- Windows: close the app, then run `BareChat-Setup-0.7.0.exe`, or unpack the
  portable zip over your copy; your data is kept in the user profile, not beside
  the program.

### Added

- **A task hub inside the app.** Projects with their open and closed tasks,
  statuses and priorities, search by project name, adding a task. It opens from
  the chat list and from the login screen, so it works without a Matrix account.
  The hub runs inside the app core as a plugin of the mrgd library and keeps its
  history with a git implementation built into the app: there is no `git` to
  install, and every device holds its own copy that is readable without a
  network. The plugin is [hubd](https://github.com/bzdOS/hubd)'s own, carried
  by the build and replaced at run time by a newer one the hub brings.
- **A tapped task shows its text**, with its number, assignee and time of
  the last change above the statuses.
- **Your own hub repository.** The hub can be connected over ssh to a repository
  served by a [hubd](https://github.com/bzdOS/hubd) hub: `scripts/device-gate.sh`
  there issues the connection code, and a hubd node merges what the device sends.
  A plain git hosting service is not enough. A cut first load continues by
  itself, and the page shows progress, unsent changes and why a sync failed (the
  hub is translated into English and Russian only). The key of the device is
  encrypted with a key kept in the platform secure storage; in a Linux session
  with no D-Bus session bus at all it is stored unencrypted.
- **The agent works with the hub.** It reads projects and tasks without asking
  and asks before it adds or changes anything.

### Changed

- **The agent no longer runs a hubd installed on your computer;** it works with
  the hub inside the app.
- **New direct chats and rooms are encrypted by default.** A choice you already
  stored still wins.
- **Calls no longer use a default Jitsi server.** Handing a group call over is
  off until you set a server.
- **Signing out asks the server to end the session first,** then erases the local
  data, the same way from every screen; the screen says it is under way. If the
  server cannot be reached, the app says so and the session stays open there.
- **The permission to show notifications is asked after sign-in**, not while the
  app is starting.
- **The agent asks you to choose a model** before the first message when none is
  chosen.
- **Preparing attachments is visible.** While the files you picked are being
  prepared, the chat says so and lets you cancel.
- **Updated Matrix libraries:** matrix-rust-sdk 0.21 and vodozemac 0.12, which
  contains security fixes.

### Fixed

- **A message is no longer lost when the network drops.** One that arrived just as
  a sync round timed out or restarted could disappear from the chat for good.
- **The recovery key stays the same** when you look at the backup page or test the
  key. A new key is kept in the platform secure storage until you say you have
  saved it.
- **The app no longer freezes while it waits.** Switching accounts, opening a
  room, clearing the local data, importing and building the chat list, and calls
  that wait for the server or a lock moved off the thread that draws the screen.
  A stream of incoming messages no longer rewrites the settings file for each
  one, and under a burst the chat list reorders at most once a second.
- **At startup the chat list shows what the device has saved** without waiting
  for the server.
- **A room opens at once**; a long history is filled in after the first screen.
- **Jumping to a message** from a link or from search works in a quiet room.
- **A room you have just created is in the list at once.**
- **On windows between 840 and 904 px wide** the chat list stays beside the open
  chat.
- **Sending:** a message sent while offline says at once that it is queued; a
  delivered message is no longer reported as still queued; a message deleted
  while its answer was lost, or around a restart, is deleted and not forgotten;
  a send answered with a temporary "not found" is retried.
- **Messages of ignored users** no longer show in the chat list preview.
- **A settings file that cannot be read** is set aside instead of being
  remembered as empty.
- **The system file dialog** belongs to the app window, and closing the window on
  desktop shuts the app down properly.
- **Screen readers** get names for more rows and buttons.

## 0.6.2

A bug-fix release on top of 0.6.1.

### Fixed

- **Rooms joined during a slow first sync appear in the chat list.** When the
  first sync after login arrived late, a room from that batch could stay out of
  the list until the next restart. The store is now re-seeded and the list is
  updated on the first sync, whatever its latency.

## 0.6.1

The agents no longer wait for a Matrix account: the app without one is the same
chat app as with one.

### Changed

- **Without a Matrix account the app opens into the same chat shell as with
  one.** The login screen has a labelled "Continue without an account" button
  (remembered across starts) in place of the small robot icon. After it the app
  shows the chat list with the tabs Chats, Discover and Settings, and on wide
  windows the rail and the open chat beside the list. The agent's conversations
  are rows drawn like the rows of rooms, an open conversation has the header of
  a chat (back, avatar, name, model), and "Add account" is one more action, in
  the list, in Settings and in Discover; signing in keeps the agent
  conversations. This replaces the separate agent home page of 0.6.0.

## 0.6.0

The first BareChat version. BareChat forked from
[FluffyChat](https://github.com/krille-chan/fluffychat) v2.x and replaced its
Matrix engine, so this is a new version line rather than a continuation of
FluffyChat's version numbers. The release target is 0.6.0 (`pubspec.yaml`).

BareChat is no longer only a Matrix client: it has built-in AI agents, described
in the first block below and in the README and PRIVACY.md.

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
- **Built-in AI agents.** An agent row in the chat list opens a chat with a
  language model. The app calls the provider directly from your device with your
  own API key (kept in the platform secure storage, one key per provider);
  requests are made by the native core. Providers: Anthropic, OpenRouter,
  OpenCode Zen, OpenCode Go, Command Code, Z.ai, Z.ai Coding Plan and any
  OpenAI-compatible server (plain `http://` only for loopback). The model is
  chosen per conversation from a chip in the chat header, with a Free section
  for providers that mark free models; reasoning effort and the reply limit are
  settings; a failed key save and request timeouts are reported in the chat.
- **Several agent conversations**, each with its own provider and model, that
  can be renamed and deleted. The agent also works without a Matrix sign-in
  (a button on the login screen); it then has no access to any chat.
- **Agent tools.** Reminders that ring (system-scheduled on Android, iOS and
  macOS; a timer while the app runs on Linux and Windows); listing your chats;
  `read_room` and `search_messages`, which read a Matrix room only after you
  answer a card allowing that room (revocable in the agent settings); and
  sending a message only after a card shows the exact room and text. One button
  turns an agent reply into a task for a local hub.
- **MCP client (desktop).** A page in the settings starts a local stdio MCP
  server from a command you type, lists its tools and runs one by hand, with a
  confirmation showing the arguments before every call. The task hub lives
  inside the app core, needs no account and no installed program: the hub page
  shows projects and tasks on every platform, and the agent's hub tools use the
  same core (reading without asking, writing after a confirmation).
- **Agent log.** `agent-log.jsonl` in the app documents directory (rotated at
  2 MiB) records tool names, counts, sizes, durations and status codes, never
  keys or message text. Nothing in it is sent anywhere.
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

- **Faster chat list and chat open:** the room order comes from the core, the
  newest messages are read from the local event cache, redraws are fewer, and a
  wedged send is retried.
- **Share-file size** is checked against the homeserver's upload limit before
  sending.
- macOS keeps secrets in a fallback keychain when the data-protection keychain
  is unavailable.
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
  identity), and in a Linux session with no D-Bus session bus at all a new
  store is created unencrypted.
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

- No public release channel exists yet; see
  [`windows/README-packaging.md`](windows/README-packaging.md) for the Windows
  package.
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
