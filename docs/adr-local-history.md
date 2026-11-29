<!-- SPDX-FileCopyrightText: 2026-Present Contributors to BareChat -->
<!-- SPDX-License-Identifier: AGPL-3.0-or-later -->
# ADR: the recipient keeps what was sent (redactions and edits do not erase local history)

Status: proposed. Task 1642, amended by tasks 1650 and 1643. Date: 2026-11-24.

Format note: the task asked for this file to sit next to `adr-transport.md`. No file of that name (or any ADR file) exists on `master` or on any other ref of the repository, so there was no format to copy. This ADR uses Context / Decision / Consequences and sits in `docs/`, where the other design notes live. If the transport ADR lives somewhere else, move this file next to it.

## Context

The owner's requirements, verbatim: «мне важно чтобы чужой человек не мог удалить свои сообщения у меня» and «замены тогда тоже храним на клиенте».

Added by the owner on 24.11: the other side may not erase either the conversation or its photos at the recipient. Photos are therefore kept permanently, in the original form they were sent (D6, D7).

Today another participant's redaction (`m.room.redaction`) or edit (`m.replace`) rewrites what this device shows and, in part, what it stores:

- a live redaction is applied to the in-memory list and the body and content are emptied (`applyRedactions`);
- history pages come back from the SDK already redacted (`redacted_because` present or empty content);
- an edit is folded into its target and the older text is discarded (`applyEdits`), so no history exists;
- the delete dialog is English and the feature text promises the message disappears "for everyone right away".

Matrix redaction is a request. The homeserver drops its copy of the content and tells every client to do the same. This ADR makes BareChat treat it as a request the recipient may decline.

## Decision

### D1. Default: keep everything

With the default setting the client never erases or replaces local content because of an event from another party.

- An incoming redaction of a message (text or media) leaves the body, formatted body, content and the local media file in place.
- Every edit version is kept: the original and each `m.replace`. The newest is shown with an «изменено» mark. Tapping the mark opens a version history screen, original first. A media message replaced by an edit keeps each earlier attachment (the event content and the decrypted media file) and shows them in the same history.
- The server dropping its copy changes nothing about what the device keeps. Content already delivered to the device is the device's own copy.

### D2. Delivery marks: sent, delivered, read, cross

Delivery status is drawn as three states plus a cross, as in WhatsApp:

- one grey tick = sent (the homeserver accepted the event);
- two grey ticks = delivered (a BareChat client of the recipient stored the event in its local history and said so, D2a);
- two blue ticks = read (`m.read`);
- cross = the other side deleted it on their side.

The earlier text of this ADR said «delivered» is not shown because Matrix has no source for it. That was wrong: the source is our own client on both sides (D2a). When the other side deletes a message for themselves, the tick turns into a cross on the recipient's device. Text and media stay. There is no «Сообщение удалено» placeholder anywhere. The cross is drawn the same way on own and on others' messages. The label next to the cross reads «отправитель удалил у себя» (accessibility label and tooltip, localized). Each tick state has its own localized accessibility label («отправлено», «доставлено», «прочитано»).

### D2a. Delivered acknowledgement (owner, 24.11)

Rules:

1. The recipient's client sends the acknowledgement only AFTER the event is persisted in its local history (post-sync, after the write to the history store of D1 has completed). Never on arrival in memory.
2. The sender shows two grey ticks once an ack arrives from at least one device of the recipient. In a group (more than two members) the ticks appear only when every member other than the sender has acked, counted per member (any one device of a member is enough). Members who have left do not count.
3. A recipient on a foreign client sends no ack, so the sender keeps one tick. This is honest: the state means "known to be stored by a BareChat client", not "reached a person".
4. Acks are batched: one ack carries a list of event ids, per room. The recipient collects ids persisted during one sync batch and sends one message at the end of the batch (and at most one per room per few seconds when syncs are frequent). Never one message per event.
5. An ack never regresses a state: a read mark wins over delivered, and a late or repeated ack is idempotent.
6. Privacy: an ack reveals that the device is online and has stored the message. It is tied to the same switch as read receipts, `sendReadReceipts` (`lib/barechat/generated/settings.g.dart:194`, read by `AppState().boolOf('sendReadReceipts')` at `lib/barechat/ui/chat_controller.dart:221` and `:928`, `lib/barechat/ui/chat_view.dart:743`, `:3333`, `:3362`; toggled from the chat menu at `chat_view.dart:5435-5438`, label `l10n.sendReadReceipts`, description key `sendReadReceiptsDescription`). With it OFF the client sends no delivered ack, and the sender keeps one tick for that recipient. A separate switch is not added; if the owner wants one, it is a later decision.

Transport options compared:

| | (a) custom receipt `io.barechat.delivered` via `/receipt` | (b) encrypted to-device message to the sender's devices | (c) lightweight room event |
|---|---|---|---|
| Spec fit | The spec defines only `m.read`, `m.read.private`, `m.fully_read`; a server may reject or drop an unknown receipt type | `sendToDevice` with a custom event type is allowed on any spec server | Any custom event type is allowed |
| History noise | None (receipts are not timeline events) | None | Visible in history and in `/messages`; one extra event per batch |
| Privacy | Receipts are server-visible metadata | Encrypted end to end; the server sees only sender, recipient devices and size | Event existence, time and size visible to the server and all members |
| Needs | Server acceptance (unmeasured) | The sender's device list (the core already tracks devices for E2EE) | Nothing special |
| Offline sender | Server keeps the receipt | Server queues to-device messages until the device syncs | In history |

Recommendation: (b). It adds nothing to room history, works on any spec-conforming server, and is encrypted. Cost: the recipient must know the devices of the sender (one key query, already done for E2EE rooms) and the sender must handle a to-device event of a custom type in the core. (a) is the measured alternative: it is simpler if the real homeserver accepts it, but it must be measured on the real homeserver before anyone relies on it (see Risks). (c) is rejected: worst for privacy and noise.

### D3. Own messages

Deleting an own message still removes it locally as now and sends the redaction. The dialog no longer promises disappearance elsewhere (D5).

### D4. Setting, OFF by default

A client setting «Разрешить собеседникам удалять сообщения у меня и не хранить прежние версии правок» (default OFF). When ON, the old behaviour applies: a redaction erases text and media (including the archived media file, D7), and an edit replaces the text with no history. Turning it ON does not retroactively erase what was already kept; a separate explicit "purge kept history" action does (plan step 9).

### D5. The delete-for-everyone dialog and strings

The dialog and the strings stop promising "for everyone". Wording to localize: «Удалить сообщение? Сообщение будет удалено у вас. У собеседников копия может остаться, сервер просто перестанет её отдавать.» The feature text of REQ-CHAT-005 («disappear for everyone right away») is rewritten. There is no delete-for-me mode today (no local-only hide); step 8 adds one, because "delete for me" is the only honest action for another's message.

### D6. Media and storage hygiene (supervisor findings)

Keeping content makes the local stores the privacy boundary, so these are part of this decision:

1. `outbox.sqlite3` is not encrypted, sets no `secure_delete` and never runs `VACUUM` (`native/barechat_core/src/lib.rs`, `outbox_init` around 14368-14432). Encrypt it with the store key (or move the payload into the encrypted state store), set `PRAGMA secure_delete=ON`, and `VACUUM` after a delete batch.
2. The decrypted media cache is plaintext (`media_cache_dir` 6284, writer around 6457-6480). Encrypt each file with the store key and name files by event id. This is the evictable cache only; what must be kept lives in the permanent archive (D7). Delete per event id from the archive when D4 is ON and a redaction arrives, and delete all files of a room when the room is forgotten.
3. Self-destruct only hides the message locally (`models.dart` 499-521, `chat_controller.dart` 1877-1900). It stays in the event cache and in the media cache. It must call the same local purge as D4-ON, or be documented as hide-only.
4. Photo metadata is NOT stripped by default (owner, 24.11). This reverses the current behaviour: `chat_view.dart` 1156-1194 (the `m.image` path in the send function) runs `ExifStripper.strip` on JPEG at line 1193 (`lib/barechat/features/exif_stripper.dart`); the same chain is repeated at 4021-4040 in the second send path (verify its purpose when implementing). EXIF (date, place, device) now travels with the file. The send dialog gets a «убрать метаданные» toggle next to the photo, OFF by default; only when the sender turns it ON is `ExifStripper.strip` applied. See D7 and plan step 11.
5. A notification already shown is not removed after a revoke. With D1 that is acceptable by default (the message stays); with D4 ON it must be cancelled.
6. The 200 MiB attachment limit is client-only (`chat_controller.dart` 2352; `m.upload.size` is not queried by this code path). Query the server value and use the smaller.
7. Voice temp files have no expiry. Add an expiry sweep.
8. The logout wipe is a plain file remove. Tolerable (disk-level encryption is the user's protection); recorded here so nobody thinks it is secure erase.

### D7. Photos are sent as they are and kept permanently (owner, 24.11)

a. Send the original file as is: no transcode, no orientation baked into PNG (`chat_view.dart` 1177-1190, `ImageOrientation.bake` at 1184, which turns a JPEG into a PNG), no downscale (`MediaCompressor.compress` at 1196 runs only when the compress option is set; it must never be applied silently). The HEIC to JPEG transcode (`HeicTranscoder.transcode`, 1170) is also a change of the file and is not done by default. This conflicts with the REQ-CHAT-040 reason (recipients on platforms that cannot decode HEIC); the owner's rule wins, and that residual case keeps the honest "can't display HEIC" error in `message_bubble.dart`.

b. EXIF: see D6 item 4. Default is no stripping; the toggle in the send dialog is OFF.

c. All conversation media is kept permanently, at the recipient and at the sender, in a separate PERMANENT media archive, encrypted with the store key. The archive is not the cache. Today's evictable cache must not touch it:
   - the decrypted media cache, capped at 400 MiB with oldest-mtime eviction (`native/barechat_core/src/lib.rs`: `enforce_media_cache_cap` call at 6480, `MEDIA_CACHE_MAX_BYTES` at 6495, function at 6518);
   - the startup purge of files older than 7 days or beyond 500 MB (`lib/main.dart` 548-553, `_pruneMediaCaches`, backed by `barechat_prune_media_cache` at `lib.rs:6600`);
   - the «Очистить кеш» button (`lib/barechat/ui/media_settings.dart` `_clearCache` at 48, backed by `barechat_clear_media_cache` at `lib.rs:6565`).
   A redaction or an edit by the other side does not touch the archive under the default setting (D4). Only the device owner deletes from it, explicitly (per item, per room, or all). Settings show the archive size. The archive size is never capped by eviction.

d. A photo deleted by the sender stays visible at the recipient with the cross, like text (D1, D2).

e. Scenario checks are listed under "Scenario-check changes".

### D7 as implemented (task 1650)

- Sending: `lib/barechat/features/outgoing_media.dart` `prepareOutgoingBytes` is the only step between pick and upload. With the "Remove metadata" switch off (default) the bytes are returned unchanged (same sha256 as the file). With it on, `ExifStripper.strip` runs on JPEG and nothing else changes. The HEIC transcode, the orientation bake and the compress prompt are gone from both send paths in `chat_view.dart`. The switch (`BCRemoveMetadataToggle`) is shown above the composer while an attachment is staged.
- Archive: directory `media_archive` next to `media_cache` in the account store directory (`native/barechat_core/src/lib.rs`, `media_archive_dir`). Each entry is `nonce(12) || ChaCha20-Poly1305(plaintext)`, file name = hex SHA-256 of the entry key. The key is the store key; an account without one gets a random key in `media_archive.key` beside the store.
- Writers: `barechat_decrypt_media` archives every attachment it decrypts (received, encrypted rooms) and restores from the archive before going to the network when the cache file is gone; `barechat_archive_sent_media` archives every sent attachment (called from `chat_view.dart` after a successful send, keyed by content hash).
- Never deleted by: `enforce_media_cache_cap`, `prune_media_cache_dir` (the startup purge, `main.dart` `_pruneMediaCaches`) and `barechat_clear_media_cache`, none of which is given the archive directory. The only deleter is `barechat_delete_media_archive`, bound to the "Delete media archive" button in media settings (with a confirmation). Settings show the size (`barechat_media_archive_size`, KiB over the FFI).
- Not yet done: received media of UNENCRYPTED rooms is shown straight from its https URL and never passes through `barechat_decrypt_media`, so it is not archived; per-item and per-room delete; delete on room forget; the archive key lives in the store key's lifetime (no re-keying).

## What the server does and does not delete

The homeserver's sources are not available to this task, so this section is the Matrix specification plus what the client side can observe, not a reading of the server code.

- On redaction the spec requires the server to prune the event's content (keep only protocol keys). Media uploaded to the content repository is NOT pruned by a redaction: the redaction touches the event, not the uploaded file. Whether and when the server deletes the file (quarantine, retention job, never) is server configuration we cannot verify here.
- Edits are separate events. Redacting the original does not redact the `m.replace` events, and the reverse. Each one needs its own redaction.
- Server backups, replication to other servers in a federated room, and other participants' clients are outside the sender's reach. A recipient who keeps a copy under this ADR is one of those clients.
- Nothing here claims the server forgets. The product text must say "your copy is deleted; copies elsewhere may remain".
- The one thing we can observe from the client is the `/messages` result after a redaction (content pruned); the stand scenario records that as evidence for the specific server in use, nothing more.

## Event flow

```
 homeserver                core (native/barechat_core/src/lib.rs)           Dart                              UI
 ----------                ------------------------------------          ----                              --
 m.room.redaction  ---->  sync: matrix-sdk applies redaction to its  ->   timeline_event_to_json /         ChatController.
 m.replace         ---->  event cache (content pruned)  <== PROBLEM       raw_timeline_to_json (1709)       mergeIncomingEvents (2426)
                          /messages pages come back pruned                  -> redacted:true, content {}       applyRedactions (2517)  erases
                                                                                                              applyEdits (2579)       replaces
 After this ADR:
 m.room.redaction  ---->  core copies the ORIGINAL event JSON into   ->   local_history table:               ChatController keeps the target,
 m.replace         ---->  its own history store BEFORE the SDK prunes      (room, event_id, version, raw)     sets deletedBySender=true;
                          it; emits {kind: redaction|edit, target,         encrypted with the store key       edit => versions list;
                          snapshot} in new_events                          media file kept by event id        bubble draws cross / "изменено"
```

The decision point is the core: once the SDK has pruned its copy, the original text is gone, so the keeping has to happen in the core, before or beside the SDK, not in Dart.

## Map of the current code (master)

Redaction handling
- `native/barechat_core/src/lib.rs:5642` `barechat_redact` (send a redaction), `:5654` `barechat_redact_start`, `:10173` story delete.
- `lib.rs:1709-1742` `raw_timeline_to_json` computes `redacted` (from `unsigned.redacted_because` or empty content). `lib.rs:9872-9878` the same for story items.
- `lib.rs:4576` `barechat_get_messages` goes through `Room::messages()` and the event cache (`:4679` cache fallback, `:4609` `save_events` comment); `lib.rs:8020` `barechat_get_event`.
- `lib/barechat/domain/models.dart:405` `redacted`, `:459-466` `isRedaction`/`redactsId`, `:567-575` JSON parse.
- `lib/barechat/ui/chat_controller.dart:2426` `mergeIncomingEvents` (redactions collected at ~2443), `:2517` `applyRedactions` (empties body and content), `:305` redaction bookkeeping for reactions.
- `lib/barechat/ui/widgets/message_bubble.dart:2720` `_isRedacted` (renders a removed bubble).
- `lib/barechat/domain/sync_usecase.dart:667` notify-on-redaction preference.

Edit (m.replace) handling
- Send: `lib.rs:5755` `build_edit_content`, `:5794` `barechat_send_edit`, `:5881` `barechat_send_edit_start`, `:5826` `Replacement::new`.
- Receive: `chat_controller.dart:2579` `applyEdits` (newest wins, older text dropped, edit event dropped), `:1114-1140` local echo, `:3358-3366` filter of replaced events.
- `models.dart:485-496` `isEdited`; `message_bubble.dart:309`, `:2153`, `:2348` the "edited" suffix, "View edits" text (hard-coded English, no screen behind it), tooltip.

Local storage of event content
- Core: matrix-sdk event cache and state store (`lib.rs:4609`, `:4679`, `:4760` `barechat_clear_message_cache`, custom values at `:10151`); `outbox.sqlite3` (`:14368`); decrypted media files `:6284`, `:6457`, cap `:6518`, clear `:6565`, prune `:6600`.
- Dart: in-memory `ChatController.events`; reaction ids in preferences (`chat_controller.dart:295-330`); room list `lib/barechat/domain/room_store.dart` (previews only).

Delete-for-everyone UI and strings
- `chat_view.dart:4336` `_deleteMessage` (dialog with reason field, `Navigator.pop`), `:3585` bulk dialog, `:5185` selection toolbar, `:7642` call site; `chat_controller.dart:1975` `deleteMessage`; `message_bubble.dart:4544`, `:5849` delete tooltips; `thread_view.dart:183`.
- Strings in `lib/l10n/intl_en.arb`: `chatViewDeleteMessageTitle` (1339), `chatViewDeleteMessageTooltip` (1340, "cannot be undone"), `chatViewDeleteMessagesTitle` (1341), `chatViewNoPermissionToDelete` (1809), `chatViewLabelDeleteFailed` (1538), `settingLabelNotifyRedactions` (6682). The English dialog title and hint are partly not localized in `_deleteMessage`.

## Refactoring plan (ordered, each step separately testable)

1. Model. `lib/barechat/domain/models.dart`: add `deletedBySender` and `versions` (list of `{body, msgtype, content, ts}`) to `BCEvent`. Test: new `test/barechat/event_history_model_test.dart`, JSON round trip, default values unchanged.
2. Setting. `lib/barechat/domain/` app settings plus settings screen: `keepRemoteDeletions` default OFF-means-keep (the stored flag is the owner's «Разрешить ...» switch, default false). Test: `test/barechat/settings_allow_remote_delete_test.dart` default false, persisted, label text.
3. Dart redaction keep. `chat_controller.dart` `applyRedactions`: when the flag is false and the target was not sent by this account, set `deletedBySender` and keep body and content; flag true keeps current code. Test: extend `chat_timeline_features_test.dart` with both modes; falsify by reverting the branch and seeing the keep test fail.
4. Dart edit history. `applyEdits`: keep the older versions in `versions` (original included) when the flag is false; true keeps replace-only. Test: new `edit_history_test.dart` with two edits, order and sender check preserved (an edit from another sender is still ignored).
5. Core keep. `native/barechat_core/src/lib.rs`: a `local_history` store (encrypted, `secure_delete`) written before the SDK prunes; `raw_timeline_to_json` and `/messages` pages merge the stored original when the SDK returns it pruned; new_events carry the snapshot. Test: Rust unit tests against a mock homeserver (the `realistic` harness near `lib.rs:13153`): redaction arrives, page returns original; edit arrives, both versions returned. Rebuild the `.so` with a real `cargo build` before running Flutter tests.
6. Permanent media archive. Core (`native/barechat_core/src/lib.rs`): a separate archive directory next to, not inside, `media_cache_dir` (6284), files named by event id and encrypted with the store key, written when media is sent or first received (not only when opened). `enforce_media_cache_cap` (6518), `barechat_prune_media_cache` (6600) and `barechat_clear_media_cache` (6565) only ever list the cache directory and are left unchanged; the archive has its own functions: size, delete one, delete room, delete all, plus FFI bindings and `lib/barechat/domain/` wrappers (`BareChatBackend`). Redaction and edit by the other side leave it untouched while the flag is false; with the flag true a redaction removes that event's file. Settings (`lib/barechat/ui/media_settings.dart`) show the archive size and an explicit delete action; «Очистить кеш» text says the archive stays. Tests: Rust tests (new `archive_tests` next to the cache tests) fill the cache past 400 MiB and run prune and clear, archive untouched; redaction with flag false leaves the file, with flag true removes it; a file is readable after reopening the client (restart); the bytes on disk are not plaintext. Dart test: settings show the size and the cache button leaves it unchanged. Falsify by pointing the archive at the cache directory and seeing the clear test fail. Rebuild the `.so` with a real `cargo build`.
7. UI marks. `message_bubble.dart`: one grey tick / two grey ticks / two blue ticks / cross, same on own and others' messages; remove the removed-placeholder path for kept messages; «изменено» opens a `message_edit_history` sheet (new file under `lib/barechat/ui/`), including media. Localize all new text (`flutter gen-l10n`, run `check_l10n_english_echo.py` and read it in full). Test: widget tests in `test/barechat/` (new `message_ticks_test.dart`: each of the four states renders its own icon and colour; delivered never overrides read; sent stays when no ack) plus a semantics check that every state, the cross included, has its own label.
7a. Delivered ack, core and Dart (new step; D2a). Core, `native/barechat_core/src/lib.rs`: after the history store write of step 5 completes, collect persisted event ids per room and send one batched to-device message (custom type, for example `io.barechat.delivered`, body `{room_id, event_ids[]}`) encrypted to the sender's devices; gate it on the `sendReadReceipts` flag passed in from Dart; on the receiving side, handle the to-device event in the sync loop and emit `{kind: delivered, room_id, event_ids, from_user, from_device}` in new_events; FFI binding and `BareChatBackend` wrapper in `lib/barechat/domain/`. Dart: `lib/barechat/domain/models.dart` gets a per-event set of acked members; `lib/barechat/ui/chat_controller.dart` merges delivered events (idempotent, never lowers a read state) and computes "delivered" as at least one device in a direct room, all other members in a group. Tests: Rust unit tests in the `realistic` harness near `lib.rs:13153` (ack is sent only after the store write, so a forced write failure sends nothing; one message for N events in a batch; flag OFF sends nothing; a foreign-client sender ignores it); new `test/barechat/delivered_ack_test.dart` (direct: one ack gives delivered; group of three: one ack of two gives sent, both give delivered; repeated ack is a no-op; read after delivered stays read). Falsify by moving the send before the store write, and by counting one message per event, and seeing the matching tests fail. Rebuild the `.so` with a real `cargo build`. Must land before step 7 can show two grey ticks on real data; step 7 can ship first with the delivered state wired to a fake source in tests.
8. Delete dialog and delete-for-me. `chat_view.dart:4336` and `:3585`, `intl_en.arb` strings (D5), a local-only hide action. Test: widget test that the dialog text contains no "for everyone", and that hide-for-me removes only locally.
9. Setting ON path and purge. When ON: redaction erases text and media file, edits replace, notification cancelled; the "purge kept history" action. Test: both modes end to end in the core and Dart tests.
10. Hygiene (D6 items 1, 3, 5, 6, 7). Separate commits, each with its own test; none blocks steps 1-9.
11. Original send and EXIF toggle (D6 item 4, D7 a/b). `lib/barechat/ui/chat_view.dart` send path (1156-1197 and the second path at ~4021-4040): remove the HEIC transcode, the orientation bake to PNG and the silent compress for photos by default; run `ExifStripper.strip` only when the new «убрать метаданные» toggle is ON. The toggle is a `CheckboxListTile`/switch in the send dialog next to the photo (the pending-attachment dialog in `chat_view.dart`, and the `PendingAttachment` model gets a `stripMetadata` field, default false); new strings in `lib/l10n/intl_en.arb` and all locales (`flutter gen-l10n`, `check_l10n_english_echo.py` read in full). `exif_stripper.dart` stays, now optional. Tests: extend `test/barechat/chat_view_pending_files_test.dart` or add `test/barechat/send_original_photo_test.dart`: a JPEG with EXIF and orientation 6 goes out byte-identical (sha256 equal) with the toggle OFF, MIME still `image/jpeg`, no PNG conversion; with the toggle ON the EXIF segment is gone; the toggle is OFF on open. Falsify by re-enabling the strip call and seeing the byte-identity test fail. Existing tests that assert the baked PNG or the strip are updated by the owner of that test, with the reason stated; none is deleted silently.

## Scenario-check changes

Neither script has a message-revoke step today: the existing "revoke" in `tool/linux/wl_gates.sh` (G2, around line 201) and `e2ee_reaction_withdraw` in `tool/windows/stand_scenario.py` (around line 2230) revoke a REACTION, and `withdraw_view_problems` (2202) only checks that no «Сообщение удалено» bubble appears. `tool/linux/wl_scenario.sh` itself only mentions revoke in its header (line 18) and delegates to `wl_gates.sh`.

- `tool/linux/wl_scenario.sh` plus `wl_gates.sh`: add a message revoke step. B sends a line, B deletes it, A's frame must show the original text and a cross, never the placeholder. Add an edit step (A's frame shows the latest text with «изменено»; the version history opens and lists both). Output rows follow the existing table format.
- `tool/windows/stand_scenario.py`: add `revoke` to `BLOCKS` after `edit`, and extend `edit` (line 1941) to open the history and assert both versions by OCR. `DELETED_WORDS` (line 170) stays as the negative check.
- Default run: revoke gives original plus cross; edit shows both versions.
- A separate run with the setting ON (env switch, for example `SCN_ALLOW_REMOTE_DELETE=1`, applied by the scenario before the step): revoke erases and edit replaces, so the same checks invert.
- Both instruments must be falsified in both directions before they decide anything: run against a build where `applyRedactions` still erases (must FAIL the default run) and against the fixed build (must pass); the same for the ON run. OCR of a cross glyph is unreliable, so judge the cross by the semantics label or a pixel box, as the reaction chip is judged, not by OCR text alone.

- Delivered and read ticks (NEW step, after the send step, in both `tool/windows/stand_scenario.py` and `tool/linux/wl_gates.sh`): A sends a line to B while B's client is online but the chat is NOT opened on B (so nothing is read). Check 1: A's frame shows two grey ticks on that line while B has not read it, and not the blue state. Then B opens the chat and the line is read. Check 2: A's frame shows two blue ticks. Judge the tick state by the semantics label of the mark (sent / delivered / read), not by OCR or colour alone. Falsify both directions: against a build where the delivered ack is not sent (or the recipient has `sendReadReceipts` OFF) check 1 must FAIL (A still shows one tick); against a build that draws two blue ticks as soon as an ack arrives, check 1 must FAIL (blue before reading) and against a build that never turns blue, check 2 must FAIL; the fixed build passes both. Add a negative row with B's `sendReadReceipts` OFF: A keeps one tick. The scenario must also confirm which transport ran (to-device or custom receipt) from a core log line, so a silent fallback cannot pass.
- Photo checks (D7 e), run with the default setting and the toggle OFF:
  - a photo with EXIF is sent from one account and received at the other; the stored original on both sides and the file after download are byte-for-byte equal, sha256 equal (compute it from the files, not from the screenshot);
  - the sender revokes it; the photo is still there at the recipient, shows the cross, and opens;
  - the same check after a client restart, and again after «Очистить кеш».
  Each check is falsified in both directions: a build that strips or transcodes must fail the sha256 check, a build that stores the photo only in the cache must fail the after-«Очистить кеш» check, and the fixed build passes. New photo blocks go into `tool/windows/stand_scenario.py` and `tool/linux/wl_gates.sh`.

## Risks

- SDK applies redactions to its own store. The event cache content is pruned when a redaction syncs, so keeping needs a copy taken before that. If the SDK prunes before our hook sees the event (page load, restore from backup, a second device), the original is unrecoverable. Mitigation: hook at sync ingestion in the core; accept that history never seen live cannot be kept, and show the cross with the pruned state honestly (the mark only, no invented text).
- Version drift: a future SDK that prunes differently can silently break step 5. The Rust tests in step 5 are the guard.
- Storage growth: every edit and kept redaction adds content and media. Mitigation: the permanent archive (D7) is separate from the cache, so the cache cap (`:6495`) never evicts it; a visible size in settings, and the purge action.
- Privacy of the recipient keeping content: the sender believes a deletion happened. The sender's dialog (D5) must say the recipient's copy may remain. A recipient who keeps harmful content (private photos, abuse material) is now holding it by default; the setting (D4) is the user's exit, and legal exposure of retained content is the owner's call.
- Encrypted stores: keeping plaintext history makes the store key the single boundary; losing the key loses the history (accepted).
- Moderation: a room moderator's redaction of abusive content no longer clears recipients' devices by default. This conflicts with REQ-MOD-003 below. OPEN OWNER DECISION: whether moderator redactions are an exception to D1. This ADR does not decide it.
- Permanent archive growth: the archive is never evicted, so it grows with every photo in every conversation. Mitigation is only the visible size in settings and the explicit delete; a cap would contradict D7 and is the owner's call.
- Original photos carry date, place and device to every recipient by default; the toggle is the sender's control (D7).

## Risks added by D2a

- PRECONDITION for option (a): before any code relies on a custom receipt type, measure it on the real homeserver: send `/receipt/io.barechat.delivered/<event_id>` as a sandbox account and record the HTTP status and whether the receipt appears in the other account's sync. If it is rejected or not delivered, (a) is dead and (b) is the only path. This measurement is a step of its own and its result is recorded in this ADR. Until then (b) is the plan and nothing depends on (a).
- Option (b) depends on the sender's device list being known and fresh; a sender who adds a device later never gets acks for older events (acceptable: the ticks are best effort).
- To-device messages to many devices cost traffic; batching (D2a rule 4) is the control, and the Rust test for it is the guard.
- Group ticks need the member list at ack time; a member who never acks (foreign client, switch OFF) keeps the group at one tick forever. This is honest but may look like a bug; the accessibility label and the help text must say what the state means.
- An ack sent before local persistence would claim storage that did not happen; rule 1 and its test are the guard.
- The ack leaks online presence even though it is encrypted to the sender; tied to `sendReadReceipts` (D2a rule 6).

## Mapping to requirements

Searched `requirements/map/` and `requirements/audit/` for redact, delete and edit.

- REQ-CHAT-005 (`requirements/map/chat_timeline.xml:50`, user summary: «Delete a message and have it disappear from the conversation right away for everyone»). Reworded to the scheme (own deletion erases on my side; the other side keeps it with a red cross unless allowErase is on), so no longer in conflict with D1, D2, D5. Its reconcile note `requirements/reconcile/REQ-CHAT-005.md` still carries the old C1/C2 wording.
- REQ-MOD-003 (`requirements/map/moderation.xml:25`, "Delete a message in a room ... observe that removed messages are no longer visible"). CONFLICTS with D1 when a moderator redacts someone else's message. OPEN OWNER DECISION, not decided here (see risks): whether a moderator's redaction is an exception to D1.
- REQ-CHAT-042 (`chat_timeline.xml:405`, "Edits are saved and propagate to all clients"). Compatible and extended: edits propagate, and the history is kept; add a clause for the version history.
- REQ-MEDIA-044 (`requirements/map/media_files.xml:346`, caption edit keeps the attachment). Compatible; step 4 extends it to keeping earlier attachments.
- REQ-CHAT-030 (`chat_timeline.xml:310`, edit last message on key up). Unaffected.
- REQ-CHAT-016 (`chat_timeline.xml:154`, stories; redacted story items listed with `redacted: true`). Stories are a separate flow and out of scope here; flag for the owner.
- REQ-E2EE-010 (self-destruct, cited in `models.dart:499`). CONFLICTS in spirit: the code claims removal "for everyone"; with D1 recipients keep it. The self-destruct convention needs its own decision (D6 item 3).
- REQ-CHAT-040 (HEIC transcoded to JPEG before upload): CONFLICTS with D7 a; reword together with the send-original requirement.
- New requirements to write (none exists for them): keep-on-redaction default, edit version history, sent/delivered/read/cross marks, the delivered ack (batched, after persistence, tied to `sendReadReceipts`), the setting, permanent encrypted media archive separate from the cache, archive size in settings, send original file as is, EXIF kept by default with the «убрать метаданные» toggle, media-cache encryption, outbox encryption. Each must be added to `requirements/map/` with `scripts/check_requirements_index.py` passing.

## Consequences

The product keeps more than before, by default, and says so. Users who want the old behaviour have one switch. The core gains an encrypted history store and a permanent per-event media archive separate from the evictable cache; both need the hygiene items in D6 before the feature is described as private. Cost: twelve steps (7a added), of which 1-4 and 11 are Dart-only and shippable first, and 5, 6 and 7a need a Rust rebuild.
