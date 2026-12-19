# Vendored patch: matrix-sdk 0.21.0

BareChat carries a patched copy of `matrix-sdk` 0.21.0 (bumped from 0.18.0).

## Origin
- Crate: `matrix-sdk` 0.21.0, crates.io, Apache-2.0. Vendored from local cargo registry cache, offline.
- Upstream 0.21 base; BareChat patches re-applied on top.

## Patches carried from 0.18.0 vendor (re-applied to 0.21)

1. **`Encryption::olm_machine` pub** (`src/encryption/mod.rs`) — `pub(crate)` -> `pub` (REQ-E2EE-026). 0.21 still declares it `pub` in this vendored copy; verify visibility matches need.
2. **Outbox txn id** (`src/send_queue/mod.rs`): `push_with_txn` accepts optional caller-supplied transaction id; `send_raw_with_txn` exposed; `SendRawEvent` carries txn. 0.21 queue API changed (push takes no txn arg upstream) — adapted to 0.21 structure.
3. **Reaction encryption**: 0.21 upstream encrypts reactions in encrypted rooms by default (upstream behavior changed); no BareChat patch needed (confirmed by absence of reaction-skip branch in futures).
4. **Sync without outgoing E2EE requests** (`sync_once_without_outgoing_requests`): re-applied on 0.21 as `sync_once_impl(settings, flush_outgoing_requests)`, with `send_outgoing_requests` serialised by `outgoing_requests_lock` so a background flusher and the sync flush cannot send a request twice.
5. **Room-key claim retry** (REQ-E2EE-030): `preshare_room_key` retries `/keys/claim` up to three times using `OlmMachine::take_last_claim_missing_devices` (2 s then 4 s, store lock taken after the claims). BareChat crypto side (last_claim_missing/take_last_claim_missing_devices) is ported.
6. **Bounded 404 send retry** (`send_queue/mod.rs`): classify a failed send once — 404 is retried in the sending task with 250 ms doubling backoff up to 5 attempts before parking; transient/network failures keep the request queued for re-enable; other errors park. `QueueWedgeError::from` reports the exhausted 404 retry budget.

## libolm-compat
0.21 dropped vodozemac `libolm-compat`. Not re-enabled. See crypto VENDOR-PATCH.md.

## Removing this override
Delete `[patch.crates-io]` entry and this directory when upstream covers these needs.
