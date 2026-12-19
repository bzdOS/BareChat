# Vendored patch: matrix-sdk-crypto 0.21.0

BareChat carries a patched copy of `matrix-sdk-crypto` 0.21.0 (bumped from 0.18.0). Patches ported from 0.18.0 vendor (see git history for 0.18 VENDOR-PATCH).

## Patches ported to 0.21.0

1. **`Store::get_sessions` pub** (`src/store/mod.rs`) — `pub(crate)` -> `pub` (REQ-E2EE-026). Pure visibility.
2. **OTK count feed** (`src/machine/mod.rs`): `set_one_time_key_counts(&BTreeMap<OneTimeKeyAlgorithm, UInt>)` (same tx+intake as upload response, no mark_keys_as_published) and `stage_one_time_key_batch()` (generate one batch when none pending, no uploaded_key_count touch). 0.21 signature: `update_key_counts(..., is_missing_count_zero=false)`.
3. **Last-claim missing devices** (REQ-E2EE-030): `SessionManager.last_claim_missing` + `take_last_claim_missing_devices(lift_backoff)` (`src/session_manager/sessions.rs`) and `OlmMachine::take_last_claim_missing_devices` (`src/machine/mod.rs`). Re-applied to 0.21 session manager shape.
4. **Lock order in sign_backup** (`src/backups/mod.rs`): device signature taken FIRST (under cache+account), released, THEN private identity locked. Upstream 0.21 inlined signing in the unsafe order (identity before account) — deadlock risk with `outgoing_requests()`/`upload_device_keys()` on fresh login. Re-applied on 0.21 structure; supports v1 + hybrid auth data via generic `verify_auth_data_v1<T: SignedJsonObject>`.
5. **Hybrid hook** (`src/hybrid_hook.rs`, `src/lib.rs`): PQ signature hook registration (`set_hybrid_hook`/`clear_hybrid_hook`/`current`).
6. **Hybrid hook call sites** (`src/olm/account.rs`, `src/identities/manager.rs`): device-keys attach (unsigned + signed), master-key attach, incoming device/master verify (reject on invalid BareChat-marked key). `UnsignedDeviceInfo` keeps its extra fields in a `serde_json::Map` exposed via `extra_fields`/`extra_fields_mut`, and `is_empty` counts them so `skip_serializing_if` does not drop the hybrid marker/vk/sig.
7. **BareChatHybridV2 backup** (`src/backups/keys/hybrid.rs` new; `backup.rs`, `decryption.rs`, `keys/mod.rs`, `src/types/backup.rs`, `src/olm/utility.rs` SignedJsonObject for HybridAuthData): hybrid X25519+ML-KEM-768 backup format, seal/open, auth-data variant, encrypt/decrypt/verify branches.

## libolm-compat (0.21 removed it)

Upstream 0.21 dropped vodozemac feature `libolm-compat` (0.18 vendor had it). Decision (this bump): **not re-enabled**. BareChat targets vodozemac 0.12 native pickle/format; no libolm pickle import path is used by barechat_core. Confirm during acceptance by running full crypto/store tests and old-store read (account, Olm sessions, inbound Megolm) on a real pre-bump store; if a libolm-compat regression appears, re-add the feature in vendor Cargo.toml.

## vodozemac

Pinned `0.12.0` (same as 0.18 vendor). No version bump.

## Removing this override

`[patch.crates-io]` in `native/barechat_core/Cargo.toml` points at this directory. If upstream exposes session existence publicly and absorbs these patches, delete patch entry + this dir.
