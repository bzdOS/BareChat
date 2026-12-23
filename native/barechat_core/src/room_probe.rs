// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_ROOM_PROBE_CACHE
/// purpose: Per-room facts that /sync does not always carry (the space marker
/// state, the encryption state of a room without an `m.room.encryption`
/// event) are asked from the server AT MOST ONCE per room per process, in the
/// background, with at most [`ROOM_PROBE_CONCURRENCY`] requests in flight.
/// A 404 is cached as "absent". Rendering a room list never waits for them.
// END_ROOM_PROBE_CACHE

/// purpose: Maximum number of per-room probe tasks running at once.
pub(crate) const ROOM_PROBE_CONCURRENCY: usize = 8;

/// purpose: What a finished per-room probe learned (marker present, and the
/// encryption flag when the server answered).
#[derive(Clone, Copy, Debug, Default)]
pub(crate) struct RoomProbe {
    pub(crate) space_marker: bool,
    pub(crate) encrypted: Option<bool>,
}

// The probe cache and the in-flight set are per account (REQ-AUTH-034): see
// `AccountState`. Only the concurrency cap below is process-wide.
pub(crate) static ROOM_PROBE_PERMITS: tokio::sync::Semaphore =
    tokio::sync::Semaphore::const_new(ROOM_PROBE_CONCURRENCY);

/// purpose: Startup progress the UI only draws: login, first sync, room
/// probes. The stage is derived from the counters so it cannot disagree.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) enum StartupSyncState { #[default] Idle, Syncing, Error, SessionEnded }

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct StartupProgress {
    pub(crate) login_started: bool,
    pub(crate) first_sync_done: bool,
    pub(crate) rooms_total: u32,
    pub(crate) rooms_done: u32,
    pub(crate) sync: StartupSyncState,
    pub(crate) sync_error: String,
}

impl StartupProgress {
    pub(crate) fn begin_login(&mut self) { *self = StartupProgress { login_started: true, ..Default::default() }; }
    pub(crate) fn first_sync_done(&mut self) { if self.login_started { self.first_sync_done = true; } }
    pub(crate) fn probe_scheduled(&mut self) { self.rooms_total += 1; }
    pub(crate) fn probe_finished(&mut self) { self.rooms_done = (self.rooms_done + 1).min(self.rooms_total); }
    pub(crate) fn stage(&self) -> &'static str {
        if !self.login_started { "login" }
        else if !self.first_sync_done { "first_sync" }
        else if self.rooms_done < self.rooms_total { "probing" }
        else { "ready" }
    }
    /// A sync round is in flight. A session the server ended stays ended.
    pub(crate) fn sync_round_started(&mut self) {
        if self.sync != StartupSyncState::SessionEnded { self.sync = StartupSyncState::Syncing; }
    }
    pub(crate) fn sync_round_ok(&mut self) {
        if self.sync != StartupSyncState::SessionEnded { self.sync = StartupSyncState::Idle; self.sync_error.clear(); }
    }
    pub(crate) fn sync_round_failed(&mut self, msg: &str) {
        if self.sync != StartupSyncState::SessionEnded { self.sync = StartupSyncState::Error; self.sync_error = msg.to_owned(); }
    }
    pub(crate) fn sync_session_ended(&mut self) { self.sync = StartupSyncState::SessionEnded; }
    pub(crate) fn sync_state(&self) -> &'static str {
        match self.sync {
            StartupSyncState::Idle => "idle",
            StartupSyncState::Syncing => "syncing",
            StartupSyncState::Error => "error",
            StartupSyncState::SessionEnded => "session_ended",
        }
    }
    pub(crate) fn to_json(&self) -> String {
        let mut err = String::new();
        for c in self.sync_error.chars() {
            match c {
                '"' => err.push_str("\\\""),
                '\\' => err.push_str("\\\\"),
                c if (c as u32) < 0x20 => err.push_str(&format!("\\u{:04x}", c as u32)),
                c => err.push(c),
            }
        }
        format!(r#"{{"stage":"{}","rooms_done":{},"rooms_total":{},"sync_state":"{}","sync_error":"{}"}}"#,
            self.stage(), self.rooms_done, self.rooms_total, self.sync_state(), err)
    }
}

// START_STARTUP_PROGRESS_UPDATE
/// purpose: Apply [f] to THIS account's startup/sync progress (REQ-AUTH-034).
/// input: the account's state and the mutation.
/// output: none.
/// sideEffects: locks the account's progress mutex briefly; touches no other account.
pub(crate) fn startup_progress_update(state: &AccountState, f: impl FnOnce(&mut StartupProgress)) {
    f(&mut state.startup_progress.lock().unwrap_or_else(|p| p.into_inner()));
}
// END_STARTUP_PROGRESS_UPDATE

// START_BARECHAT_STARTUP_PROGRESS
/// purpose: Startup and sync state of the handle's own account as JSON {stage,
/// rooms_done, rooms_total, sync_state (idle|syncing|error|session_ended),
/// sync_error}. A null handle gives the default progress.
/// input: the client handle (may be null).
/// output: JSON C string.
/// sideEffects: none.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_startup_progress(handle: *mut BareChatClient) -> *mut c_char {
    if handle.is_null() { return to_c_string(&StartupProgress::default().to_json()); }
    let bc = unsafe { &*handle };
    // UI-isolate read: never wait for a writer. Busy -> the last progress this read saw.
    let now = match bc.account.startup_progress.try_lock() {
        Ok(p) => Some(p.clone()),
        Err(std::sync::TryLockError::Poisoned(p)) => Some(p.into_inner().clone()),
        Err(std::sync::TryLockError::WouldBlock) => None,
    };
    let mut last = bc.account.startup_progress_last.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(p) = now { *last = Some(p); }
    to_c_string(&last.clone().unwrap_or_default().to_json())
}
// END_BARECHAT_STARTUP_PROGRESS

#[cfg(test)]
mod startup_progress_tests {
    use super::StartupProgress;

    #[test]
    fn stage_follows_login_first_sync_probing_ready() {
        let mut p = StartupProgress::default();
        assert_eq!(p.stage(), "login");
        p.begin_login();
        assert_eq!(p.stage(), "first_sync");
        p.first_sync_done();
        assert_eq!(p.stage(), "ready");
        p.probe_scheduled();
        p.probe_scheduled();
        assert_eq!(p.stage(), "probing");
        p.probe_finished();
        assert_eq!(p.to_json(), r#"{"stage":"probing","rooms_done":1,"rooms_total":2,"sync_state":"idle","sync_error":""}"#);
        p.probe_finished();
        assert_eq!(p.stage(), "ready");
        p.probe_finished();
        assert_eq!(p.rooms_done, 2, "done never exceeds total");
        p.begin_login();
        assert_eq!((p.stage(), p.rooms_total), ("first_sync", 0), "a new login resets");
    }

    #[test]
    fn sync_state_idle_syncing_error_session_ended() {
        let mut p = StartupProgress::default();
        assert_eq!(p.sync_state(), "idle");
        p.sync_round_started();
        assert_eq!(p.sync_state(), "syncing");
        p.sync_round_failed("net \"down\"");
        assert_eq!(p.sync_state(), "error");
        assert!(p.to_json().contains(r#""sync_error":"net \"down\"""#), "{}", p.to_json());
        p.sync_round_started();
        p.sync_round_ok();
        assert_eq!((p.sync_state(), p.sync_error.as_str()), ("idle", ""), "success clears the error");
        p.sync_session_ended();
        p.sync_round_started();
        p.sync_round_ok();
        p.sync_round_failed("x");
        assert_eq!(p.sync_state(), "session_ended", "session end is sticky");
        p.begin_login();
        assert_eq!(p.sync_state(), "idle", "a new login clears it");
    }
}

/// purpose: Cache key of a room for the current account and membership. A
///   probe finished while the user was only invited (the server may refuse the
///   state read, or the stripped state may lack the event) says nothing about
///   the room once it is joined, so a joined room has its own entry and the
///   invite-time answer is never reused after the join.
pub(crate) fn room_probe_key(room: &Room) -> String {
    let phase = if room.state() == matrix_sdk::RoomState::Joined { "joined" } else { "pending" };
    format!("{}|{}|{}", room.own_user_id(), room.room_id(), phase)
}

/// purpose: Both membership-phase cache keys of a room (see [room_probe_key]).
fn room_probe_keys(room: &Room) -> [String; 2] {
    let base = format!("{}|{}", room.own_user_id(), room.room_id());
    [format!("{base}|joined"), format!("{base}|pending")]
}

// START_ROOM_PROBE_CACHED
/// purpose: The cached probe result of a room in THIS account's cache, if one has finished.
/// input: the account state and the room.
/// output: the probe, or None.
/// sideEffects: none.
pub(crate) fn room_probe_cached(state: &AccountState, room: &Room) -> Option<RoomProbe> {
    state.room_probes.lock().unwrap_or_else(|p| p.into_inner()).get(&room_probe_key(room)).copied()
}
// END_ROOM_PROBE_CACHED

// START_PROBE_BOOKKEEPING
/// purpose: Mark a probe for `key` as started, unless one is already in flight.
/// input: the account state and the cache key.
/// output: the key's invalidation generation at start, or None if already in flight.
/// sideEffects: adds the key to the in-flight set.
fn probe_begin(state: &AccountState, key: &str) -> Option<u64> {
    if !state.room_probes_in_flight.lock().unwrap_or_else(|p| p.into_inner()).insert(key.to_string()) { return None; }
    Some(state.room_probe_invalidations.lock().unwrap_or_else(|p| p.into_inner()).get(key).copied().unwrap_or(0))
}

/// purpose: Finish a probe: cache its result unless the key was invalidated
///   since the probe started (the result may predate the state event that
///   caused the invalidation, e.g. a join sync delivering m.room.encryption),
///   in which case the result is dropped and the next render re-probes.
/// input: the account state, the key, the generation from [probe_begin], the result.
/// output: true if the result was cached.
/// sideEffects: updates the cache; clears the key from the in-flight set.
fn probe_finish(state: &AccountState, key: &str, generation: u64, probe: RoomProbe) -> bool {
    let current = state.room_probe_invalidations.lock().unwrap_or_else(|p| p.into_inner()).get(key).copied().unwrap_or(0);
    let cached = current == generation;
    if cached {
        state.room_probes.lock().unwrap_or_else(|p| p.into_inner()).insert(key.to_string(), probe);
    }
    state.room_probes_in_flight.lock().unwrap_or_else(|p| p.into_inner()).remove(key);
    cached
}

/// purpose: Drop the cached answer for `key` and make any probe in flight for it discard its result.
/// input: the account state and the key.
/// output: none.
/// sideEffects: bumps the key's generation; removes the cache entry.
fn probe_invalidate(state: &AccountState, key: &str) {
    *state.room_probe_invalidations.lock().unwrap_or_else(|p| p.into_inner()).entry(key.to_string()).or_insert(0) += 1;
    state.room_probes.lock().unwrap_or_else(|p| p.into_inner()).remove(key);
}
// END_PROBE_BOOKKEEPING

// START_SCHEDULE_ROOM_PROBE
/// purpose: Start (once per room per account) the background probe that fills
/// that account's cache. Returns immediately; never awaits the network.
/// input: the account's shared state (cloned into the task), the client, the room.
/// output: none.
/// sideEffects: spawns a tokio task; updates this account's probe cache and progress.
pub(crate) fn schedule_room_probe(state: &Arc<AccountState>, client: &Client, room: &Room) {
    let key = room_probe_key(room);
    if state.room_probes.lock().unwrap_or_else(|p| p.into_inner()).contains_key(&key) { return; }
    let Some(generation) = probe_begin(state, &key) else { return; };
    startup_progress_update(state, |p| p.probe_scheduled());
    let (client, room, state) = (client.clone(), room.clone(), state.clone());
    tokio::spawn(async move {
        // A joined room whose state arrived by /sync is answered from the
        // local store with no request and no permit.
        let from_store = probe_from_store(&room).await;
        let (space_marker, encrypted) = match from_store {
            // The store holds the event (or the SDK confirmed the state): no request.
            Some(RoomProbe { space_marker, encrypted: Some(e) }) => (space_marker, Some(e)),
            // The store says nothing about encryption: only the server can say a room is plain.
            Some(RoomProbe { space_marker, encrypted: None }) => {
                let _permit = ROOM_PROBE_PERMITS.acquire().await;
                (space_marker, latest_encryption_flag(room.latest_encryption_state().await))
            }
            None => {
                let _permit = ROOM_PROBE_PERMITS.acquire().await;
                let space_marker = fetch_type_marker(&client, &room, SPACE_ROOM_MARKER_TYPE).await;
                let encrypted = match encryption_state_flag(room.encryption_state()) {
                    Some(f) => Some(f),
                    None => latest_encryption_flag(room.latest_encryption_state().await),
                };
                (space_marker, encrypted)
            }
        };
        probe_finish(&state, &key, generation, RoomProbe { space_marker, encrypted });
        startup_progress_update(&state, |p| p.probe_finished());
    });
}
// END_SCHEDULE_ROOM_PROBE

// START_REGISTER_PROBE_INVALIDATION
/// purpose: A finished probe is cached once per room per account, so a state
///   event that later changes its answer (the space marker or
///   `m.room.encryption` arriving in a later sync, for a room first seen
///   without it) must drop the cached entry; the next render re-probes (from
///   the store, now holding the event). Events seen in the first sync of a
///   room drop an entry that is not there yet: harmless.
/// input: the client and this account's state.
/// output: none.
/// sideEffects: registers a sync event handler; removes cache entries.
pub(crate) fn register_probe_invalidation_handler(client: &Client, state: Arc<AccountState>) {
    client.add_event_handler(move |raw: matrix_sdk::ruma::serde::Raw<ruma::events::AnySyncStateEvent>, room: Room| {
        let state = state.clone();
        async move {
            let ty = raw.get_field::<String>("type").ok().flatten().unwrap_or_default();
            if ty == SPACE_ROOM_MARKER_TYPE || ty == "m.room.encryption" {
                for k in room_probe_keys(&room) { probe_invalidate(&state, &k); }
            }
        }
    });
}
// END_REGISTER_PROBE_INVALIDATION

// START_PROBE_FROM_STORE
/// purpose: Answer the room probe from the local state store when the room is
///   joined and its full state has been synced: the space marker is the
///   presence of the custom state event, the encryption flag is the presence
///   of `m.room.encryption`. An absent event is NOT read as "not
///   encrypted" (the encryption answer is then None and the caller asks the
///   server); the SDK's own encryption-state flag is NOT touched (it keeps
///   guarding the send path). Returns
///   None (the caller asks the server) for any room whose state is not fully
///   known locally (invite, just created, partial) or when the store read fails.
/// input: the room.
/// output: the probe, or None when the store cannot answer.
/// sideEffects: none (local store reads only).
pub(crate) async fn probe_from_store(room: &Room) -> Option<RoomProbe> {
    if room.state() != matrix_sdk::RoomState::Joined || !room.is_state_fully_synced() { return None; }
    let marker = room
        .get_state_event(ruma::events::StateEventType::from(SPACE_ROOM_MARKER_TYPE), "")
        .await
        .ok()?;
    let space_marker = marker
        .and_then(|ev| { let raw = match &ev { matrix_sdk_base::deserialized_responses::RawAnySyncOrStrippedState::Sync(r) => r.json().get().to_owned(), matrix_sdk_base::deserialized_responses::RawAnySyncOrStrippedState::Stripped(r) => r.json().get().to_owned() }; serde_json::from_str::<serde_json::Value>(&raw).ok() })
        .and_then(|v| v.get("content").and_then(|c| c.as_object().map(|o| !o.is_empty())))
        .unwrap_or(false);
    // The SDK's own encryption flag is left alone: it stays Unknown for a room
    // whose sync carried no `m.room.encryption`, so the send path still asks
    // the server once before it may send in clear. Only the probe's answer
    // (a display value) is derived from the store.
    // An absent event is NOT read as "plain": a sync marks a joined room's
    // state as fully synced whether or not it carried `m.room.encryption`
    // (the event may come in a later sync), so absence is unconfirmed. The
    // answer then stays None and the caller asks the server, whose 404 is the
    // only thing that makes a room plain.
    let encrypted = match encryption_state_flag(room.encryption_state()) {
        Some(f) => Some(f),
        None => room.get_state_event(ruma::events::StateEventType::RoomEncryption, "").await.ok()?.map(|_| true),
    };
    Some(RoomProbe { space_marker, encrypted })
}
// END_PROBE_FROM_STORE

/// purpose: Whether the room is a space, without waiting for the network:
/// the synced state first, then the cached probe, else the local room type
/// while a background probe is scheduled.
pub(crate) fn room_is_space_nonblocking(state: &Arc<AccountState>, client: &Client, room: &Room) -> bool {
    if room.room_type().as_ref().map(|t| t.as_str()) == Some("m.space") { return true; }
    match room_probe_cached(state, room) {
        Some(p) => p.space_marker,
        None => { schedule_room_probe(state, client, room); false }
    }
}

/// purpose: The `is_encrypted` value for a room without waiting for the
/// network: the synced state when known, else the cached probe answer; while
/// neither exists a background probe is scheduled and the field stays absent.
pub(crate) fn room_encrypted_nonblocking(state: &Arc<AccountState>, client: &Client, room: &Room) -> Option<bool> {
    if let Some(f) = encryption_state_flag(room.encryption_state()) { return Some(f); }
    match room_probe_cached(state, room) {
        Some(p) => p.encrypted,
        None => { schedule_room_probe(state, client, room); None }
    }
}

/// Moments at which this session itself entered a room (join, accepted
/// invite, create), in ms since the epoch, by room id. Only a stand-in for
/// the own `m.room.member` event's server timestamp while the store has no
/// such event yet (the join sync has not delivered it).
/// Kept per account in `AccountState::room_entered_at` (REQ-AUTH-034).
// START_NOTE_ROOM_ENTERED
/// purpose: Remember that this session just entered [room_id] (successful
///   join_room / accepted invite / create_room), at the local clock, in THIS
///   account's state.
/// input: the account state, the room id.
/// output: none.
/// sideEffects: writes the account's room_entered_at map.
pub(crate) fn note_room_entered(state: &AccountState, room_id: &str) {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    if now == 0 { return; }
    if let Ok(mut m) = state.room_entered_at.lock() {
        m.insert(room_id.to_string(), now);
    }
}
// END_NOTE_ROOM_ENTERED

// START_ROOM_ENTERED_AT
/// purpose: When THIS account entered [room_id], if remembered.
/// input: the account state, the room id.
/// output: ms since epoch, or None.
/// sideEffects: none.
pub(crate) fn room_entered_at(state: &AccountState, room_id: &str) -> Option<u64> {
    state.room_entered_at.lock().ok().and_then(|m| m.get(room_id).copied())
}
// END_ROOM_ENTERED_AT

/// purpose: The `joined_at` to report: the server timestamp of the own
///   membership event when the store has it, else the remembered moment this
///   session entered the room, else `None` (the field is left out).
pub(crate) fn pick_joined_at(member_ts: Option<u64>, remembered: Option<u64>) -> Option<u64> {
    member_ts.filter(|t| *t > 0).or(remembered.filter(|t| *t > 0))
}

/// purpose: Server timestamp (ms) of the room's `m.room.create` event from the
///   local state store; `None` when the store has no create event or no time.
async fn room_create_ts(room: &Room) -> Option<u64> {
    use matrix_sdk::deserialized_responses::SyncOrStrippedState;
    use matrix_sdk::ruma::events::room::create::RoomCreateEventContent;
    let raw = room.get_state_event_static::<RoomCreateEventContent>().await.ok()??;
    match raw.deserialize().ok()? {
        SyncOrStrippedState::Sync(ev) => Some(u64::from(ev.origin_server_ts().0)).filter(|t| *t > 0),
        _ => None,
    }
}

/// `room_to_json` plus the (async) `space_children` list for space rooms —
/// populates the previously-dead `BCRoom.spaceChildren` Dart field.
pub(crate) async fn room_to_json_async(state: &Arc<AccountState>, client: &Client, room: &Room) -> serde_json::Value {
    let mut json = room_row_from_store(state, client, room).await;
    if json["is_space"] == true {
        if let Some(children) = space_children_ids(client, room).await {
            json["space_children"] = serde_json::json!(children);
        }
    }
    json
}

/// purpose: The same row from what is on disk, waiting for no server: what a
///   cold start shows while the network is slow or gone.
pub(crate) async fn room_row_from_store(state: &Arc<AccountState>, client: &Client, room: &Room) -> serde_json::Value {
    let mut json = room_to_json(room);
    // Time/preview/counts the SDK's single accessors leave empty although the
    // sync carried other evidence (encrypted-only history, no summary): every
    // chat-list row passes through here, so it is filled in one place.
    crate::room_json::fill_row_evidence(room, &mut json).await;
    // REQ-ROOM-044: overwrites `room_to_json`'s own `room.is_space()`-based
    // default (see that fn's comment on this field) with the presence-based
    // check — same pattern as `is_archived` just below, for the same reason
    // (an async state-store read the sync fn can't perform). Computed once
    // here and reused for the `space_children` gate right below, rather than
    // letting `space_children_ids` re-check it, to avoid a second redundant
    // per-room state-store read.
    let is_space = room_is_space_nonblocking(state, client, room);
    json["is_space"] = serde_json::json!(is_space);
    if is_space {
        json["space_children"] = serde_json::json!(stored_space_children_ids(room).await);
    }
    // REQ-ROOM-030/REQ-FIND-009: see `is_room_archived`'s doc comment for why
    // this can't be computed in the sync `room_to_json` above.
    json["is_archived"] = serde_json::json!(is_room_archived(room).await);
    // What the own user may do per the room's power levels, from the local
    // state store (no network). Left out while the power levels are not known
    // yet, so a client keeps what it had instead of reading "not allowed".
    if let Ok(levels) = room.power_levels().await {
        json["own_permissions"] = own_permissions_json(&levels, room.own_user_id());
    }
    // Ordering fallback for a room with no cached last event (just created or
    // joined, or not back-filled after a restore): the server timestamp of the
    // user's own membership event, from the local store.
    let me = room.own_user_id().to_owned();
    let rid_str = room.room_id().to_string();
    let rid_sfx = &rid_str[rid_str.len().saturating_sub(6)..];
    let member_ts = match room.get_member_no_sync(&me).await {
        Ok(Some(member)) => {
            let ts = member.event().timestamp().map(|t| u64::from(t));
            if ts.is_none() { tracing::info!("BCSORT joined_at {} no_timestamp", rid_sfx); }
            ts
        }
        Ok(None) => { tracing::info!("BCSORT joined_at {} member_none", rid_sfx); None }
        Err(_) => { tracing::info!("BCSORT joined_at {} member_err", rid_sfx); None }
    };
    // A fresh login's first sync carries no own membership event (lazy-loaded
    // members) and nothing was entered this session: the room's create event
    // time is then the best server time the store has, instead of leaving the
    // room with no ordering key at the bottom of the list.
    let member_ts = match member_ts.filter(|t| *t > 0) {
        Some(t) => Some(t),
        None if room_entered_at(state, &rid_str).is_none() => room_create_ts(room).await,
        None => None,
    };
    if let Some(t) = pick_joined_at(member_ts, room_entered_at(state, &rid_str)) {
        json["joined_at"] = serde_json::json!(t);
    }
    // Whether the room is end-to-end encrypted, from the room's LOCAL state
    // (no network). A room whose encryption state has not been synced yet
    // reports no field at all rather than `false`: a made-up `false` would
    // make the UI claim the room is unprotected.
    if let Some(encrypted) = room_encrypted_nonblocking(state, client, room) {
        json["is_encrypted"] = serde_json::json!(encrypted);
    }
    json
}

/// purpose: The own user's permissions per [levels], by the ruma rules (room
///   creators with an infinite level in room version 12, the `redact` level,
///   the `m.room.redaction` event level, per-event-type state levels with the
///   `state_default` fallback).
pub(crate) fn own_permissions_json(
    levels: &ruma::events::room::power_levels::RoomPowerLevels,
    user: &UserId,
) -> serde_json::Value {
    serde_json::json!({
        "can_redact_other": levels.user_can_redact_event_of_other(user),
        "can_redact_own": levels.user_can_redact_own_event(user),
        "can_manage_space_children":
            levels.user_can_send_state(user, ruma::events::StateEventType::SpaceChild),
    })
}

/// `Some(true/false)` for a known encryption state, `None` while unknown.
pub(crate) fn encryption_state_flag(state: matrix_sdk::EncryptionState) -> Option<bool> {
    match state {
        matrix_sdk::EncryptionState::Encrypted => Some(true),
        matrix_sdk::EncryptionState::NotEncrypted => Some(false),
        matrix_sdk::EncryptionState::Unknown => None,
    }
}

/// The `is_encrypted` value a sync tick may report after asking
/// `latest_encryption_state()`: `None` when the request failed or the state is
/// still unknown (the field is then left out, so the caller keeps whatever it
/// already knew), `Some(false)` only for the server's own answer that the room
/// has no `m.room.encryption` event (a 404 on that state key), `Some(true)`
/// for an encrypted room. `EncryptionState::is_encrypted()` alone would turn
/// `Unknown` into `false`.
pub(crate) fn latest_encryption_flag<E>(result: Result<matrix_sdk::EncryptionState, E>) -> Option<bool> {
    result.ok().and_then(encryption_state_flag)
}

#[cfg(test)]
mod own_permissions_tests {
    use super::own_permissions_json;
    use ruma::events::room::power_levels::{
        RoomPowerLevels, RoomPowerLevelsEventContent, RoomPowerLevelsSource,
    };
    use ruma::events::StateEventType;
    use ruma::{Int, OwnedUserId, UserId};
    use ruma_common::room_version_rules::AuthorizationRules;

    fn uid(s: &str) -> OwnedUserId { UserId::parse(s).unwrap() }

    /// Power levels as the SDK builds them: `content` plus the room creators,
    /// under the authorization rules of one room version.
    fn levels(
        rules: &AuthorizationRules,
        creators: &[&str],
        content: impl FnOnce(&mut RoomPowerLevelsEventContent),
    ) -> RoomPowerLevels {
        let mut c = RoomPowerLevelsEventContent::new(rules);
        content(&mut c);
        RoomPowerLevels::new(
            RoomPowerLevelsSource::Original(c),
            rules,
            creators.iter().map(|u| uid(u)).collect::<Vec<_>>(),
        )
    }

    #[test]
    fn creator_of_a_v12_room_has_an_infinite_level_and_every_permission() {
        // No `users` entry at all: only the creator rule gives the level.
        let l = levels(&AuthorizationRules::V12, &["@creator:s"], |_| {});
        let p = own_permissions_json(&l, &uid("@creator:s"));
        assert_eq!(p["can_redact_other"], true);
        assert_eq!(p["can_redact_own"], true);
        assert_eq!(p["can_manage_space_children"], true);
        // the old Dart parse read users/users_default only: level 0, no permission
        let other = own_permissions_json(&l, &uid("@member:s"));
        assert_eq!(other["can_redact_other"], false);
        assert_eq!(other["can_manage_space_children"], false);
    }

    #[test]
    fn explicit_redact_level_is_the_threshold() {
        let l = levels(&AuthorizationRules::V10, &[], |c| {
            c.redact = Int::from(75);
            c.users.insert(uid("@mod:s"), Int::from(50));
            c.users.insert(uid("@admin:s"), Int::from(75));
        });
        assert_eq!(own_permissions_json(&l, &uid("@mod:s"))["can_redact_other"], false);
        assert_eq!(own_permissions_json(&l, &uid("@admin:s"))["can_redact_other"], true);
        // redact 0: anyone may redact anyone
        let open = levels(&AuthorizationRules::V10, &[], |c| c.redact = Int::from(0));
        assert_eq!(own_permissions_json(&open, &uid("@member:s"))["can_redact_other"], true);
    }

    #[test]
    fn default_redact_level_is_50() {
        let l = levels(&AuthorizationRules::V10, &[], |c| {
            c.users.insert(uid("@mod:s"), Int::from(50));
            c.users.insert(uid("@low:s"), Int::from(49));
        });
        assert_eq!(own_permissions_json(&l, &uid("@mod:s"))["can_redact_other"], true);
        assert_eq!(own_permissions_json(&l, &uid("@low:s"))["can_redact_other"], false);
        assert_eq!(own_permissions_json(&l, &uid("@nobody:s"))["can_redact_other"], false);
    }

    #[test]
    fn redacting_own_events_follows_the_redaction_event_level() {
        let l = levels(&AuthorizationRules::V10, &[], |c| {
            c.events.insert(ruma::events::TimelineEventType::RoomRedaction, Int::from(50));
            c.users.insert(uid("@mod:s"), Int::from(50));
        });
        assert_eq!(own_permissions_json(&l, &uid("@member:s"))["can_redact_own"], false);
        assert_eq!(own_permissions_json(&l, &uid("@mod:s"))["can_redact_own"], true);
        // can_redact_other also needs the right to send redactions at all
        let blocked = levels(&AuthorizationRules::V10, &[], |c| {
            c.events.insert(ruma::events::TimelineEventType::RoomRedaction, Int::from(100));
            c.users.insert(uid("@mod:s"), Int::from(50));
        });
        assert_eq!(own_permissions_json(&blocked, &uid("@mod:s"))["can_redact_other"], false);
    }

    #[test]
    fn space_child_level_is_the_event_level_else_state_default() {
        let dflt = levels(&AuthorizationRules::V10, &[], |c| {
            c.users.insert(uid("@mod:s"), Int::from(50));
            c.users.insert(uid("@low:s"), Int::from(49));
        });
        assert_eq!(own_permissions_json(&dflt, &uid("@mod:s"))["can_manage_space_children"], true);
        assert_eq!(own_permissions_json(&dflt, &uid("@low:s"))["can_manage_space_children"], false);
        // m.space.child lowered to 10: a level-10 member may now manage; state_default stays 50
        let lowered = levels(&AuthorizationRules::V10, &[], |c| {
            c.events.insert(StateEventType::SpaceChild.into(), Int::from(10));
            c.users.insert(uid("@ten:s"), Int::from(10));
        });
        assert_eq!(own_permissions_json(&lowered, &uid("@ten:s"))["can_manage_space_children"], true);
        // raised to 100: a level-50 moderator may not (the old Dart >= 50 rule said yes)
        let raised = levels(&AuthorizationRules::V10, &[], |c| {
            c.events.insert(StateEventType::SpaceChild.into(), Int::from(100));
            c.users.insert(uid("@mod:s"), Int::from(50));
        });
        assert_eq!(own_permissions_json(&raised, &uid("@mod:s"))["can_manage_space_children"], false);
    }
}

#[cfg(test)]
mod room_json_encryption_tests {
    use super::{pick_joined_at, note_room_entered, room_entered_at, encryption_state_flag, latest_encryption_flag, make_client, room_to_json_async};
    use matrix_sdk::config::SyncSettings;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const SYNC_BODY: &str = r#"{"next_batch":"s1","rooms":{"join":{
      "!enc:localhost":{"state":{"events":[
        {"type":"m.room.create","state_key":"","sender":"@a:localhost","event_id":"$c1","origin_server_ts":1,"content":{"room_version":"10"}},
        {"type":"m.room.encryption","state_key":"","sender":"@a:localhost","event_id":"$e1","origin_server_ts":2,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}]}},
      "!plain:localhost":{"state":{"events":[
        {"type":"m.room.create","state_key":"","sender":"@a:localhost","event_id":"$c2","origin_server_ts":1,"content":{"room_version":"10"}}]}},
      "!born:localhost":{"state":{"events":[
        {"type":"m.room.create","state_key":"","sender":"@u:localhost","event_id":"$c3","origin_server_ts":1796900000000,"content":{"room_version":"10"}}]}}
    }}}"#;

    async fn serve(listener: TcpListener) {
        let self_url = format!("http://{}", listener.local_addr().unwrap());
        loop {
            let Ok((mut sock, _)) = listener.accept().await else { return };
            let self_url = self_url.clone();
            tokio::spawn(async move {
                let mut pending = String::new();
                let mut buf = vec![0u8; 8192];
                loop {
                    let end = loop {
                        if let Some(i) = pending.find("\r\n\r\n") { break i + 4; }
                        match sock.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    };
                    let req = pending[..end].to_string();
                    pending.drain(..end);
                    let path = req.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("");
                    let body = if path.starts_with("/.well-known/matrix/client") {
                        format!("{{\"m.homeserver\":{{\"base_url\":\"{self_url}\"}}}}")
                    } else if path.contains("/sync") {
                        SYNC_BODY.to_string()
                    } else {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    };
                    let head = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n",
                        body.len()
                    );
                    if sock.write_all(head.as_bytes()).await.is_err() { return; }
                    if sock.write_all(body.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    #[test]
    fn unknown_encryption_state_is_not_reported_as_false() {
        assert_eq!(encryption_state_flag(matrix_sdk::EncryptionState::Encrypted), Some(true));
        assert_eq!(encryption_state_flag(matrix_sdk::EncryptionState::NotEncrypted), Some(false));
        assert_eq!(encryption_state_flag(matrix_sdk::EncryptionState::Unknown), None);
    }

    #[test]
    fn joined_at_prefers_member_event_then_remembered_then_none() {
        // member_none + remembered time -> that time
        assert_eq!(pick_joined_at(None, Some(1_700_000_000_123)), Some(1_700_000_000_123));
        // member_none, nothing remembered -> absent (0 on the Dart side)
        assert_eq!(pick_joined_at(None, None), None);
        // the real membership event wins over the remembered moment
        assert_eq!(pick_joined_at(Some(1_700_000_000_050), Some(1_700_000_000_123)), Some(1_700_000_000_050));
        // a zero event timestamp is not a time
        assert_eq!(pick_joined_at(Some(0), Some(5)), Some(5));
        assert_eq!(pick_joined_at(Some(0), None), None);
    }

    #[test]
    fn note_room_entered_is_remembered_per_room() {
        let st = crate::AccountState::shared();
        assert_eq!(room_entered_at(&st, "!enteredunseen:example.org"), None);
        note_room_entered(&st, "!enteredseen:example.org");
        assert!(room_entered_at(&st, "!enteredseen:example.org").unwrap() > 1_600_000_000_000);
        assert_eq!(room_entered_at(&st, "!enteredother:example.org"), None);
    }

    // The sync tick's own flag must not turn an unknown state, or a failed
    // state request, into a made-up false.
    #[test]
    fn sync_tick_flag_omits_unknown_and_failed_state() {
        use matrix_sdk::EncryptionState as S;
        assert_eq!(latest_encryption_flag::<()>(Ok(S::Unknown)), None);
        assert_eq!(latest_encryption_flag::<()>(Err(())), None);
        assert_eq!(latest_encryption_flag::<()>(Ok(S::Encrypted)), Some(true));
        assert_eq!(latest_encryption_flag::<()>(Ok(S::NotEncrypted)), Some(false));
    }

    // The real room_to_json_async over rooms that a real sync_once put into
    // the client's state (hand-rolled homeserver, no external network).
    // Run with http_proxy/https_proxy unset (see make_client_tests).
    #[tokio::test]
    async fn room_json_carries_is_encrypted_from_synced_state() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(serve(listener));
        let client = tokio::time::timeout(
            std::time::Duration::from_secs(20),
            make_client(&format!("http://{addr}"), None, None),
        )
        .await
        .expect("make_client timed out")
        .expect("make_client");
        client
            .restore_session(matrix_sdk::authentication::matrix::MatrixSession {
                meta: matrix_sdk::SessionMeta {
                    user_id: matrix_sdk::ruma::user_id!("@u:localhost").to_owned(),
                    device_id: "DEVICE".into(),
                },
                tokens: matrix_sdk::SessionTokens { access_token: "t".to_owned(), refresh_token: None },
            })
            .await
            .expect("restore session");
        tokio::time::timeout(
            std::time::Duration::from_secs(20),
            client.sync_once(SyncSettings::default().timeout(std::time::Duration::from_secs(0))),
        )
        .await
        .expect("sync timed out")
        .expect("sync_once");
        let enc = client.get_room(matrix_sdk::ruma::room_id!("!enc:localhost")).expect("enc room");
        let plain = client.get_room(matrix_sdk::ruma::room_id!("!plain:localhost")).expect("plain room");
        let enc_json = room_to_json_async(&crate::AccountState::shared(), &client, &enc).await;
        let plain_json = room_to_json_async(&crate::AccountState::shared(), &client, &plain).await;
        server.abort();
        // Every producer of room JSON carries the room's own membership; the
        // Dart side reads a missing field as `unknown`, which hid every such
        // room from everything that asks for `join`.
        assert_eq!(enc_json["membership"], serde_json::json!("join"), "{enc_json}");
        assert_eq!(plain_json["membership"], serde_json::json!("join"), "{plain_json}");
        assert_eq!(enc_json["is_encrypted"], serde_json::json!(true), "{enc_json}");
        // matrix-sdk reports Unknown for a room without an encryption event
        // whose state it cannot yet call complete; that must stay absent,
        // never a made-up false.
        assert!(plain_json.get("is_encrypted").is_none(), "{plain_json}");
        // A room this account created before this login: the first sync of a
        // fresh login carries no own membership event, so the only server time
        // in the store is the create event. Without it the room sorts to the
        // bottom of a long chat list (linux scenario step b_list, 37 rooms).
        let born = client.get_room(matrix_sdk::ruma::room_id!("!born:localhost")).expect("born room");
        let born_json = room_to_json_async(&crate::AccountState::shared(), &client, &born).await;
        assert_eq!(born_json["joined_at"], serde_json::json!(1_796_900_000_000u64), "{born_json}");
    }
}

#[cfg(test)]
mod room_probe_tests {
    //! 200 rooms from one /sync: encryption state already in the sync is never
    //! requested again, per-room requests run in a bounded parallel batch, a
    //! 404 is remembered, and rendering never waits for the requests.
    use super::{make_client, room_to_json_async, ROOM_PROBE_CONCURRENCY};
    use matrix_sdk::config::SyncSettings;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    #[derive(Default)]
    struct Stats {
        enc_gets: AtomicUsize,
        marker_gets: AtomicUsize,
        in_flight: AtomicUsize,
        max_in_flight: AtomicUsize,
        latency_ms: u64,
    }

    /// The module's tests share the process-wide probe semaphore, so they
    /// run one at a time.
    static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

    fn sync_body(prefix: &str, count: usize) -> String {
        let mut rooms = Vec::new();
        for i in 0..count {
            let mut evs = vec![format!(
                r#"{{"type":"m.room.create","state_key":"","sender":"@a:localhost","event_id":"$c{i}","origin_server_ts":1,"content":{{"room_version":"10"}}}}"#
            )];
            if i % 2 == 0 {
                evs.push(format!(
                    r#"{{"type":"m.room.encryption","state_key":"","sender":"@a:localhost","event_id":"$e{i}","origin_server_ts":2,"content":{{"algorithm":"m.megolm.v1.aes-sha2"}}}}"#
                ));
            }
            rooms.push(format!(r#""!{prefix}{i}:localhost":{{"state":{{"events":[{}]}}}}"#, evs.join(",")));
        }
        format!(r#"{{"next_batch":"s1","rooms":{{"join":{{{}}}}}}}"#, rooms.join(","))
    }

    async fn serve(listener: TcpListener, stats: Arc<Stats>, sync: String) {
        let self_url = format!("http://{}", listener.local_addr().unwrap());
        loop {
            let Ok((mut sock, _)) = listener.accept().await else { return };
            let (self_url, stats, sync) = (self_url.clone(), stats.clone(), sync.clone());
            tokio::spawn(async move {
                let mut pending = String::new();
                let mut buf = vec![0u8; 8192];
                loop {
                    let end = loop {
                        if let Some(i) = pending.find("\r\n\r\n") { break i + 4; }
                        match sock.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    };
                    let req = pending[..end].to_string();
                    pending.drain(..end);
                    let path = req.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("").to_string();
                    let (status, body) = if path.starts_with("/.well-known/matrix/client") {
                        ("200 OK", format!("{{\"m.homeserver\":{{\"base_url\":\"{self_url}\"}}}}"))
                    } else if path.contains("/sync") {
                        ("200 OK", sync.clone())
                    } else if path.contains("/state/") {
                        if path.contains("m.room.encryption") { stats.enc_gets.fetch_add(1, Ordering::SeqCst); }
                        if path.contains("space_room") { stats.marker_gets.fetch_add(1, Ordering::SeqCst); }
                        let now = stats.in_flight.fetch_add(1, Ordering::SeqCst) + 1;
                        stats.max_in_flight.fetch_max(now, Ordering::SeqCst);
                        tokio::time::sleep(std::time::Duration::from_millis(stats.latency_ms)).await;
                        stats.in_flight.fetch_sub(1, Ordering::SeqCst);
                        ("404 Not Found", "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"no\"}".to_string())
                    } else {
                        ("200 OK", "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string())
                    };
                    let head = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n",
                        body.len()
                    );
                    if sock.write_all(head.as_bytes()).await.is_err() { return; }
                    if sock.write_all(body.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    async fn synced_client(prefix: &str, count: usize, stats: Arc<Stats>) -> (matrix_sdk::Client, tokio::task::JoinHandle<()>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(serve(listener, stats, sync_body(prefix, count)));
        let client = make_client(&format!("http://{addr}"), None, None).await.expect("make_client");
        client
            .restore_session(matrix_sdk::authentication::matrix::MatrixSession {
                meta: matrix_sdk::SessionMeta {
                    user_id: matrix_sdk::ruma::user_id!("@u:localhost").to_owned(),
                    device_id: "DEVICE".into(),
                },
                tokens: matrix_sdk::SessionTokens { access_token: "t".to_owned(), refresh_token: None },
            })
            .await
            .expect("restore session");
        client
            .sync_once(SyncSettings::default().timeout(std::time::Duration::from_secs(0)))
            .await
            .expect("sync_once");
        // These tests measure the network fallback (bounded batches, cached
        // 404s): make every room one whose state is not fully known locally,
        // so the store-first probe (`probe_from_store`) does not answer it.
        for r in client.joined_rooms() {
            r.update_room_info(|mut i| {
                i.mark_state_partially_synced();
                (i, matrix_sdk_base::RoomInfoNotableUpdateReasons::empty())
            }).await;
        }
        (client, server)
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn bulk_rooms_render_at_once_and_probe_in_bounded_batches() {
        let _serial = SERIAL.lock().await;
        let stats = Arc::new(Stats { latency_ms: 60, ..Default::default() });
        let (client, server) = synced_client("a", 200, stats.clone()).await;
        let rooms = client.joined_rooms();
        let st = crate::AccountState::shared();
        assert_eq!(rooms.len(), 200);
        // (a) rendering all 200 rooms makes no request before it returns,
        // and the 100 rooms whose sync carried the encryption event never
        // ask for it.
        let t0 = std::time::Instant::now();
        let mut jsons = Vec::new();
        for r in &rooms { jsons.push(room_to_json_async(&st, &client, r).await); }
        assert!(t0.elapsed() < std::time::Duration::from_secs(2), "render blocked: {:?}", t0.elapsed());
        let encrypted = jsons.iter().filter(|j| j["is_encrypted"] == serde_json::json!(true)).count();
        assert_eq!(encrypted, 100);
        // Let the background probes drain (200 rooms, 60 ms each, 8 at once).
        // Wait on the condition, not a fixed sleep: under host load the probes
        // take many times their ~2 s ideal, and a fixed 4 s left the count at
        // 59..94 of 100. The bound is only a hang guard.
        let drain_deadline = std::time::Instant::now() + std::time::Duration::from_secs(120);
        while (stats.enc_gets.load(Ordering::SeqCst) < 100
            || stats.marker_gets.load(Ordering::SeqCst) < 200
            || stats.in_flight.load(Ordering::SeqCst) > 0)
            && std::time::Instant::now() < drain_deadline
        {
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        // Settle: a probe that wrongly fires beyond the expected count would
        // show up in the equality asserts below.
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        assert_eq!(stats.enc_gets.load(Ordering::SeqCst), 100, "only the 100 rooms with no encryption in sync");
        assert_eq!(stats.marker_gets.load(Ordering::SeqCst), 200);
        // (b) parallel but bounded.
        let peak = stats.max_in_flight.load(Ordering::SeqCst);
        assert!(peak > 1, "no parallelism: {peak}");
        assert!(peak <= ROOM_PROBE_CONCURRENCY, "limit exceeded: {peak}");
        // (c) a second pass (a restart of the list) makes no new request,
        // and the cached 404 now reads as absent.
        let before = (stats.enc_gets.load(Ordering::SeqCst), stats.marker_gets.load(Ordering::SeqCst));
        for r in &rooms { let _ = room_to_json_async(&st, &client, r).await; }
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        let after = (stats.enc_gets.load(Ordering::SeqCst), stats.marker_gets.load(Ordering::SeqCst));
        assert_eq!(before, after, "cached 404 was asked again");
        server.abort();
    }

    /// 50 rooms, 100 ms per request. A strictly sequential walk would need at
    /// least 50 x 100 ms for the encryption requests alone; the bounded
    /// parallel probes must finish far below that, with no request for the
    /// rooms whose sync carried the encryption event.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn fifty_rooms_at_100ms_latency_finish_far_below_sequential() {
        let _serial = SERIAL.lock().await;
        let stats = Arc::new(Stats { latency_ms: 100, ..Default::default() });
        let (client, server) = synced_client("w", 50, stats.clone()).await;
        let rooms = client.joined_rooms();
        let st = crate::AccountState::shared();
        assert_eq!(rooms.len(), 50);
        let t0 = std::time::Instant::now();
        for r in &rooms { let _ = room_to_json_async(&st, &client, r).await; }
        let deadline = t0 + std::time::Duration::from_secs(60);
        while (stats.marker_gets.load(Ordering::SeqCst) < 50
            || stats.enc_gets.load(Ordering::SeqCst) < 25
            || stats.in_flight.load(Ordering::SeqCst) > 0)
            && std::time::Instant::now() < deadline
        {
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        let wall = t0.elapsed();
        tokio::time::sleep(std::time::Duration::from_millis(300)).await;
        // (i) the 25 rooms whose sync carried the encryption event never ask.
        assert_eq!(stats.enc_gets.load(Ordering::SeqCst), 25, "encryption GET only for rooms without it in sync");
        assert_eq!(stats.marker_gets.load(Ordering::SeqCst), 50);
        // (ii) parallel, bounded.
        let peak = stats.max_in_flight.load(Ordering::SeqCst);
        assert!(peak > 1 && peak <= ROOM_PROBE_CONCURRENCY, "peak in flight {peak}");
        // (iii) far below the sequential 50 x 100 ms for the encryption
        // requests alone (75 requests in all would be 7.5 s one by one; the bound
        // leaves room for a loaded host, the peak check above is the exact one).
        assert!(wall < std::time::Duration::from_millis(5000), "wall {wall:?}");
        server.abort();
    }
}

#[cfg(test)]
mod probe_invalidation_race_tests {
    use super::{probe_begin, probe_finish, probe_invalidate};
    use crate::client_types::AccountState;
    use super::RoomProbe;

    const KEY: &str = "@a:x|!r:x|joined";
    fn probe(encrypted: bool) -> RoomProbe { RoomProbe { space_marker: false, encrypted: Some(encrypted) } }
    fn cached(st: &AccountState) -> Option<RoomProbe> { st.room_probes.lock().unwrap().get(KEY).copied() }
    fn in_flight(st: &AccountState) -> bool { st.room_probes_in_flight.lock().unwrap().contains(KEY) }

    #[test]
    fn invalidation_during_probe_discards_result_and_clears_in_flight() {
        let st = AccountState::shared();
        let g = probe_begin(&st, KEY).unwrap();
        probe_invalidate(&st, KEY);
        assert!(!probe_finish(&st, KEY, g, probe(false)));
        assert!(cached(&st).is_none());
        assert!(!in_flight(&st));
        assert!(probe_begin(&st, KEY).is_some(), "re-probe must be possible");
    }

    #[test]
    fn probe_without_invalidation_is_cached() {
        let st = AccountState::shared();
        let g = probe_begin(&st, KEY).unwrap();
        assert!(probe_finish(&st, KEY, g, probe(true)));
        assert_eq!(cached(&st).unwrap().encrypted, Some(true));
        assert!(!in_flight(&st));
    }

    #[test]
    fn invalidation_before_start_does_not_discard_later_probe() {
        let st = AccountState::shared();
        probe_invalidate(&st, KEY);
        let g = probe_begin(&st, KEY).unwrap();
        assert!(probe_finish(&st, KEY, g, probe(true)));
        assert_eq!(cached(&st).unwrap().encrypted, Some(true));
    }
}
