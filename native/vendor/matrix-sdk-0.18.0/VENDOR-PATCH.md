# Vendored patch: matrix-sdk 0.18.0

BareChat carries a patched copy of `matrix-sdk` 0.18.0 because REQ-E2EE-026
needs the `OlmMachine` handle to reach the crypto store (see the
`matrix-sdk-crypto` 0.18.0 vendor patch), and the only public accessor is
gated behind a `_for_testing` API this project rejects for production code.

## Origin

- Crate: `matrix-sdk` 0.18.0, `crates.io` registry
  (`registry+https://github.com/rust-lang/crates.io-index`), Apache-2.0
- Vendored from the local cargo registry cache
  (`~/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/matrix-sdk-0.18.0`),
  offline; no network involved.
- Only `src/encryption/mod.rs` differs from the registry copy; every other
  file is byte-identical.

## Why an upgrade is not an option

The 0.18 line is pinned project-wide (`matrix-sdk = "0.18"` in
`native/barechat_core/Cargo.toml`). The accessor we need
(`Encryption::olm_machine`) is `pub(crate)`; the only public path is
`Encryption::olm_machine_for_testing`, available solely under
`feature = "testing"`, and this project has explicitly rejected `_for_testing`
APIs on the production send path (see `native/barechat_core/src/lib.rs`,
`ensure_recipient_devices_fresh` doc comment: "a `_for_testing` API has no
place on a production send path").

## The defect this serves

REQ-E2EE-026 (split out of REQ-E2EE-025): a second message sent to the same
still-unreachable device resolves `Ok(Sent)` because the
`was_withheld_code_sent` latch is sticky and never resets. The fix reads
Olm-session existence through `OlmMachine::store()`, which needs the machine
handle. This patch makes that handle reachable.

## The patch

One word: `Encryption::olm_machine` (`src/encryption/mod.rs:521`) goes from
`pub(crate)` to `pub`. No signature, behaviour, or visibility change beyond
that; it is the same read-only accessor the crate uses internally.

## Removing this override

`[patch.crates-io]` in `native/barechat_core/Cargo.toml` points at this
directory. If a future matrix-sdk release makes `olm_machine` public (or this
project lifts its `_for_testing` rejection), delete the `[patch.crates-io]`
entry and this directory together; the registry copy will then be used
unchanged.

## Outbox patch

`RoomSendQueue::push` and `RoomSendQueue::send_raw` now accept an optional
caller-supplied transaction id (`Option<OwnedTransactionId>`). When `Some`,
that id is used for the queued request instead of generating a new one;
`None` keeps the previous behavior (`TransactionId::new()`). A new method
`send_raw_with_txn` exposes this to callers. All other call sites pass `None`.

## Reaction encryption patch

`SendRawMessageLikeEvent::into_future` (`src/room/futures.rs`) no longer skips
encryption for `m.reaction` in an encrypted room: upstream sent reactions as
plaintext by event type. The `m.reaction` branch is removed so reactions take
the same encrypt path as every other event (`Room::send` and `Room::send_raw`
share it). Receiving needed no change: the SDK decrypts `m.room.encrypted`
generically and plaintext reactions from other clients are still delivered.
Checked by `scripts/e2ee_reaction_probe.sh` (REQ-E2EE-003).

## Sync without the outgoing E2EE requests

`Client::sync_once` awaits `send_outgoing_requests()` before and after the
`/sync` round trip (keys upload, keys query, key backup), each request with
its own timeout. The processed sync response is therefore held behind crypto
round trips: on a slow route a fresh login showed an empty chat list for the
whole time the first keys upload and keys query took to time out.

The patch, `src/client/mod.rs` and `src/encryption/mod.rs`:

- `Client::sync_once` is now a wrapper over a private `sync_once_impl` with
  the same body; behaviour is unchanged.
- New `Client::sync_once_without_outgoing_requests`: the same call without the
  two flushes. The caller flushes with `Client::send_outgoing_requests`, which
  goes from `pub(crate)` to `pub`. The SDK's own sliding sync already sends the
  E2EE requests concurrently with its sync request for the same reason.
- `send_outgoing_requests` takes a lock (`EncryptionData::outgoing_requests_lock`)
  so a background flush and a flush inside `sync_once` never send the same
  request twice (the machine hands a request out until it is marked sent).

There is no SDK setting or public hook that skips the flush: the pre-sync call
sits in front of the `/sync` request itself, so an event handler or
`subscribe_to_all_room_updates` could not help the first round.

## Room-key claim retry (REQ-E2EE-030)

`Room::preshare_room_key` (`src/room/mod.rs`) claimed one-time keys once. When
the response left a known device without a one-time key (typically the server
had handed the key out to an earlier claim whose answer was lost), the SDK put
the device in its claim back-off, `share_room_key` gave it only
`m.room_key.withheld` `m.no_olm`, and the event was sent: undecryptable for
that device for good.

The patch: the claim moves into the new `claim_room_key_recipients_with_retry`.
After each claim it asks `OlmMachine::take_last_claim_missing_devices` (see the
`matrix-sdk-crypto` vendor patch) which devices that response missed; if there
are any it sleeps 2 s, then 4 s, and claims again, at most three claims. Before
a retry the back-off of exactly those devices is lifted; after the last claim
it stays, as before, and the send proceeds with today's `m.no_olm` withheld. The
store lock (`spin_lock_store`) is now taken after the claims, so the sleeps hold
no lock. A claim transport error still fails the send as before.
