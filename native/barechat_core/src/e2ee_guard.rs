// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;
use futures_util::stream::{FuturesUnordered, StreamExt};

/// Backup-download strategy for freshly-built clients: OneShot means a
/// successful `recovery().recover()` (REQ-MISC-013) also downloads every
/// historic room key from the server-side backup, not just the backup
/// decryption key itself — otherwise restored messages stay undecryptable.
/// Documented tradeoff (matrix-sdk's own doc comment on this, backups/mod.rs):
/// this does not paginate and can be slow for accounts with very large
/// encrypted history. Acceptable for BareChat's scale.
pub fn encryption_settings() -> EncryptionSettings {
    EncryptionSettings {
        backup_download_strategy: BackupDownloadStrategy::OneShot,
        ..Default::default()
    }
}

/// How long a member's device list is trusted before a send re-queries it.
/// The homeserver never delivers device_lists.changed (measured), so a new
/// device of a member can only be found by asking. 60 s keeps the cost to at
/// most one /keys/query per member per minute of sending, while a freshly
/// signed-in device is picked up by the next send after a minute at worst.
/// Upper bound for the whole per-send refresh (all members together).
pub const RECIPIENT_REFRESH_BUDGET: Duration = Duration::from_secs(5);

pub const RECIPIENT_QUERY_TTL: Duration = Duration::from_secs(60);

// REQ-E2EE-029: the last live /keys/query per member is kept per account in
// `AccountState::recipient_last_query` (used with `recipient_query_due`),
// not process-wide: another account's query must not throttle this one's.

/// Pure freshness decision: query when never queried or the last query is at
/// least `ttl` old. `now` is injected so tests do not sleep.
pub fn recipient_query_due(
    last: Option<std::time::Instant>,
    now: std::time::Instant,
    ttl: Duration,
) -> bool {
    match last {
        None => true,
        Some(t) => now.saturating_duration_since(t) >= ttl,
    }
}

// START_MARK_RECIPIENT_STALE
/// purpose: Forget when `user_id` was last queried BY THIS ACCOUNT so its next
///   encrypted send re-queries it (call after a membership event of that user).
/// input: the account state, the member user id.
/// output: none.
/// sideEffects: removes one entry from this account's recipient_last_query.
pub fn mark_recipient_stale(state: &AccountState, user_id: &str) {
    if let Ok(mut m) = state.recipient_last_query.lock() {
        m.remove(user_id);
    }
}
// END_MARK_RECIPIENT_STALE

/// REQ-E2EE-016 fix: closes the race that made `/keys/claim` never fire for
/// a just-joined room member.
///
/// Root cause (confirmed live against a real homeserver with two independent
/// processes, see `e2ee_rootcause_diagnostic` below): matrix-sdk-base's
/// `share_room_key` picks recipients from the LOCAL state store's room
/// membership (client.rs:1021, `RoomMemberships::JOIN`/`ACTIVE` depending on
/// history visibility) — that part is always fresh, since it's populated by
/// ordinary `/sync` processing. But matrix-sdk-crypto's DEVICE list for a
/// member is only populated by a `/keys/query` round-trip, which is only
/// EVER triggered by `OlmMachine::update_tracked_users` being called for
/// that member, which itself only happens as a side effect of processing a
/// `/sync` response that shows their membership as newly changed (see
/// `matrix-sdk-base-0.18.0/src/response_processors/e2ee/tracked_users.rs`).
/// If the sender's client already knew about the member (e.g. they were
/// invited when the room was created, so `RoomMemberships::ACTIVE` already
/// includes them) but never separately synced past the moment they actually
/// JOINED and uploaded their own device keys, that member is never marked
/// for tracking, `/keys/query` never fires, the device list for them stays
/// empty, and `Room::preshare_room_key`'s own `client.claim_one_time_keys`
/// call has zero devices to claim against — `share_room_key` logs "doesn't
/// need to be shared with anyone" and marks the (undeliverable) session
/// shared. No error anywhere; the send "succeeds". This is exactly the
/// silent zero-recipient failure this project's two-party audit caught.
///
/// The fix: immediately before sending into an encrypted room, force a live
/// `/keys/query` for each other member whose last successful live query in
/// this process is older than `RECIPIENT_QUERY_TTL` (60 s) or missing, via
/// the vendored `Encryption::query_device_lists` (see that crate's
/// VENDOR-PATCH.md), a genuine synchronous round-trip, not a queued
/// background request. A member event for a user (`mark_recipient_stale`)
/// drops that user's record so their next send re-queries at once.
///
/// WHY NOT RELY ON SYNC: the homeserver never delivers device_lists.changed
/// (measured), so neither a peer re-minting its store under the same device
/// id nor a member signing in on a NEW device is ever announced; asking is
/// the only way to learn it. The TTL bounds the cost to at most one query
/// per member per minute of sending (never per message). Once a new device
/// is known, the next room-key share includes it with no session rotation:
/// the SDK tracks share state per device and shares to every device still
/// `NotShared` (matrix-sdk-crypto group_sessions/mod.rs).
///
/// The whole refresh is bounded by `RECIPIENT_REFRESH_BUDGET` so an offline
/// or slow server cannot stall a send; on timeout or failure the send goes
/// ahead with the devices already known and the failed member is retried on
/// the next send (the record is stamped only on success).
///
/// All due members are asked in ONE `/keys/query`: one request per member
/// under a shared budget never reached the last members of a large room.
///
/// Verified live (two independent processes, two independent accounts,
/// real disposable Synapse) both ways: reproduced the zero-`/keys/claim`,
/// zero-decrypt failure with this call removed, and confirmed `/keys/claim`
/// fires and the recipient decrypts real plaintext with it in place — see
/// `bc_console racefix base alice|bob` (`src/console_racefix.rs`) and this file's
/// own `e2ee_rootcause_diagnostic` test module.
/// REQ-CHAT-064/065 regression, found and fixed by this pass's own
/// verification rerun (not by inspection): this used to call
/// `room.latest_encryption_state().await` first, which internally calls
/// `Room::request_encryption_state` (the vendored matrix-sdk 0.18.0 crate,
/// src/room/mod.rs) — that function does a REAL, AWAITED
/// `GET /rooms/{id}/state/m.room.encryption` network round trip whenever the
/// room's encryption state hasn't been explicitly marked "synced" yet (its
/// own `is_unknown()` gate), which is true for any UNENCRYPTED room that has
/// never had that specific state key requested — an ordinary full `/sync`
/// response never sets that flag for a room with no `m.room.encryption`
/// event at all (matrix-sdk-base-0.18.0's `RoomInfo::handle_state_event`
/// only marks it synced when an encryption event IS present). Concretely:
/// re-running `kill_mid_send_survives_and_is_recoverable` (REQ-CHAT-065's
/// own regression test) after REQ-E2EE-016 added this call FAILED — the
/// child process hung inside this network call (through the test's
/// `StallProxy`, which never responds) before `RoomSendQueue::send_raw`/
/// `send_attachment` ever got to durably persist anything, so a kill during
/// that hang lost the message outright, exactly the defect REQ-CHAT-065
/// fixed. Root-caused with `eprintln!` instrumentation bisecting each
/// `.await` point in `barechat_send_message`/`barechat_send_media`, not
/// guessed. Fixed by using the LOCAL-ONLY, synchronous
/// `room.encryption_state()` (no network, ever) instead: an `Unknown` state
/// degrades to "treat as not encrypted for this prefetch", which only
/// skips this function's own best-effort device-freshness nudge for a room
/// whose encryption state this client has never observed — it does not
/// skip encryption itself (the send queue's own crypto machinery still runs
/// at actual send time with whatever devices are known then), and it can
/// never block the durable-write-before-network step that matters for
/// REQ-CHAT-064/065. Re-verified: both `kill_mid_send_survives_and_is_
/// recoverable` and this fix's own new `media_kill_mid_upload_survives_and_
/// is_recoverable` pass after this change.
pub async fn ensure_recipient_devices_fresh(state: &AccountState, room: &Room) {
    let _ = refresh_recipient_devices(state, room, Due::Stale, RECIPIENT_REFRESH_BUDGET).await;
}

/// Which members a refresh pass asks about.
#[derive(Debug, Clone, Copy)]
pub(crate) enum Due {
    /// Those whose last answer is older than `RECIPIENT_QUERY_TTL`.
    Stale,
    /// Everyone.
    All,
    /// Those not answered since the given moment, and those with no known
    /// device (a later answer may list one).
    NotAskedSince(std::time::Instant),
}

/// Most users in one `/keys/query`, the same as the SDK's own batches.
const KEYS_QUERY_CHUNK: usize = 250;

/// True when `member`'s device list was answered at or after `since`, and the
/// connection was not broken after that.
fn answered_since(state: &AccountState, client: &Client, member: &UserId, since: std::time::Instant) -> bool {
    client.device_list_current(member) && state.recipient_last_query.lock()
        .ok()
        .and_then(|m| m.get(member.as_str()).copied())
        .is_some_and(|t| t >= since)
}

/// True when every other ACTIVE member of `room` was answered at or after `since`.
async fn room_answered_since(state: &AccountState, room: &Room, since: std::time::Instant) -> bool {
    let client = room.client();
    let own_user_id = client.user_id();
    active_members(room).await.iter()
        .filter(|m| own_user_id != Some(m.as_ref()))
        .all(|m| answered_since(state, &client, m, since))
}

/// Result of one member's device refresh attempt, for the zero-recipient
/// diagnostic line. Never carries an identifier.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RefreshOutcome {
    /// Not queried: the last live query was younger than the TTL.
    Fresh,
    /// `/keys/query` answered.
    Ok,
    /// `/keys/query` returned an error.
    Failed,
    /// The budget ran out while this member was in flight or still waiting.
    TimedOut,
}

impl RefreshOutcome {
    fn label(self) -> &'static str {
        match self {
            RefreshOutcome::Fresh => "fresh",
            RefreshOutcome::Ok => "ok",
            RefreshOutcome::Failed => "failed",
            RefreshOutcome::TimedOut => "timeout",
        }
    }
}

/// Outcomes of one refresh pass, one entry per ACTIVE member other than the
/// sender, in an arbitrary but stable order (an index, never an id).
#[derive(Debug, Clone, Default)]
pub(crate) struct RefreshReport {
    /// The members the outcomes belong to, same order (never logged).
    pub(crate) members: Vec<OwnedUserId>,
    pub(crate) outcomes: Vec<RefreshOutcome>,
    pub(crate) elapsed_ms: u64,
}

impl RefreshReport {
    /// True when every member's list was answered by a live query.
    fn all_ok(&self) -> bool {
        self.outcomes.iter().all(|o| *o == RefreshOutcome::Ok)
    }
    /// Members whose refresh did not succeed (failed or ran out of budget)
    /// and who have no known device: they could not decrypt a message sent
    /// now, even when other members' devices are known.
    async fn unrefreshed_without_devices(&self, room: &Room) -> usize {
        let client = room.client();
        let mut n = 0;
        for (member, outcome) in self.members.iter().zip(self.outcomes.iter()) {
            if !matches!(outcome, RefreshOutcome::Failed | RefreshOutcome::TimedOut) { continue; }
            let known = read_user_devices(&client, member).await
                .map(|d| d.devices().count()).unwrap_or(0);
            if known == 0 { n += 1; }
        }
        n
    }
    fn labels(&self) -> String {
        let v: Vec<&str> = self.outcomes.iter().map(|o| o.label()).collect();
        format!("[{}]", v.join(","))
    }
}

/// Budget of the one forced second refresh done when the first pass left zero
/// known recipient devices (see `guard_recipient_devices`). Three times the
/// first budget: the stand answers /keys/query in 6 s and more under load
/// (which is why the 5 s first pass can miss it), so 15 s covers a slow answer
/// without making a send of an offline client wait for minutes. The total wait
/// of one send is therefore bounded by 5 s + 15 s.
pub const RECIPIENT_FORCED_REFRESH_BUDGET: Duration = Duration::from_secs(15);

/// Devices the crypto store holds for `user`; `Err(())` when reading failed.
async fn count_user_devices(client: &Client, user: &UserId) -> Result<usize, ()> {
    read_user_devices(&client, user).await.map(|d| d.devices().count()).map_err(|_| ())
}

/// THE ONE place that reads a user's devices from the crypto store (guard:
/// scripts/check_recipient_reads_gate.py). A read error is never silent: it is
/// counted in a WARN line here (counts only, no ids); callers that turn Err into
/// "no devices" do so knowing the WARN is already in the log.
pub(crate) async fn read_user_devices(
    client: &Client,
    user: &UserId,
) -> Result<matrix_sdk::encryption::identities::UserDevices, matrix_sdk::Error> {
    let r = client.encryption().get_user_devices(user).await;
    if r.is_err() {
        tracing::warn!("recipient_devices_read: read=err");
    }
    r
}

/// THE ONE place that lists a room's ACTIVE members from the state store (own
/// user included). A store error is logged WARN (read=err) and yields no
/// members; it is never swallowed silently.
pub(crate) async fn active_members(room: &Room) -> Vec<OwnedUserId> {
    match room.client().state_store().get_user_ids(room.room_id(), RoomMemberships::ACTIVE).await {
        Ok(v) => v,
        Err(_) => {
            tracing::warn!("recipient_members_read: read=err, counted as no members");
            Vec::new()
        }
    }
}

/// `recipient_refresh: member=<index> query=ok|err devices_before=<n|err>
/// devices_after=<n|err> read=ok|err`: counts only, no user or device id.
pub(crate) fn recipient_refresh_line(index: usize, query_ok: bool, before: Result<usize, ()>, after: Result<usize, ()>) -> String {
    let n = |r: Result<usize, ()>| r.map(|n| n.to_string()).unwrap_or_else(|_| "err".to_owned());
    format!("recipient_refresh: member={} query={} devices_before={} devices_after={} read={}",
        index, if query_ok { "ok" } else { "err" }, n(before), n(after),
        if before.is_ok() && after.is_ok() { "ok" } else { "err" })
}

// START_REFRESH_RECIPIENT_DEVICES_FN
/// purpose: (contract) the refresh pass below stamps and reads the last-query
///   times of the given account only (REQ-E2EE-029).
/// input: the account state, the room, which members are due, time budget.
/// output: the per-member outcome report.
/// sideEffects: /keys/query requests; writes this account's recipient_last_query.
// END_REFRESH_RECIPIENT_DEVICES_FN
pub(crate) async fn refresh_recipient_devices(state: &AccountState, room: &Room, due: Due, budget: Duration) -> RefreshReport {
    let started = std::time::Instant::now();
    if !room.encryption_state().is_encrypted() {
        return RefreshReport::default();
    }
    let client = room.client();
    let own_user_id = client.user_id().map(|u| u.to_owned());
    // Re-query each recipient whose last live query is older than
    // RECIPIENT_QUERY_TTL (or never happened). The stand never delivers
    // device_lists.changed (measured), so both a re-minted store under the
    // same device id and a brand-new device of a member are only learnable
    // by asking. Once a new device is known, the outbound session shares
    // the room key with it on the next send without rotation: the SDK
    // tracks the share state per device and shares to every device that is
    // NotShared (matrix-sdk-crypto group_sessions/mod.rs).
    let members: Vec<_> = active_members(room).await
        .into_iter()
        .filter(|m| own_user_id.as_deref() != Some(m.as_ref()))
        .collect();
    // Anything not reached before the budget ends stays TimedOut.
    let mut outcomes = vec![RefreshOutcome::TimedOut; members.len()];
    let refresh = async {
        let mut asked: Vec<(usize, Result<usize, ()>)> = Vec::new();
        for (i, member) in members.iter().enumerate() {
            let skip = match due {
                Due::All => false,
                Due::Stale => {
                    let last = state.recipient_last_query
                        .lock()
                        .ok()
                        .and_then(|m| m.get(member.as_str()).copied());
                    !recipient_query_due(last, std::time::Instant::now(), RECIPIENT_QUERY_TTL)
                        && client.device_list_current(member)
                }
                Due::NotAskedSince(since) => {
                    answered_since(state, &client, member, since)
                        && count_user_devices(&client, member).await.is_ok_and(|n| n > 0)
                }
            };
            if skip {
                outcomes[i] = RefreshOutcome::Fresh;
            } else {
                asked.push((i, count_user_devices(&client, member).await));
            }
        }
        let mut queries: FuturesUnordered<_> = asked
            .chunks(KEYS_QUERY_CHUNK)
            .map(|chunk| {
                let users: Vec<OwnedUserId> = chunk.iter().map(|(i, _)| members[*i].clone()).collect();
                let client = client.clone();
                // An answer is as old as its question.
                async move {
                    let asked_at = std::time::Instant::now();
                    (chunk, asked_at, client.encryption().query_device_lists(&users).await.is_ok())
                }
            })
            .collect();
        while let Some((chunk, asked_at, query_ok)) = queries.next().await {
            for &(i, devices_before) in chunk {
                // Best-effort: a failure must not block the send; stamp only
                // on success so a failed query is retried on the next send.
                if query_ok {
                    if let Ok(mut m) = state.recipient_last_query.lock() {
                        m.insert(members[i].to_string(), asked_at);
                    }
                    outcomes[i] = RefreshOutcome::Ok;
                } else {
                    outcomes[i] = RefreshOutcome::Failed;
                }
                // Counts only, the member is an index: what the store holds for
                // the member before and after the query, and whether reading it
                // worked (a failed read is NOT "no devices"). Whether the user
                // is tracked is not readable through the public API.
                let after = count_user_devices(&client, &members[i]).await;
                tracing::info!("{}", recipient_refresh_line(i, query_ok, devices_before, after));
            }
        }
    };
    // Never stall a send on these queries; on timeout proceed with what is known.
    let _ = tokio::time::timeout(budget, refresh).await;
    RefreshReport { members, outcomes, elapsed_ms: started.elapsed().as_millis() as u64 }
}

/// The send guard: refresh stale members, count recipient devices, and when
/// that count is zero although the refresh did not fully succeed (failed,
/// timed out or was skipped as fresh) do ONE forced refresh with
/// `RECIPIENT_FORCED_REFRESH_BUDGET` and count again. Only a zero after that
/// is `ZeroRecipients`, and then one warn line with counts only is logged.
pub(crate) async fn guard_recipient_devices(state: &AccountState, room: &Room) -> RecipientDeviceCheck {
    guard_recipient_devices_with(state, room, RECIPIENT_REFRESH_BUDGET, RECIPIENT_FORCED_REFRESH_BUDGET).await
}

pub(crate) async fn guard_recipient_devices_with(
    state: &AccountState,
    room: &Room,
    first_budget: Duration,
    forced_budget: Duration,
) -> RecipientDeviceCheck {
    let started = std::time::Instant::now();
    let first = refresh_recipient_devices(state, room, Due::Stale, first_budget).await;
    let mut check = check_recipient_devices(room).await;
    let mut forced: Option<RefreshReport> = None;
    let missing_after_first = first.unrefreshed_without_devices(room).await;
    if (check == RecipientDeviceCheck::ZeroRecipients && !first.all_ok()) || missing_after_first > 0 {
        let report = refresh_recipient_devices(state, room, Due::All, forced_budget).await;
        check = check_recipient_devices(room).await;
        forced = Some(report);
    }
    // Counts only: a member that still has no device cannot decrypt this
    // message. The send is not blocked (other members' devices are known).
    let still_missing = if missing_after_first == 0 { 0 } else {
        let mut n = 0;
        let client = room.client();
        for m in first.members.iter() {
            let known = read_user_devices(&client, m).await
                .map(|d| d.devices().count()).unwrap_or(0);
            if known == 0 { n += 1; }
        }
        n
    };
    if check != RecipientDeviceCheck::ZeroRecipients && still_missing > 0 {
        tracing::warn!("members_without_devices: count={} of={} forced_refresh={}", still_missing, first.members.len(),
            forced.as_ref().map(|r| r.labels()).unwrap_or_else(|| "none".to_string()));
    }
    if first.outcomes.iter().any(|o| matches!(o, RefreshOutcome::Failed | RefreshOutcome::TimedOut)) || missing_after_first > 0 {
        let counts: Vec<String> = recipient_device_counts(room).await.iter().map(|c| c.to_string()).collect();
        tracing::info!("recipient_refresh: first_refresh={} devices=[{}] unrefreshed_without_devices={} forced={}",
            first.labels(), counts.join(","), missing_after_first, forced.is_some());
    }
    if check == RecipientDeviceCheck::ZeroRecipients {
        let devices = recipient_device_counts(room).await;
        let counts: Vec<String> = devices.iter().map(|c| c.to_string()).collect();
        tracing::warn!(
            "zero_recipient_devices: members={} devices=[{}] first_refresh={} first_ms={} forced_refresh={} forced_ms={} elapsed_ms={}",
            devices.len(),
            counts.join(","),
            first.labels(),
            first.elapsed_ms,
            forced.as_ref().map(|r| r.labels()).unwrap_or_else(|| "none".to_string()),
            forced.as_ref().map(|r| r.elapsed_ms).unwrap_or(0),
            started.elapsed().as_millis() as u64,
        );
    }
    check
}

/// Known-device count of each ACTIVE member other than the sender (index
/// order only, no identifiers).
pub(crate) async fn recipient_device_counts(room: &Room) -> Vec<usize> {
    let client = room.client();
    let own_user_id = client.user_id().map(|u| u.to_owned());
    let members = active_members(room).await;
    let mut counts = Vec::new();
    for member in members {
        if own_user_id.as_deref() == Some(member.as_ref()) {
            continue;
        }
        counts.push(
            read_user_devices(&client, &member)
                .await
                .map(|d| d.devices().count())
                .unwrap_or(0),
        );
    }
    counts
}

/// REQ-E2EE-003 (room-key_withheld_no_olm defect): keep THIS device's
/// one-time-key pool refilled on homeservers that never volunteer the count.
///
/// Root cause this serves (measured, attempt trail in the hub task): the
/// machine refills its pool only when it learns the server-side count is low,
/// and its only intakes are the `/sync` `device_one_time_keys_count` field
/// and a `/keys/upload` response. This project's stand returns
/// `device_one_time_keys_count: {}` in `/sync` (measured 29.11) — and the
/// spec does not require the field there at all — so after ~50 `/keys/claim`
/// round-trips have drained the pool, the machine's stale-high
/// `uploaded_key_count` never learns anything changed, generation stops, no
/// upload is ever queued again, and every new Olm session attempt from other
/// devices lands as `m.room_key.withheld` / `m.no_olm` ("one-time keys
/// exhausted or absent"). All red E2EE runs since 23:20Z 28.11 are exactly
/// this state.
///
/// The heal, per the accepted design, is client-side and best-effort (never
/// blocks, never errors the caller):
///
/// 1. SPEC SOURCE: POST an empty-body `/keys/upload` — the spec REQUIRES the
///    server to answer it with the current `one_time_key_counts`, and the
///    empty body mutates nothing. A count that carries `signed_curve25519` is
///    handed to the machine through the vendored matrix-sdk-crypto
///    `OlmMachine::set_one_time_key_counts` (see that crate's
///    VENDOR-PATCH.md); if the count is below the machine's own batch size it
///    regenerates immediately, and the fresh keys go out through the ordinary
///    `outgoing_requests()` path.
/// 2. FALLBACK: a server that returns no `signed_curve25519` count there may
///    still expose one in a `/keys/query` response field the spec does not
///    define — same shape as the upload response's field. (Per the accepted
///    design note; the exact field a non-compliant homeserver uses still
///    needs one live check against that server — both plausible spellings are
///    read, see `otk_count_via_keys_query`.)
/// 3. LAST RESORT, measured: this project's OWN stand returns the
///    `one_time_key_counts` FIELD but always as an EMPTY map — in the upload
///    response AND in `/keys/query` (both measured 29.11 with a drained
///    device). No usable count exists anywhere on such a server, so feeding
///    `set_one_time_key_counts` is impossible; instead
///    `OlmMachine::stage_one_time_key_batch` (same vendor patch) stages ONE
///    batch of fresh keys without touching the machine's bookkeeping, so the
///    pool leaves the dead state and grows by at most one batch per call.
///    Throttled to one call per five minutes per device (per-process
///    state): a compliant server never hits this path at all once it
///    reports any real count, and a silent one sees bounded growth
///    (≤1 batch/5 min/device). The hour this replaced (measured 03.12) is
///    too slow for churn days: rerun-heavy cycles drained the claimable
///    stock to zero between two of them and every new Olm session attempt
///    landed as `m.room_key.withheld` / `m.no_olm` again.
///
/// WHERE CALLED: after every successful sync round (both FFI sync paths) and
/// after every `bc_console` sync round, which is "after login and before any
/// encrypted send" in practice: the send path itself never polls (zero added
/// send latency), because the sender's OWN pool is irrelevant to its own send
/// — what the send needs is the RECIPIENTS' pools, which their clients
/// refill on their own sync rounds. A staged/count-driven batch rides the
/// very sync round that follows (the function flushes the upload itself
/// only when a batch is actually pending, so the steady state costs exactly
/// one small POST per sync round and nothing else).
///
/// RED CHECK (offline test, this file): `otk_pool_refills_from_server_count`
/// asserts the dead state stays dead without this call and heals with it.
/// Without the vendor patch the call compiles but the machine has no intake
/// for an externally fetched count — to reproduce red, revert
/// `native/vendor/matrix-sdk-crypto-0.18.0/src/machine/mod.rs` to the
/// registry copy and early-return the body of this function (the test then
/// fails at its "upload observed" assertion; that two-step flip is the
/// documented red/green procedure).
pub async fn refill_own_one_time_keys(client: &Client) {
    // Scope the machine read-guard tightly: everything below awaits network
    // I/O, and nothing in this function needs the machine while a sync runs
    // (sync itself takes the machine through its own paths).
    let must_flush = {
        let guard = client.olm_machine().await;
        let Some(machine) = guard.as_ref() else {
            // Pre-first-sync: the machine (and its crypto store) does not
            // exist yet, so there is no pool to refill and nothing to feed.
            return;
        };

        // 1) Spec source. `Request::new()` is the all-empty upload: no
        //    device keys, no one-time keys, no fallback keys.
        let poll = match client
            .send(ruma::api::client::keys::upload_keys::v3::Request::new())
            .await
        {
            Ok(r) => r,
            Err(e) => {
                tracing::warn!("otk-refill: /keys/upload poll failed: {e}");
                return;
            }
        };
        let mut counts = poll.one_time_key_counts;
        if !counts.contains_key(&ruma::OneTimeKeyAlgorithm::SignedCurve25519) {
            // 2) Non-standard fallback: the same count via /keys/query.
            if let Some(queried) = otk_count_via_keys_query(client).await {
                counts = queried;
            }
        }
        if let Some(map) = counts
            .contains_key(&ruma::OneTimeKeyAlgorithm::SignedCurve25519)
            .then_some(counts)
        {
            // A count below the machine's batch size makes it regenerate
            // right away; the fresh keys then need to leave through an
            // ordinary sync round. This function flushes itself (see
            // `must_flush` below), because a one-shot `bc_console` process
            // may not get another round.
            feed_count_and_has_pending(machine, &map).await
        } else {
            // 3) Silent server (measured on this project's stand 29.11: the
            //    `one_time_key_counts` field is present but EMPTY in both
            //    the upload response and /keys/query). Stage one batch,
            //    bounded by the per-device throttle; anything else would
            //    falsify the machine's bookkeeping or grow the pool
            //    unboundedly. The staged batch must leave with this same
            //    call, so a flush is always required.
            if !otk_force_stage_allowed(machine) {
                return;
            }
            if let Err(e) = machine.stage_one_time_key_batch().await {
                tracing::warn!("otk-refill: staging a one-time-key batch failed: {e}");
                return;
            }
            true
        }
    };
    if must_flush {
        // Only the pending key upload has to leave. A `sync_once` here would
        // also consume a `/sync` response whose room events and to-device
        // room keys this function throws away, and the background loop's next
        // round would then get "the same sync response twice" (empty): a
        // message that arrived in that window never reached the app.
        let _ = client.send_outgoing_requests().await;
    }
}

/// Feed the machine a count fetched out-of-band and report whether a
/// one-time-key upload is now pending (i.e. the machine regenerated a batch
/// because the count is below its own batch size).
pub(crate) async fn feed_count_and_has_pending(
    machine: &matrix_sdk_crypto::OlmMachine,
    counts: &std::collections::BTreeMap<ruma::OneTimeKeyAlgorithm, ruma::UInt>,
) -> bool {
    if let Err(e) = machine.set_one_time_key_counts(counts).await {
        tracing::warn!("otk-refill: feeding the fetched count failed: {e}");
        return false;
    }
    machine
        .outgoing_requests()
        .await
        .map(|reqs| {
            reqs.iter().any(|r| matches!(
                r.request(),
                matrix_sdk_crypto::types::requests::AnyOutgoingRequest::KeysUpload(_)
            ))
        })
        .unwrap_or(false)
}

/// Raw fallback reader for a NON-STANDARD one-time-key count field in a
/// `/keys/query` response (the spec defines no such field). Reads the root
/// `one_time_key_counts` — or the `device_one_time_key_counts` spelling some
/// homeservers use, matching the `/sync` field name — and extracts the
/// `signed_curve25519` entry. Anything else (missing field, empty map, unparsable
/// number) is `None`: this server exposes no usable count, and the caller's
/// last resort takes over. Plain reqwest + session token rather than a typed
/// ruma request because a typed response would DROP the non-standard field
/// during deserialization.
pub(crate) async fn otk_count_via_keys_query(
    client: &Client,
) -> Option<std::collections::BTreeMap<ruma::OneTimeKeyAlgorithm, ruma::UInt>> {
    let token = client.access_token()?;
    let user = client.user_id()?;
    let url = client.homeserver().join("_matrix/client/v3/keys/query").ok()?;
    let http = crate::client_build::build_http(url.as_str(), || {
        reqwest::Client::builder().user_agent(USER_AGENT).redirect(reqwest::redirect::Policy::none())
    })
    .ok()?;
    let resp = http
        .post(url)
        .bearer_auth(token)
        .json(&serde_json::json!({
            "device_keys": { (user.to_string()): [] }
        }))
        .send()
        .await
        .ok()?;
    let val: serde_json::Value = resp.json().await.ok()?;
    let counts = val
        .get("one_time_key_counts")
        .or_else(|| val.get("device_one_time_key_counts"))?;
    let n = counts.get("signed_curve25519")?.as_u64()?;
    let mut out = std::collections::BTreeMap::new();
    out.insert(
        ruma::OneTimeKeyAlgorithm::SignedCurve25519,
        ruma::UInt::try_from(n).ok()?,
    );
    Some(out)
}

/// Per-device, per-process throttle for the silent-server last resort:
/// at most one staged batch per five minutes per device. In-process state
/// only — each one-shot `bc_console` process starts fresh, which is exactly
/// right: a console command MAY re-stage once (the pool heals within one
/// command), while a long-lived app loop cannot grow the server pool faster
/// than one batch per five minutes per device (still a hard bound: at most
/// twelve 50-key batches per hour per device, measured bound unchanged).
pub(crate) static OTK_FORCE_LAST: std::sync::LazyLock<
    std::sync::Mutex<std::collections::HashMap<String, std::time::Instant>>,
> = std::sync::LazyLock::new(|| std::sync::Mutex::new(std::collections::HashMap::new()));
pub(crate) const OTK_FORCE_MIN_INTERVAL: Duration = Duration::from_secs(300);

pub(crate) fn otk_force_stage_allowed(machine: &matrix_sdk_crypto::OlmMachine) -> bool {
    let key = format!("{}@{}", machine.user_id(), machine.device_id());
    let map = &*OTK_FORCE_LAST;
    let mut guard = map.lock().unwrap_or_else(|poisoned| poisoned.into_inner());
    match guard.get(&key) {
        Some(t) if t.elapsed() < OTK_FORCE_MIN_INTERVAL => false,
        _ => {
            guard.insert(key, std::time::Instant::now());
            true
        }
    }
}

/// REQ-E2EE-021/024: outcome of checking, immediately after
/// `ensure_recipient_devices_fresh` has refreshed any stale member's
/// device list, whether an encrypted room's OTHER active members (anyone but
/// the sender) have a single device to encrypt for.
///
/// This is the distinction the requirement is explicit about: a send that
/// reaches zero *recipients* is a failure (nobody else can ever read it —
/// exactly the silent-success bug REQ-E2EE-016 root-caused and REQ-E2EE-024
/// catalogued two live ways to reach), but a room where the sender is
/// genuinely the only active member (a private notes-to-self room, or a
/// freshly-created room nobody has been invited to yet) has zero OTHER
/// recipients by design and must never be reported as an error.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum RecipientDeviceCheck {
    /// Not an encrypted room — nothing to check, never a failure.
    NotEncrypted,
    /// No other ACTIVE (joined or invited) member besides the sender.
    /// Legitimate; never treated as an error.
    NoOtherMembers,
    /// At least one other active member has at least one known device —
    /// the send has somewhere real to go.
    HasRecipients,
    /// At least one other active member exists, but the TOTAL known-device
    /// count across all of them is zero: the message that follows would be
    /// encrypted for nobody but the sender's own other devices, decryptable
    /// by no one else in the room.
    ZeroRecipients,
}

/// User-facing-adjacent (surfaced via the FFI error contract, see
/// `send_text_message_checked`) marker string for the zero-recipients
/// failure. Kept as a single named constant so the Dart-side
/// `MessageQueuedException`-style narrowing this project favors (see
/// `sendMessage`'s own doc comment in rust_sdk_backend.dart) has one exact
/// string to match on, should a future pass want a distinct UI treatment
/// instead of the generic failed-send state this fix already gets for free
/// via `BCEventStatus.error` (chat_controller.dart's existing `catch (e)` in
/// `sendText` already marks any non-`MessageQueuedException` failure this
/// way — no new UI code needed for this to become visible).
pub(crate) const ZERO_RECIPIENT_DEVICES_ERROR: &str =
    "zero_recipient_devices: this message could not be shared with any other member's device in this room";

/// Counts, for every ACTIVE member of `room` other than its own client, how
/// many devices are known locally right now — meant to be called AFTER
/// `ensure_recipient_devices_fresh(room)` has already queried
/// every member whose device list was older than the freshness TTL, so a
/// zero total here reflects the server's real answer, not merely a sync
/// timing gap this same call could have closed.
pub(crate) async fn check_recipient_devices(room: &Room) -> RecipientDeviceCheck {
    if !room.encryption_state().is_encrypted() {
        return RecipientDeviceCheck::NotEncrypted;
    }
    let client = room.client();
    let own_user_id = client.user_id().map(|u| u.to_owned());
    let members = active_members(room).await;
    let mut saw_other_member = false;
    let mut total_devices: usize = 0;
    for member in members {
        if own_user_id.as_deref() == Some(member.as_ref()) {
            continue;
        }
        saw_other_member = true;
        total_devices += read_user_devices(&client, &member)
            .await
            .map(|d| d.devices().count())
            .unwrap_or(0);
    }
    if !saw_other_member {
        RecipientDeviceCheck::NoOtherMembers
    } else if total_devices == 0 {
        RecipientDeviceCheck::ZeroRecipients
    } else {
        RecipientDeviceCheck::HasRecipients
    }
}

/// REQ-E2EE-025 (send-side): parallel to `ZERO_RECIPIENT_DEVICES_ERROR`
/// above, for the narrower case that requirement is specifically about — a
/// device whose `device_keys` ARE published (so `check_recipient_devices`
/// correctly counts it as a known recipient and the `ZeroRecipients` guard
/// above never fires) but whose one-time keys are exhausted or absent, so
/// `Room::preshare_room_key`'s own `client.claim_one_time_keys` call (this
/// file's own doc comment on `ensure_recipient_devices_fresh` already traces
/// this call chain) comes back empty for it. matrix-sdk does not error the
/// send when this happens: the vendored matrix-sdk-crypto-0.18.0 crate's own
/// `session_manager/group_sessions/mod.rs` turns a device it could not
/// establish an Olm session for into `MaybeEncryptedRoomKey::MissingSession`,
/// which becomes an `m.room_key.withheld` to-device message carrying the
/// `m.no_olm` code instead of a failure — the outer send proceeds and
/// resolves as ordinary success once the real (undecipherable-by-that-
/// device) event lands. A device being KNOWN is not the same fact as a
/// device being CLAIMABLE; this is the check that tells the two apart.
pub(crate) const NO_OLM_WITHHELD_DEVICES_ERROR: &str =
    "room_key_withheld_no_olm: the room key could not actually be delivered to any known recipient device (one-time keys exhausted or absent)";

/// REQ-E2EE-025: every `(user, device)` pair `check_recipient_devices` would
/// count as a known recipient for `room` right now — i.e. every device of
/// every ACTIVE member other than the sender. Meant to be snapshotted
/// immediately before a send so its `was_withheld_code_sent` flags (see
/// `no_olm_withheld_flags`) can be diffed against the same list read again
/// immediately after — see `all_known_devices_newly_went_no_olm`'s own doc
/// comment for why a single post-send read alone is not enough.
pub(crate) async fn known_recipient_devices(room: &Room) -> Vec<(OwnedUserId, ruma::OwnedDeviceId)> {
    if !room.encryption_state().is_encrypted() {
        return Vec::new();
    }
    let client = room.client();
    let own_user_id = client.user_id().map(|u| u.to_owned());
    let members = active_members(room).await;
    let mut out = Vec::new();
    for member in members {
        if own_user_id.as_deref() == Some(member.as_ref()) {
            continue;
        }
        match read_user_devices(&client, &member).await {
            Ok(devices) => {
                for d in devices.devices() {
                    out.push((member.clone(), d.device_id().to_owned()));
                }
            }
            Err(_) => {} // WARN already logged by read_user_devices
        }
    }
    out
}

// START_ROOM_KEY_SHARE_LINE_FN
/// purpose: format the count-only diagnostic line for one encrypted send.
/// input: devices known before the send; per other active member
///   (session and not withheld, withheld no_olm, neither) counts.
/// output: `room_key_share: devices_pre=<n> members=<n> post=[S<a>/W<b>/N<c>,...]`.
/// sideEffects: none; never carries user, device or room ids or keys.
// END_ROOM_KEY_SHARE_LINE_FN
pub(crate) fn room_key_share_line(pre_devices: usize, per_member: &[(usize, usize, usize)]) -> String {
    let post: Vec<String> = per_member.iter().map(|(s, w, n)| format!("S{s}/W{w}/N{n}")).collect();
    format!("room_key_share: devices_pre={} members={} post=[{}]", pre_devices, per_member.len(), post.join(","))
}

// START_ROOM_KEY_SHARE_COUNTS_FN
/// purpose: after a send, count per other active member how many devices got
///   an Olm session (S), were withheld no_olm (W) or neither (N).
/// input: the room.
/// output: one (S, W, N) tuple per other active member, in read order.
/// sideEffects: reads the local device and session stores only.
// END_ROOM_KEY_SHARE_COUNTS_FN
pub(crate) async fn room_key_share_counts(room: &Room) -> Vec<(usize, usize, usize)> {
    let client = room.client();
    let own_user_id = client.user_id().map(|u| u.to_owned());
    let members = active_members(room).await;
    let mut out = Vec::new();
    for member in members {
        if own_user_id.as_deref() == Some(member.as_ref()) {
            continue;
        }
        let (mut s, mut w, mut n) = (0usize, 0usize, 0usize);
        if let Ok(devices) = read_user_devices(&client, &member).await {
            for d in devices.devices() {
                let withheld = d.was_withheld_code_sent();
                let session = olm_session_exists(room, &member, &d.device_id().to_owned()).await;
                if withheld {
                    w += 1;
                } else if session {
                    s += 1;
                } else {
                    n += 1;
                }
            }
        }
        out.push((s, w, n));
    }
    out
}

/// REQ-E2EE-025: reads, for each `(user, device)` pair in `devices`, whether
/// matrix-sdk-crypto's own `Device::was_withheld_code_sent` (identities/
/// device.rs in the vendored matrix-sdk-crypto-0.18.0 crate — "Returns true
/// if the `m.no_olm` withheld code was already sent to this device") is
/// currently true. This is the one genuinely PUBLIC (non-`_for_testing`)
/// matrix-sdk-crypto API that reveals a device was excluded from a room-key
/// share for lack of a claimable one-time key: `is_withheld_to` in the
/// vendored crate's `session_manager/group_sessions/mod.rs` gates
/// specifically on this flag for the `NoOlm` withheld code and nothing
/// else, so it can't be confused with an unrelated withheld reason (e.g. a
/// locally blacklisted device — a deliberate exclusion, not this
/// requirement's silent-failure case). A device this can't re-read (e.g. it
/// vanished from the local store between calls) reads as `false` — the safe
/// direction, since this function's only caller uses `true` to WITHHOLD an
/// ordinary-success report, never the reverse.
pub(crate) async fn no_olm_withheld_flags(room: &Room, devices: &[(OwnedUserId, ruma::OwnedDeviceId)]) -> Vec<bool> {
    let client = room.client();
    let mut out = Vec::with_capacity(devices.len());
    for (user, device_id) in devices {
        let withheld = read_user_devices(&client, user)
            .await
            .ok()
            .and_then(|ud| ud.get(device_id))
            .map(|d| d.was_withheld_code_sent())
            .unwrap_or(false);
        out.push(withheld);
    }
    out
}

/// REQ-E2EE-025: true only when EVERY device in the snapshot went from "no
/// `m.no_olm` code sent yet" to "one has now been sent" as a direct,
/// unambiguous effect of the send that just happened — i.e. the room key
/// this send depended on reached literally nobody, despite
/// `check_recipient_devices` (correctly, by its own definition) having
/// counted every one of them as a known recipient beforehand.
///
/// Deliberately conservative in two ways, both chosen to keep this
/// false-positive-free rather than complete — an incomplete-but-correct
/// check is what this requirement asks for when the complete alternative
/// needs matrix-sdk internals this crate cannot reach without vendoring the
/// crate (see this requirement's own audit gap text):
///   - `pre` empty (nothing to check, e.g. `NoOtherMembers`) => false, never
///     blocks a send with no other members.
///   - ANY device whose flag was ALREADY true BEFORE this send (a stale
///     no_olm from some earlier message) makes the whole check `false` for
///     THIS send: `was_withheld_code_sent` is a sticky latch that is never
///     cleared even once a later claim succeeds (confirmed by reading the
///     whole vendored crate for a reset call on it — there is none), so a
///     post-send read alone cannot tell "still failing" apart from "fixed
///     itself, but the flag never got cleared". Treating a stale flag as
///     proof of THIS send's failure would itself be exactly the kind of
///     false positive this project treats as seriously as a false negative
///     — so this deliberately under-detects rather than risk that.
pub(crate) fn all_known_devices_newly_went_no_olm(pre: &[bool], post: &[bool]) -> bool {
    !pre.is_empty()
        && pre.len() == post.len()
        && pre.iter().zip(post.iter()).all(|(was_withheld, is_withheld)| !was_withheld && *is_withheld)
}

/// REQ-E2EE-026: the live, non-stale answer to "can a room key currently reach
/// `(user, device_id)`" — does an Olm session for that device's Curve25519
/// sender key currently exist in the crypto store?
///
/// This is the discriminator REQ-E2EE-025's sticky-latch diff cannot be: the
/// latch (`Device::was_withheld_code_sent`, read by `no_olm_withheld_flags`)
/// never resets, so a device that recovered (its one-time keys replenished and
/// a session since established) still reads `true`, and a device that is
/// STILL unreachable also reads `true` — the diff deliberately treats that as
/// ambiguous rather than risk a false positive. Session existence separates
/// the two cases without any staleness: a session exists if and only if a room
/// key can actually be encrypted to this device right now.
///
/// Reached through the vendored matrix-sdk(-crypto) 0.18.0 crates' two-word
/// pub patch (see native/vendor/*/VENDOR-PATCH.md): `Encryption::olm_machine`
/// (matrix-sdk) and `Store::get_sessions` (matrix-sdk-crypto) are `pub` for
/// exactly this read. `get_sessions` is a pure store read — no network, no
/// side effects, no one-time-key consumption.
///
/// Reads `false` (the safe direction, same convention as
/// `no_olm_withheld_flags`) whenever the fact cannot be established: the
/// device vanished from the local store, publishes no Curve25519 key, the
/// OlmMachine is absent, or the store read itself fails. Callers use `false`
/// only to WITHHOLD an ordinary-success report, never the reverse.
pub(crate) async fn olm_session_exists(
    room: &Room,
    user: &OwnedUserId,
    device_id: &ruma::OwnedDeviceId,
) -> bool {
    let client = room.client();
    let Some(device) = read_user_devices(&client, user)
        .await
        .ok()
        .and_then(|ud| ud.get(device_id))
    else {
        return false;
    };
    let Some(sender_key) = device.curve25519_key() else {
        return false;
    };
    let olm_guard = client.olm_machine().await;
    let Some(olm) = olm_guard.as_ref() else {
        return false;
    };
    match olm.store().get_sessions(&sender_key.to_base64()).await {
        Ok(Some(sessions)) => !sessions.lock().await.is_empty(),
        _ => false,
    }
}

/// REQ-E2EE-026: the send-time decision, split out as a pure function of the
/// per-device values so it can be falsified without a homeserver — the same
/// reason `all_known_devices_newly_went_no_olm` is a pure function. The three
/// slices are parallel over the SAME `known_recipient_devices` snapshot
/// (`users` = the owner of each device, `withheld` = the pre-send `m.no_olm`
/// latch read by `no_olm_withheld_flags`, `has_session` = `olm_session_exists`),
/// which is what makes an index-wise pairing sound.
///
/// The rule is per recipient MEMBER, not per device. `true` = withhold the
/// ordinary-success report for this send: some member has NO device holding an
/// Olm session after the send AND at least one of that member's devices
/// carries the sticky no-olm latch, so this send's room key demonstrably
/// reached none of that member's devices. A member with at least one device
/// holding a session is delivered, whatever its other devices look like: an
/// old abandoned device with exhausted one-time keys stays latched and
/// sessionless forever, and judging per device would fail every send to a
/// member whose live device decrypts fine. The latch scopes the check to
/// members that have already withheld a key at least once; without it, a
/// member that simply has no session yet (a brand-new device whose first room
/// key has not been claimed, or one this client has never spoken to) would be
/// reported as a failure, a false positive on an ordinary successful send.
///
/// Deliberately `false` (ordinary success) in every ambiguous case, matching
/// `all_known_devices_newly_went_no_olm`'s direction:
///   - empty input (nothing to check) => false;
///   - length mismatch (the slices cannot be trusted to pair up) => false;
///   - a member whose latched device DOES have a session, or who has another
///     device with a session => false.
pub(crate) fn member_without_olm_delivery<K: Eq + std::hash::Hash>(
    users: &[K],
    withheld: &[bool],
    has_session: &[bool],
) -> bool {
    if users.is_empty() || users.len() != withheld.len() || withheld.len() != has_session.len() {
        return false;
    }
    // per member: (any device latched, any device holds a session)
    let mut members: std::collections::HashMap<&K, (bool, bool)> = std::collections::HashMap::new();
    for ((user, w), s) in users.iter().zip(withheld).zip(has_session) {
        let e = members.entry(user).or_insert((false, false));
        e.0 |= *w;
        e.1 |= *s;
    }
    members.values().any(|(latched, session)| *latched && !*session)
}

/// The per-device-only form: every device is its own member. Kept so the
/// REQ-E2EE-026 device-level unit tests keep exercising the one rule above.
#[cfg(test)]
pub(crate) fn withheld_device_without_olm_session(withheld: &[bool], has_session: &[bool]) -> bool {
    let users: Vec<usize> = (0..withheld.len()).collect();
    member_without_olm_delivery(&users, withheld, has_session)
}

/// Known devices and their `m.no_olm` flags, read before a send is queued, so
/// the same read after the send can be diffed (REQ-E2EE-025/026).
pub(crate) struct PreSendSnapshot {
    pub(crate) known_devices: Vec<(OwnedUserId, ruma::OwnedDeviceId)>,
    pub(crate) pre_send_withheld: Vec<bool>,
}

/// Pre-send half of the e2ee send guard, shared by every path that queues an
/// event into a room (media send): REQ-E2EE-016/021/024 recipient-device
/// guard (`ZeroRecipients` is an error, nothing queued), then the REQ-E2EE-025
/// snapshot. Same error string as the text send.
pub(crate) async fn pre_send_guard(state: &AccountState, room: &Room) -> Result<PreSendSnapshot, String> {
    if guard_recipient_devices(state, room).await == RecipientDeviceCheck::ZeroRecipients {
        return Err(ZERO_RECIPIENT_DEVICES_ERROR.to_string());
    }
    let known_devices = known_recipient_devices(room).await;
    let pre_send_withheld = no_olm_withheld_flags(room, &known_devices).await;
    Ok(PreSendSnapshot { known_devices, pre_send_withheld })
}

/// Post-send half, run once the event is confirmed sent: REQ-E2EE-025 no_olm
/// diff and REQ-E2EE-026 live Olm-session check. Same error string as the text send.
pub(crate) async fn post_send_check(room: &Room, snap: &PreSendSnapshot) -> Result<(), String> {
    let post_send_withheld = no_olm_withheld_flags(room, &snap.known_devices).await;
    if all_known_devices_newly_went_no_olm(&snap.pre_send_withheld, &post_send_withheld) {
        return Err(NO_OLM_WITHHELD_DEVICES_ERROR.to_string());
    }
    if member_missing_delivery_after_send(room).await {
        return Err(NO_OLM_WITHHELD_DEVICES_ERROR.to_string());
    }
    Ok(())
}

/// REQ-E2EE-026, read after the send: per other active member, over the
/// member's devices as known NOW. The send itself queries the members' device
/// keys, so a live device the pre-send snapshot never saw (a member that
/// logged in again since this store last asked) is in this list and its new
/// Olm session counts; reading the pre-send list instead judged such a member
/// by its abandoned, latched devices alone and refused a send that every
/// member decrypted. On a refusal one count-only room_key_share line is
/// logged at WARN (no user, device or room ids).
pub(crate) async fn member_missing_delivery_after_send(room: &Room) -> bool {
    let devices = known_recipient_devices(room).await;
    let withheld = no_olm_withheld_flags(room, &devices).await;
    let mut sessions = Vec::with_capacity(devices.len());
    for (user, device_id) in devices.iter() {
        sessions.push(olm_session_exists(room, user, device_id).await);
    }
    let users: Vec<&OwnedUserId> = devices.iter().map(|(u, _)| u).collect();
    let missing = member_without_olm_delivery(&users, &withheld, &sessions);
    if missing {
        tracing::warn!("{}", room_key_share_line(devices.len(), &room_key_share_counts(room).await));
    }
    missing
}

/// What one room's queue resume found and did, for the single info line.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct QueueResumeNote {
    /// Requests in the room's send queue (media uploads and events).
    pub(crate) requests: usize,
    /// Dependent requests (a media event waiting for its upload, reactions, edits, redactions).
    pub(crate) dependent: usize,
    pub(crate) key_discarded: bool,
    /// The refresh outcomes, as in the send guard's line (`[ok]`, `[failed]`, `none`).
    pub(crate) refresh: String,
}

impl QueueResumeNote {
    /// Counts only: no room, user or device identifier.
    pub(crate) fn line(&self) -> String {
        format!("queue_resume: requests={} dependent={} key_discarded={} refresh={}",
            self.requests, self.dependent, self.key_discarded, self.refresh)
    }
}

// START_REFRESH_BEFORE_QUEUE_RESUME_FN
/// purpose: (contract) re-asks the server for the devices of the other members
///   of every encrypted room (or only of `only_rooms`, when given) that holds an unsent
///   send-queue request or a dependent one (a media event waiting behind its
///   upload), before the queue is allowed to encrypt and send it.
///   Writes this account's recipient_last_query only (REQ-E2EE-029).
/// input: the account state, the client, an optional single room.
/// output: the rooms that stay HELD: holding unsent requests but whose recipients
///   are not verified (a refresh that did not succeed, or a member with no known
///   device, or the budget ended first). Bounded by `budget`. The caller retries
///   them inside its budget and wakes the queue after it regardless.
///   Each such room's outbound session is discarded first, so the queued
///   request is encrypted with a session shared with the current devices.
/// sideEffects: /keys/query requests; discards outbound room sessions; one
///   info line `queue_resume: requests= dependent= key_discarded= refresh=` per room.
// END_REFRESH_BEFORE_QUEUE_RESUME_FN
///
/// Why: the device refresh of the send guard runs when a send is QUEUED. With
/// the network down it fails (outcome `Failed`, nothing stamped) and the send
/// goes ahead on the devices already known. The queue then encrypts and sends
/// after the network is back, and nothing asks again: a device B logged in
/// meanwhile (or any device the stale list lacks) never receives the room key
/// of the session that encrypted the message and reads it as "Can't find the
/// room key to decrypt the event" (see `tests_offline_queue_key_share.rs`).
/// The class is every request the send queue sends after a failure: text,
/// reaction, edit, reply, redaction, state event, and the media upload and its
/// event, because they all sit in the same persisted queue and are encrypted
/// when the queue sends them, not when they were queued.
///
/// `only_stopped`: skip rooms whose queue is running (not stopped by an
/// error); used by the callers that merely make sure the queue is enabled.
async fn refresh_rooms_before_queue_resume(state: &AccountState, client: &Client, only_rooms: &[ruma::OwnedRoomId], only_stopped: bool, since: std::time::Instant, budget: Duration) -> ResumeRooms {
    // Rooms that hold requests the queue would encrypt. Every one of them is
    // found and its queue stopped BEFORE the first device query, so a room the
    // budget never reaches is not mistaken for one that needs no refresh.
    let mut candidates: Vec<(Room, usize, Option<usize>)> = Vec::new();
    for room in client.joined_rooms() {
        if !only_rooms.is_empty() && !only_rooms.iter().any(|r| r == room.room_id()) { continue; }
        if !room.encryption_state().is_encrypted() { continue; }
        // Queued requests AND dependent ones: after the media upload
        // request is sent, its event is a dependent request until the
        // queue turns it into a request of its own.
        let store = client.state_store();
        let requests = store.load_send_queue_requests(room.room_id()).await.map(|r| r.len()).unwrap_or(0);
        let mut dependent = None;
        if requests == 0 {
            let d = store.load_dependent_queued_requests(room.room_id()).await.map(|r| r.len()).unwrap_or(0);
            if d == 0 { continue; }
            dependent = Some(d);
        }
        if only_stopped && room.send_queue().is_enabled() { continue; }
        // Stopped until the recipients are known: nothing is encrypted
        // between the discard below and the answer of the device query.
        // The lint is about waking a queue; this one stops it.
        #[allow(clippy::disallowed_methods)]
        room.send_queue().set_enabled(false);
        candidates.push((room, requests, dependent));
    }
    let ready: std::sync::Mutex<Vec<ruma::OwnedRoomId>> = Default::default();
    // All rooms at once: a member of one room whose list never arrives must
    // not use up the budget of the others.
    let ready_ref = &ready;
    let work: FuturesUnordered<_> = candidates.iter().map(|(room, requests, dependent)| {
        let (requests, dependent) = (*requests, *dependent);
        async move {
            let store = client.state_store();
            // The outbound session the request would ride on was "shared"
            // before the outage, but a to-device message that went out around
            // it may never have reached the recipients, and the SDK never
            // shares a session twice: the request would be sent on it as is
            // and no recipient could read it. Discarding it (local, no
            // network) makes the queue's send create a fresh session and
            // share it with the devices known NOW. The room's queue is
            // stopped, so nothing encrypts in between.
            let key_discarded = match room.discard_room_key().await {
                Ok(()) => true,
                Err(e) => {
                    tracing::warn!("queue_resume: discard_room_key failed: {e}");
                    false
                }
            };
            // A query that "succeeded" a moment before the outage is unable to
            // know a device that appeared during it, so only an answer since
            // the outage counts. The query gets the whole budget of the pass:
            // a server may hold it for 10 s waiting for a dead federation peer.
            let report = refresh_recipient_devices(state, room, Due::NotAskedSince(since), budget).await;
            let dependent = match dependent {
                Some(d) => d,
                None => store.load_dependent_queued_requests(room.room_id()).await.map(|r| r.len()).unwrap_or(0),
            };
            let note = QueueResumeNote { requests, dependent, key_discarded, refresh: report.labels() };
            tracing::info!("{}", note.line());
            // The recipients the key will be shared with, read from the same
            // store the share reads: a room is READY only when every other
            // member's refresh was answered and every one of them has at least
            // one known device. An answer that listed no device for a member
            // ("ok" but empty) would make the SDK mark the new session shared
            // with nobody, and the queued events would go out under a key no
            // recipient holds.
            let devices = known_recipient_devices(room).await;
            tracing::info!("{}", room_key_share_line(devices.len(), &room_key_share_counts(room).await));
            let mut every_member_has_a_device = true;
            for member in report.members.iter() {
                if !devices.iter().any(|(u, _)| u == member) { every_member_has_a_device = false; }
            }
            if every_member_has_a_device && room_answered_since(state, room, since).await {
                ready_ref.lock().unwrap().push(room.room_id().to_owned());
            }
        }
    }).collect();
    if tokio::time::timeout(budget, work.collect::<Vec<()>>()).await.is_err() {
        tracing::info!("queue_resume: refresh budget ended");
    }
    // Read from the answers themselves, not from how far the pass got: the
    // budget may cut a pass that only asks again members who have no device,
    // and such a room is answered all the same.
    let mut unanswered = Vec::new();
    for (room, ..) in &candidates {
        if !room_answered_since(state, room, since).await { unanswered.push(room.room_id().to_owned()); }
    }
    let ready = ready.into_inner().unwrap_or_default();
    let processed: Vec<ruma::OwnedRoomId> = candidates.iter().map(|(r, _, _)| r.room_id().to_owned()).collect();
    ResumeRooms {
        held: processed.iter().filter(|r| !ready.contains(r)).cloned().collect(),
        unanswered,
        processed,
    }
}

/// What one pass over the rooms with unsent requests found.
struct ResumeRooms {
    /// Not ready: the device query unanswered, or a member with no device.
    held: Vec<ruma::OwnedRoomId>,
    /// Of these, the rooms whose device query was not answered for every member.
    unanswered: Vec<ruma::OwnedRoomId>,
    processed: Vec<ruma::OwnedRoomId>,
}

/// Longest the device refresh of one queue resume may delay the re-enabling
/// of the queue (all rooms together).
pub const QUEUE_RESUME_REFRESH_BUDGET: Duration = Duration::from_secs(12);

/// Pause before a room whose recipients were not verified is asked again,
/// inside the same `QUEUE_RESUME_REFRESH_BUDGET`.
pub const QUEUE_RESUME_RETRY_PAUSE: Duration = Duration::from_secs(2);

/// Longest a room stays stopped for an unanswered device list while the
/// server answers `/sync`. A server answers `/keys/query` within about 10 s
/// even with a dead federation peer, so 60 s holds several whole attempts
/// (`QUEUE_RESUME_REFRESH_BUDGET` each); past that the answer is not coming,
/// and a message never sent is worse than one a brand-new device cannot read.
/// The wake happens at the first resume past the limit, so up to one sync
/// round later.
pub const QUEUE_RESUME_HOLD_LIMIT: Duration = Duration::from_secs(60);

/// The recovery from one outage, over as many resumes as it takes.
#[derive(Debug, Clone, Copy)]
pub(crate) struct ResumeEpisode {
    /// Only device lists answered since this moment are trusted.
    since: std::time::Instant,
    /// Start of the `QUEUE_RESUME_HOLD_LIMIT` count: the first sync round the
    /// server answered. A further outage does not restart it, so a flapping
    /// network cannot hold a message for ever; a resume asked for by a send
    /// while offline does not start it.
    held_from: Option<std::time::Instant>,
}

impl ResumeEpisode {
    /// The episode this resume belongs to.
    fn enter(state: &AccountState, after_outage: bool) -> Self {
        let now = std::time::Instant::now();
        let new = ResumeEpisode { since: now, held_from: None };
        let Ok(mut slot) = state.queue_resume_episode.lock() else { return new };
        let episode = slot.get_or_insert(new);
        if after_outage { episode.since = now; }
        *episode
    }
    /// The server answered a sync round: the hold limit counts from here.
    fn network_answers(state: &AccountState) {
        let now = std::time::Instant::now();
        if let Ok(mut slot) = state.queue_resume_episode.lock() {
            slot.get_or_insert(ResumeEpisode { since: now, held_from: None })
                .held_from.get_or_insert(now);
        }
    }
    /// How long rooms have been held with the server answering.
    fn held_for(state: &AccountState) -> Duration {
        state.queue_resume_episode.lock().ok()
            .and_then(|slot| slot.and_then(|e| e.held_from))
            .map(|t| t.elapsed())
            .unwrap_or_default()
    }
    /// No room is held any more.
    fn end(state: &AccountState) {
        if let Ok(mut slot) = state.queue_resume_episode.lock() { *slot = None; }
    }
}

// START_ENABLE_SEND_QUEUE_FN
/// purpose: (contract) THE ONE place in the core that enables the send queue
///   (clippy.toml forbids `SendQueue::set_enabled` and `RoomSendQueue::set_enabled`
///   everywhere else). Before the queue is woken, rooms whose queue is stopped
///   (or, with `after_outage`, every room with unsent requests) and that still
///   hold requests (queued or dependent) get their room key discarded and the
///   recipients' devices re-asked, so a device that appeared meanwhile is in the
///   session the queue encrypts with (the SDK never shares a session twice).
///   A queue that runs is not touched unless `after_outage`.
///   A room with such requests whose recipients are not verified (a member's
///   device list not answered, or listing no device) is asked again every
///   `QUEUE_RESUME_RETRY_PAUSE` inside the one `QUEUE_RESUME_REFRESH_BUDGET`;
///   the budget is never extended. When it ends, a room whose query was
///   answered (a member simply has no device) is woken. A room whose query was
///   NOT answered stays stopped: a key used before the answer never reaches a
///   device the answer names. The next resume (every successful sync round,
///   every new send) asks the members not yet answered since the outage; the
///   other rooms are woken one by one. `QUEUE_RESUME_HOLD_LIMIT` after the
///   first sync round the server answered such a room is woken regardless and
///   sends to the devices already known.
/// input: the account state, the client, whether the network was just down.
/// output: none.
/// sideEffects: /keys/query requests; discards outbound room sessions; wakes
///   the send queue (and, through the SDK, every room with unsent requests).
// END_ENABLE_SEND_QUEUE_FN
#[allow(clippy::disallowed_methods)]
pub async fn enable_send_queue(state: &AccountState, client: &Client, after_outage: bool) {
    // The held rooms are asked again every QUEUE_RESUME_RETRY_PAUSE while the
    // one budget of the resume lasts; the budget is not extended.
    let deadline = std::time::Instant::now() + QUEUE_RESUME_REFRESH_BUDGET;
    let episode = ResumeEpisode::enter(state, after_outage);
    let ResumeRooms { mut held, mut unanswered, mut processed } =
        refresh_rooms_before_queue_resume(state, client, &[], !after_outage, episode.since, QUEUE_RESUME_REFRESH_BUDGET).await;
    while !held.is_empty() {
        let left = deadline.saturating_duration_since(std::time::Instant::now());
        if left <= QUEUE_RESUME_RETRY_PAUSE { break; }
        tokio::time::sleep(QUEUE_RESUME_RETRY_PAUSE).await;
        let left = deadline.saturating_duration_since(std::time::Instant::now());
        // the held rooms are stopped by now, whatever the outage flag says
        let again = refresh_rooms_before_queue_resume(state, client, &held, true, episode.since, left).await;
        held = again.held;
        unanswered = again.unanswered;
        processed.extend(again.processed);
    }
    // Counts only, no id.
    if held.len() > unanswered.len() {
        tracing::info!("queue_resume: held rooms={} woke after budget", held.len() - unanswered.len());
    }
    let held_for = ResumeEpisode::held_for(state);
    if !unanswered.is_empty() && held_for >= QUEUE_RESUME_HOLD_LIMIT {
        tracing::warn!("queue_resume: rooms={} woken after {} s, device list unanswered",
            unanswered.len(), held_for.as_secs());
        for room_id in &unanswered { client.allow_unanswered_device_lists(room_id); }
        unanswered.clear();
    }
    if unanswered.is_empty() {
        ResumeEpisode::end(state);
        client.send_queue().set_enabled(true).await;
        crate::outbox::open_queues_with_dependents(client).await;
    } else {
        // The global enable would wake the unanswered rooms too.
        tracing::info!("queue_resume: rooms={} stay stopped, device list unanswered", unanswered.len());
        let mut wake = client.state_store().load_rooms_with_unsent_requests().await.unwrap_or_default();
        wake.extend(processed.iter().cloned());
        wake.extend(crate::outbox::rooms_with_dependents(client).await);
        wake.sort();
        wake.dedup();
        for room_id in wake.iter().filter(|r| !unanswered.contains(r)) {
            if let Some(room) = client.get_room(room_id) { room.send_queue().set_enabled(true); }
        }
        processed.retain(|r| !unanswered.contains(r));
    }
    // Recoverable re-drive after a plain resume (mechanism A): на plain-resume (after_outage=false) refresh дошёл только до
    // самоотключённых recoverable-комнат (only_stopped=true); после global wake передёргиваем их
    // pending/dependent отправки тем же re-drive, что ручной retry. Outage-resume и running-очередь
    // сюда не попадают; unrecoverable/403/token wedges helper пропускает по send_error=Some.
    if !after_outage && !processed.is_empty() {
        crate::outbox::re_drive_recoverable_echoes(client, &processed).await;
    }
}

/// Set while a background queue resume (device refresh, then the enable) runs,
/// so the plain per-round enable of the sync loop cannot wake the queue before
/// the refresh has finished. Cleared when the resume ends, however it ends.
#[derive(Clone, Default)]
pub(crate) struct QueueResumeGate(std::sync::Arc<std::sync::atomic::AtomicBool>);

struct QueueResumeGateReset(QueueResumeGate);
impl Drop for QueueResumeGateReset {
    fn drop(&mut self) { (self.0).0.store(false, std::sync::atomic::Ordering::SeqCst); }
}

// START_RESUME_SEND_QUEUE_OFF_LOOP_FN
/// purpose: (contract) what the sync loop does on a successful round for the
///   send queue, without holding the round: it runs `enable_send_queue` as a
///   background task (device refresh of the rooms with unsent requests, then
///   the one enable). The first round after an outage (`*after_outage`,
///   cleared here) refreshes every room with unsent requests; a plain round
///   only the rooms whose queue was stopped. While that task runs no second
///   one starts, so one enable is in flight at a time, after the refresh or
///   when its budget ends.
/// input: the account state, the client, whether the network was just down
///   (taken), the gate shared by the rounds of one loop.
/// output: none.
/// sideEffects: spawns one task per round (none while one runs); /keys/query requests; wakes the queue.
// END_RESUME_SEND_QUEUE_OFF_LOOP_FN
pub(crate) async fn resume_send_queue_off_loop(
    state: &std::sync::Arc<AccountState>,
    client: &Client,
    after_outage: &mut bool,
    gate: &QueueResumeGate,
) {
    use std::sync::atomic::Ordering;
    if gate.0.load(Ordering::SeqCst) { return; }
    let outage = std::mem::replace(after_outage, false);
    gate.0.store(true, Ordering::SeqCst);
    let (state, client, reset) = (state.clone(), client.clone(), QueueResumeGateReset(gate.clone()));
    // The caller is a sync round the server answered.
    ResumeEpisode::network_answers(&state);
    tokio::spawn(async move {
        let _reset = reset;
        enable_send_queue(&state, &client, outage).await;
    });
}
