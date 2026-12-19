# Vendored patch: matrix-sdk 0.21.0

BareChat carries a patched copy of `matrix-sdk` 0.21.0 (bumped from 0.18.0).

## Origin
- Crate: `matrix-sdk` 0.21.0, crates.io, Apache-2.0. Vendored from local cargo registry cache, offline.
- Upstream 0.21 base; BareChat patches re-applied on top.

## Patches carried from 0.18.0 vendor (re-applied to 0.21)

1. **`Encryption::olm_machine` pub** (`src/encryption/mod.rs`) — `pub(crate)` -> `pub` (REQ-E2EE-026). 0.21 still declares it `pub` in this vendored copy; verify visibility matches need.
2. **Outbox txn id** (`src/send_queue/mod.rs`): `push_with_txn` accepts optional caller-supplied transaction id; `send_raw_with_txn` exposed; `SendRawEvent` carries txn. 0.21 queue API changed (push takes no txn arg upstream) — adapted to 0.21 structure.
3. **Reaction encryption**: 0.21 upstream encrypts reactions in encrypted rooms by default (upstream behavior changed); no BareChat patch needed (confirmed by absence of reaction-skip branch in futures).
4. **Sync without outgoing E2EE requests** (`sync_once_without_outgoing_requests`): NOT ported to 0.21 in this bump. barechat_core call site switched to `sync_once` (TODO: re-port if latency regression measured). Upstream 0.21 sync path differs.
5. **Room-key claim retry** (REQ-E2EE-030): `preshare_room_key` retry using `OlmMachine::take_last_claim_missing_devices`. NOT ported in this turn (needs careful re-apply on 0.21 preshare flow). BareChat crypto side (last_claim_missing/take_last_claim_missing_devices) IS ported.

## Not ported / TODO
- sync_once_without_outgoing_requests (barechat_core uses sync_once for now)
- preshare_room_key claim retry loop (crypto hook present; room/mod.rs retry loop not re-applied)

## libolm-compat
0.21 dropped vodozemac `libolm-compat`. Not re-enabled. See crypto VENDOR-PATCH.md.

## Removing this override
Delete `[patch.crates-io]` entry and this directory when upstream covers these needs.
