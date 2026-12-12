# Vendored patch: matrix-sdk-crypto 0.18.0

BareChat carries a patched copy of `matrix-sdk-crypto` 0.18.0 because REQ-E2EE-026
needs to read whether an Olm session currently exists for a device, and the
crate exposes no public accessor for that fact.

## Origin

- Crate: `matrix-sdk-crypto` 0.18.0, `crates.io` registry
  (`registry+https://github.com/rust-lang/crates.io-index`), Apache-2.0
- Vendored from the local cargo registry cache
  (`~/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/matrix-sdk-crypto-0.18.0`),
  offline; no network involved.
- Only `src/store/mod.rs`, `src/machine/mod.rs`,
  `src/session_manager/sessions.rs` and `src/backups/mod.rs` differ from the registry copy; every other file is byte-identical.

## Why an upgrade is not an option

The 0.18 line is pinned project-wide (`matrix-sdk = "0.18"` pulls
`matrix-sdk-crypto` 0.18 transitively; the project also depends on it directly
for `OlmMachine`). The missing accessor is not a bug upstream would fix for us:
session existence is deliberately internal. The only public path to a session
read is `Store::get_sessions`, which is `pub(crate)`.

## The defect this serves

REQ-E2EE-026 (split out of REQ-E2EE-025): a second message sent to the same
still-unreachable device resolves `Ok(Sent)` — ordinary success — because the
`was_withheld_code_sent` latch REQ-E2EE-025's fix reads is sticky and never
resets, so the pre/post diff cannot re-detect the repeated failure. The only
live, non-stale discriminator between "device still unreachable" and "device
recovered" is whether an Olm session currently exists for the device in the
crypto store. This patch makes that read possible.

## The patch

One word: `Store::get_sessions` (`src/store/mod.rs:617`) goes from
`pub(crate)` to `pub`. No signature, behaviour, or visibility change beyond
that; the method is a pure store read with no side effects.

## Removing this override

`[patch.crates-io]` in `native/barechat_core/Cargo.toml` points at this
directory. If a future matrix-sdk-crypto release exposes session existence
publicly, delete the `[patch.crates-io]` entry and this directory together;
the registry copy will then be used unchanged.

## One-time-key count feed patch

Two new public methods on `OlmMachine` (`src/machine/mod.rs`, placed next to
the private `receive_keys_upload_response`):

- `set_one_time_key_counts(&BTreeMap<OneTimeKeyAlgorithm, UInt>)` — runs the
  same store transaction and the same `Account::update_key_counts` intake a
  `/keys/upload` response goes through, fed with a count the CLIENT fetched
  on its own instead of one the server volunteered.
- `stage_one_time_key_batch()` — generates at most one fresh batch of
  one-time keys when none are pending, WITHOUT touching
  `uploaded_key_count`: the batch leaves through the ordinary
  `outgoing_requests()` path and its response still goes through
  `receive_keys_upload_response` unchanged. Because the machine's own
  bookkeeping is not lowered, nothing here can feedback-loop: the server
  pool grows by at most one batch per explicit call, and the caller
  throttles how often it calls. This is the last resort for homeservers that
  never report a usable count anywhere.

Why any of this is needed: the machine refills its one-time-key pool only
when it learns the server-side count is low, and the only two intakes are the
`/sync` `device_one_time_keys_count` field (the spec does not require it
there) and a `/keys/upload` response (which only exists once the machine has
already queued an upload). A pool drained by `/keys/claim` therefore never
refills: `uploaded_key_count` stays stale-high, no upload is ever queued,
other devices get `m.no_olm` withheld room keys. The client heals this by
fetching the count per spec — an empty-body `/keys/upload` must be answered
with `one_time_key_counts` — and hands it to the first method; the generated
keys leave through the ordinary `outgoing_requests()` path and their
response goes through `receive_keys_upload_response` unchanged. Measured
29.11 on this project's own stand: the upload response's
`one_time_key_counts` and the non-standard count field in `/keys/query` both
come back as EMPTY maps — no usable count exists anywhere on that server,
which is why the staging method exists as the last resort. BareChat's caller
is `barechat_core`'s `refill_own_one_time_keys`.

Method shape mirrors `receive_keys_upload_response` exactly (same
`with_transaction`, same intake), minus `Account::mark_keys_as_published`:
nothing was uploaded by this call, so there are no local keys to mark
published. `Account::update_key_counts` is `pub(crate)`; these methods are
the public doors to it.

## Count-report correction (29.11, live re-measure)

The "both always EMPTY" claim above was measured with a DRAINED pool. Live
re-measure with a refilled pool: the empty-body `/keys/upload` poll IS
answered with a real `one_time_key_counts` (50 -> 35 across claim probes,
06:19Z debug log), and `/sync` carries
`device_one_time_keys_count: {"signed_curve25519": 49}`. The stand reports
the count per spec once the pool is non-empty; the empty map is what an
EMPTY pool looks like. `stage_one_time_key_batch` therefore remains the
bootstrap for a dead pool, and the spec path sustains it afterwards.

## Last-claim missing devices (REQ-E2EE-030)

`SessionManager` (`src/session_manager/sessions.rs`) keeps
`last_claim_missing`: the devices the MOST RECENT `/keys/claim` response left
without a one-time key (overwritten by every response, set in
`handle_otk_exhaustion_failure`). New public `OlmMachine::take_last_claim_missing_devices(lift_backoff)`
(`src/machine/mod.rs`) returns and empties it; with `lift_backoff` it also
removes exactly those devices from `failed_devices`, so the next
`get_missing_sessions` claims them again instead of skipping them for the
back-off period. The matrix-sdk `preshare_room_key` retry loop is the only caller.

## Lock order in sign_backup (first sync of a fresh login)

`BackupMachine::sign_backup` (`src/backups/mod.rs`) now takes the device
signature first, under the store cache and the account, releases both, and only
then locks the private cross-signing identity. Upstream locks the identity
first and the account second.

Why: everywhere else in the crate the order is store cache, then account, then
private identity. `OlmMachine::outgoing_requests` and `upload_device_keys` hold
the account while `keys_for_upload` locks the identity to sign device keys that
are not uploaded yet, which is the state of every fresh login and only then.
Upstream's own comment in `OlmMachine::bootstrap_cross_signing` names the same
class ("we will deadlock in `upload_device_keys()` which locks private identity
again"); `sign_backup` was the one place that still inverted it. With a
history-backup creation (`backups().create()` from `Recovery::enable`) running
at the same moment as the crypto flusher's first outgoing-requests pass, each
side held what the other waited for. The sync round's store transaction (a
write lock on the store cache) queues behind the flusher's read of the cache,
so the first `/sync` of the login never finished: the first-sync stall of fresh
logins, seen as ~60 s round timeouts with an idle runtime and a server that
answered in 1 ms.

Signing order of the signatures is unchanged (master key first, then device);
only the locks are taken in a different order, so the signed `auth_data` is
identical. Regression test: `native/barechat_core/src/tests_crypto_lock_order.rs`
(two tasks on one fresh in-memory `OlmMachine`, `outgoing_requests` against
`sign_backup`; froze for 60 s before the patch, finishes at once after).

Removing this override: delete this section together with the patch once an
upstream release locks in the crate's order in `sign_backup`.
