# Vendored patch: matrix-sdk 0.21.0

BareChat carries a patched copy of `matrix-sdk` 0.21.0 (bumped from 0.18.0).

## Origin
- Crate: `matrix-sdk` 0.21.0, crates.io, Apache-2.0. Vendored from local cargo registry cache, offline.
- Upstream 0.21 base; BareChat patches re-applied on top.

## Patches carried from 0.18.0 vendor (re-applied to 0.21)

1. **`Encryption::olm_machine` pub** (`src/encryption/mod.rs`) — `pub(crate)` -> `pub` (REQ-E2EE-026). 0.21 still declares it `pub` in this vendored copy; verify visibility matches need.
2. **Outbox txn id** (`src/send_queue/mod.rs`): `push_with_txn` accepts optional caller-supplied transaction id; `send_raw_with_txn` exposed; `SendRawEvent` carries txn. 0.21 queue API changed (push takes no txn arg upstream) — adapted to 0.21 structure.
3. **Reaction encryption** (`src/room/futures.rs`, `prepare_message_like_event`): 0.21 upstream still skips encryption for `m.reaction` ("Reactions are currently famously not encrypted"), so a reaction in an encrypted room left as cleartext `m.reaction`. BareChat removes that skip: a reaction is encrypted like any other message-like event (REQ-E2EE-003). The earlier note claiming the branch was absent was wrong; the guard test in `barechat_core` (`tests_reaction_encryption.rs`) pins it.
4. **Sync without outgoing E2EE requests** (`sync_once_without_outgoing_requests`): re-applied on 0.21 as `sync_once_impl(settings, flush_outgoing_requests)`, with `send_outgoing_requests` serialised by `outgoing_requests_lock` so a background flusher and the sync flush cannot send a request twice.
5. **Room-key claim retry** (REQ-E2EE-030): `preshare_room_key` retries `/keys/claim` up to three times using `OlmMachine::take_last_claim_missing_devices` (2 s then 4 s, store lock taken after the claims). BareChat crypto side (last_claim_missing/take_last_claim_missing_devices) is ported.
6. **Bounded 404 send retry** (`send_queue/mod.rs`): classify a failed send once — 404 is retried in the sending task with 250 ms doubling backoff up to 5 attempts before parking; transient/network failures keep the request queued for re-enable; other errors park. `QueueWedgeError::from` reports the exhausted 404 retry budget.
7. **Delete after a lost answer** (`send_queue/mod.rs` `MAYBE_DELIVERED`, `http_client`, `room/futures.rs`): a send that may be stored on the server although nothing confirmed it keeps its request when aborted (in flight, later, or after a restart): the redaction is saved, the request is resent with the same transaction id and then redacted. The mark is one state-store value per room, written before the request leaves and taken back when the server refused it, or when no try of the first attempt got through (`RequestObserver::delivery_unknown`: a failure past the connection, or a 502/504, in any HTTP try). A mark left by a process killed while it was still connecting errs towards send-then-redact. Guarded by `barechat_core` `tests_abort_send`.

8. **No device left out by a late device list** (REQ-E2EE-030, `room/mod.rs`, `preshare_room_key` and `share_room_key`; upstream claims one-time keys, then shares, and a device learned in between is sent `m.room_key.withheld`/`m.no_olm`, so it never reads that message): after the share is computed and before anything is sent, if it holds an `m.room_key.withheld`, `get_missing_sessions` is asked for the room's members under `key_claim_lock`; if there is something to claim, the unsent session is discarded and the claim and share are made again, at most three shares, the last one sent as upstream would. Devices the server has no one-time key for are in the claim back-off and do not count. Guarded by `barechat_core` `a_device_learned_during_the_claim_reads_the_message_being_sent`.
9. **One key query for several users** (REQ-E2EE-030), `src/encryption/mod.rs`,
   new `Encryption::query_device_lists`. Upstream exposes only
   `request_user_identity`, one user per `/keys/query`; asking the members of a
   large room one after another did not fit the budget of a send queue resume,
   which then never ended. Guard test
   `a_large_room_is_asked_in_one_query_after_an_outage`.
- **Send outcome as a state** (`send_queue/mod.rs`, `RoomSendQueue::sent_event_id`): the queue remembers the event ids of the last 256 confirmed sends of a room, recorded before the request leaves the store, so a waiter that missed `SentEvent` still learns the send is done. Guarded by `barechat_core` `tests_media_idle_wait`.

- **Sync split into fetch and apply** (`client/mod.rs`, `Client::sync_fetch`, `Client::sync_apply`): `process_sync` saves the sync token before it returns, so a deadline around the whole `sync_once` could drop an applied delta for good. BareChat bounds only the fetch and always runs the apply to its end. Guarded by `barechat_core` `tests_sync_cut`.

- **Reconnect** (`http_client`, `client/mod.rs`, `Client::reconnect`): a request in flight on a connection that is dead waits out its timeout (30-40 s), the send queue's own included, and nothing outside the SDK can reach it. `reconnect` swaps the transport and makes the repeatable requests in flight again on new connections. Guarded by `barechat_core` `tests_send_queue_resume` (`resume_time_*`). `Reconnect::KeepSending` leaves a body of 1 MiB or more while it keeps going out (guarded by `a_large_upload_still_going_out_is_not_sent_again_after_a_sleep`). `Reconnect::Idle` only swaps the transport (the sync loop, after a round nobody answered); guarded by `after_a_round_nobody_answered_the_next_one_takes_a_new_connection`.

- **Device list trust** (`client/device_list_trust.rs`, `Client::doubt_device_lists`, `room/mod.rs` `preshare_room_key`): after a break of the connection (a failed sync round, renewed connections, a sleep) a device list answered before it is asked for again before a room key is shared; `query_device_lists` records when each answered query was asked; `allow_unanswered_device_lists` lets a room through when the caller's hold limit ends. Guarded by `barechat_core` `tests_send_queue_resume` (`a_text_typed_*`).

- **A sent request does not come back** (`send_queue/mod.rs`, `apply_dependent_requests`): `mark_as_sent` marks the dependents and removes the request in two writes; a client closed between them left an upload that had been made at the head of the queue, wedged for want of its media, and the room sent nothing more. A dependent with a parent key means the parent was sent: the parent is removed first. Guard test `a_client_closed_at_any_point_of_a_file_send_leaves_no_stuck_entry`.

## libolm-compat
0.21 dropped vodozemac `libolm-compat`. Not re-enabled. See crypto VENDOR-PATCH.md.

## Removing this override
Delete `[patch.crates-io]` entry and this directory when upstream covers these needs.
