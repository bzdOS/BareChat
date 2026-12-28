// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// Wake callback registered by Dart (NativeCallable.listener). The pointer is
/// a Dart-native function that posts onto the Dart mutator isolate; safe to call
/// from any thread. 0 means no listener.
pub type WakeCb = unsafe extern "C" fn(i32);
fn post_dart_signal(cb: i64) {
    if cb == 0 { return; }
    let f: WakeCb = unsafe { std::mem::transmute(cb as usize) };
    unsafe { f(1); }
}
pub(crate) fn post_dart_signal_pub(cb: i64) { post_dart_signal(cb); }


/// Listen to the SDK's own decryption reports and queue every event the
/// redecryptor resolved, so a reaction (or message) that arrived undecrypted
/// is delivered to Dart once its key shows up. /sync never repeats such an
/// event, so `new_events` built from the response alone would miss it.
pub(crate) fn spawn_redecrypt_listener(bc: &mut BareChatClient, client: Client) {
    if let Some(task) = bc.redecrypt_task.take() { task.abort(); }
    let buf = bc.redecrypted.clone();
    bc.redecrypt_task = Some(bc.rt.spawn(async move {
        use futures_util::StreamExt;
        let Some(event_cache) = client.event_cache() else { return; };
        let mut reports = Box::pin(event_cache.subscribe_to_decryption_reports());
        while let Some(report) = reports.next().await {
            let Ok(matrix_sdk::event_cache::RedecryptorReport::ResolvedUtds { room_id, events }) = report else { continue };
            let Some(ec) = client.event_cache() else { continue };
            let Ok((cache, _h)) = ec.room(&room_id).await else { continue };
            for event_id in events {
                if let Ok(Some(ev)) = cache.find_event(&event_id).await {
                    if let Some(j) = timeline_event_to_json(&ev) {
                        if let Ok(mut b) = buf.lock() { b.push((room_id.to_string(), j)); }
                    }
                }
            }
        }
    }));
}

/// Append queued redecrypted events for `room_id` to a room's `new_events`.
pub(crate) fn drain_redecrypted(buf: &Mutex<Vec<(String, serde_json::Value)>>, room_id: &str, out: &mut Vec<serde_json::Value>) {
    if let Ok(mut b) = buf.lock() {
        let (mine, rest): (Vec<_>, Vec<_>) = b.drain(..).partition(|(r, _)| r == room_id);
        *b = rest;
        out.extend(mine.into_iter().map(|(_, j)| j));
    }
}

/// Rooms with a background member fetch in flight (`user|room`): one fetch per
/// room at a time.
static MEMBER_RECOUNT_INFLIGHT: std::sync::LazyLock<Mutex<std::collections::HashSet<String>>> =
    std::sync::LazyLock::new(|| Mutex::new(std::collections::HashSet::new()));

/// Bound of one background member fetch.
const MEMBER_RECOUNT_BOUND: Duration = Duration::from_secs(8);

/// Background half of the member count after a join (see
/// [`crate::room_json::member_fetch_wanted`]): fetch the room's full member
/// list under [`MEMBER_RECOUNT_BOUND`], then rebuild the room row and hand it
/// to the client the way a tick does: into the core's chat list and, when the
/// continuous loop's `state` is given, into its result slot (merged with an
/// undrained payload), which `barechat_sync_poll` drains. The sync tick never
/// waits for this. A second call for a room already being fetched returns
/// `None` at once.
pub(crate) fn spawn_member_recount(
    account: Arc<AccountState>,
    client: Client,
    room_id: matrix_sdk::ruma::OwnedRoomId,
    state: Option<Arc<Mutex<SyncState>>>,
    unread: Option<Arc<Mutex<UnreadStore>>>,
) -> Option<tokio::task::JoinHandle<()>> {
    let key = format!("{}|{}", client.user_id().map(|u| u.to_string()).unwrap_or_default(), room_id);
    if !MEMBER_RECOUNT_INFLIGHT.lock().unwrap_or_else(|p| p.into_inner()).insert(key.clone()) {
        return None;
    }
    Some(tokio::spawn(async move {
        let fetched = async {
            let room = client.get_room(&room_id)?;
            // The SDK may already hold the "members synced" flag (a sync without
            // lazy loading), which makes sync_members a no-op.
            room.mark_members_missing();
            match tokio::time::timeout(MEMBER_RECOUNT_BOUND, room.sync_members()).await {
                Ok(Ok(_)) => Some(room),
                _ => None,
            }
        }.await;
        MEMBER_RECOUNT_INFLIGHT.lock().unwrap_or_else(|p| p.into_inner()).remove(&key);
        let Some(room) = fetched else { return };
        push_room_row(&account, &client, &room, state, unread, true).await;
    }))
}

/// purpose: Rebuild one joined room's row, asking the server what the row needs
///   from it, and hand it over the same way; the cold-start list, which shows
///   only what is saved, is completed by this.
pub(crate) fn spawn_row_refresh(
    account: Arc<AccountState>,
    client: Client,
    room: Room,
    state: Arc<Mutex<SyncState>>,
    unread: Arc<Mutex<UnreadStore>>,
) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        push_room_row(&account, &client, &room, Some(state), Some(unread), true).await;
    })
}

/// purpose: Build one joined room's row and give it to the core's chat list
///   and, when `state` is given, to the slot `barechat_sync_poll` drains.
///   Without `preview` the row says nothing about the latest event, so the one
///   the tick chose (ignored users left out) stays.
pub(crate) async fn push_room_row(
    account: &Arc<AccountState>,
    client: &Client,
    room: &Room,
    state: Option<Arc<Mutex<SyncState>>>,
    unread: Option<Arc<Mutex<UnreadStore>>>,
    preview: bool,
) {
    let mut row = room_to_json_async(account, client, room).await;
    if !preview {
        row["latest_event"] = serde_json::Value::Null;
        row["latest_event_time"] = serde_json::json!(0);
    }
    row["membership"] = serde_json::json!("join");
    if let Some(flag) = room_encrypted_nonblocking(account, client, room) {
        row["is_encrypted"] = serde_json::json!(flag);
    }
    if let Some(u) = &unread {
        let self_id = client.user_id().map(|u| u.to_string()).unwrap_or_default();
        finish_unread(u, room.room_id().as_str(), &mut row, &[], &self_id, true);
    }
    let rows = vec![row];
    account.feed_chat_list(client.user_id().map(|u| u.as_str()), &rows, false);
    if let Some(state) = state {
        let mut st = state.lock().unwrap_or_else(|p| p.into_inner());
        let p = serde_json::json!({
            "next_batch": st.next_batch.clone().unwrap_or_default(),
            "rooms": rows,
        }).to_string();
        st.result = Some(match st.result.take() {
            Some(old) => merge_sync_payload(&old, &p),
            None => p,
        });
        let wp = st.wake_port;
        drop(st);
        post_dart_signal(wp);
    }
}

// ──────────────── sync ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_sync(
    handle: *mut BareChatClient,
    since: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let s = if since.is_null() { None } else { Some(ffi_core::cstr_arg!(bc, since).to_owned()) };

    if bc.redecrypt_task.is_none() {
        if let Some(c) = bc.client.clone() { spawn_redecrypt_listener(bc, c); }
    }
    let redecrypted = bc.redecrypted.clone();
    match &bc.client {
        Some(client) => bc.rt.block_on(async {
                // SyncSettings::default() long-polls for 30s when there's
                // nothing new (matrix-sdk-0.18.0's DEFAULT_SYNC_TIMEOUT) — the
                // right choice for the continuous background loop
                // (barechat_sync_start), which is meant to sit in its own
                // task and wait efficiently. This function is the OTHER
                // sync primitive: a raw one-shot call with no production
                // call site (only test/tool scripts use it, in tight
                // poll-and-retry loops — see tool/e2e_server_check.dart).
                // Long-polling here means every "nothing new yet" iteration
                // of such a loop costs a real 30s, turning a 20-iteration
                // retry into up to 10 minutes. A short timeout keeps the
                // one-shot/poll-loop semantics this function's callers
                // actually rely on, without touching the continuous loop.
                let settings = match &s {
                    Some(token) => SyncSettings::default().token(token.clone())
                        .timeout(Duration::from_secs(2)),
                    None => SyncSettings::default().timeout(Duration::from_secs(2)),
                };
                let counts_before = member_count_snapshot(client);
                let response = client.sync_once(settings).await;
                match response {
                    Ok(resp) => {
                        // REQ-E2EE-003: every successful sync round is a chance
                        // to keep the one-time-key pool refilled (see the
                        // function's own doc comment for why the send path
                        // cannot do this instead).
                        refill_own_one_time_keys(client).await;
                        let next_batch = resp.next_batch.clone();
                        let mut rooms = Vec::new();
                        let mut recount: Vec<matrix_sdk::ruma::OwnedRoomId> = Vec::new();
                        for (room_id, update) in &resp.rooms.joined {
                            if let Some(room) = client.get_room(room_id) {
                let mut room_json = joined_room_json_async(&bc.account, &client, &room, update, counts_before.get(room_id).copied()).await;
                                if crate::room_json::member_fetch_wanted(&room, update, &room_json) { recount.push(room_id.clone()); }
                                room_json["membership"] = serde_json::json!("join");
                                if let Some(flag) = room_encrypted_nonblocking(&bc.account, &client, &room) {
                                room_json["is_encrypted"] = serde_json::json!(flag);
                            }
                            let typing_ids = typing_user_ids_excluding_self(
                                update.ephemeral.iter().filter_map(|raw| raw.deserialize_as::<serde_json::Value>().ok()),
                                client.user_id().map(|u| u.as_str()),
                            );
                            room_json["typing_user_ids"] = serde_json::json!(typing_ids);
                            let mut new_events_json: Vec<serde_json::Value> =
                                update.timeline.events.iter().filter_map(timeline_event_to_json).collect();
                            drain_redecrypted(&redecrypted, room_id.as_str(), &mut new_events_json);
                            crate::timeline_view::tag_room_events(&bc.account, room_id.as_str(), &mut new_events_json);
                            room_json["new_events"] = serde_json::json!(new_events_json);

                            // REQ-CHAT-001: update latest_event from the sync
                            // timeline delta. room_to_json()'s latest_event comes
                            // from matrix-sdk's room.latest_event() cache (which
                            // is lazy/empty until listen_to_room seeds it), NOT
                            // from this tick's actual timeline events — so a fresh
                            // single-shot sync (barechat_sync) leaves every room's
                            // preview showing "Say hi! No messages yet" even though
                            // the timeline delta carried real messages. Use the
                            // last timeline event whenever it's at least as fresh
                            // as whatever room_to_json already supplied.
                            // UNREAD-COUNT FIX: matrix-sdk returns 0
                            // unread when no read receipt is present. Fall back to
                            // counting this tick's timeline events from others.
                            // The fallback runs BEFORE the merge so the store sees the
                            // post-fallback raw value (see finish_unread).
                            let self_id = client.user_id().map(|u| u.to_string()).unwrap_or_default();
                            finish_unread(&bc.unread, room_id.as_str(), &mut room_json, &new_events_json, &self_id, true);

                            let ignored = crate::social::ignored_user_ids(&bc.account, client).await;
                            let preview_events = crate::room_json::preview_events_without_ignored(
                                &new_events_json, &ignored,
                            );
                            let preview_events = crate::room_json::preview_events_of_room(
                                preview_events,
                                room.encryption_state().is_encrypted(),
                            );
                            if let Some(last) = preview_event_from_delta(&preview_events) {
                                let last_ts = last.get("origin_server_ts").and_then(|t| t.as_u64()).unwrap_or(0);
                                let existing_ts = room_json.get("latest_event_time").and_then(|t| t.as_u64()).unwrap_or(0);
                                if last_ts >= existing_ts {
                                    room_json["latest_event"] = preview_event_value(&last);
                                    room_json["latest_event_time"] = serde_json::json!(last_ts);
                                }
                            }
                            // The server says "this timeline is a tail, the rest
                            // starts at prev_batch" — and that pair was being
                            // dropped here, so the Dart side could never tell a
                            // capped sync from a complete one and the room
                            // showed the tail as if it were the whole history.
                            // matrix-sdk already parsed both off the sync
                            // response; they just never left this function.
                            room_json["limited"] = serde_json::json!(update.timeline.limited);
                            room_json["prev_batch"] = match &update.timeline.prev_batch {
                                Some(token) => serde_json::json!(token),
                                None => serde_json::Value::Null,
                            };
                            rooms.push(room_json);
                        }
                    }

                    for (room_id, _update) in &resp.rooms.invited {
                        if let Some(room) = client.get_room(room_id) {
                            let mut room_json = room_to_json_async(&bc.account, &client, &room).await;
                            room_json["membership"] = serde_json::json!("invite");
                            rooms.push(room_json);
                        }
                    }

                    for (room_id, _update) in &resp.rooms.left {
                        evict_unread(&bc.unread, room_id.as_str());
                        if let Some(room) = client.get_room(room_id) {
                            let mut room_json = room_to_json_async(&bc.account, &client, &room).await;
                            room_json["membership"] = serde_json::json!("leave");
                            rooms.push(room_json);
                        }
                    }

                    // The core's chat list takes the same rows Dart merges (one tick, once).
                    bc.account.feed_chat_list(client.user_id().map(|u| u.as_str()), &rooms, false);
                    crate::chat_list_hydrate::spawn_hydration(&tokio::runtime::Handle::current(), bc.account.clone(), client.clone());
                    for id in recount {
                        spawn_member_recount(bc.account.clone(), client.clone(), id, None, Some(bc.unread.clone()));
                    }
                    flush_outbox(bc, &client).await;
                    to_c_string(&serde_json::json!({
                        "next_batch": next_batch,
                        "rooms": rooms,
                    }).to_string())
                }
                Err(e) => to_c_string(&serde_json::json!({"error": e.to_string()}).to_string()),
            }}),
        None => to_c_string(r#"{"error":"not logged in"}"#),
    }
}

// ──────────────── background sync loop ────────────────

/// Server-side long-poll timeout of the background sync loop. Set explicitly
/// (it equals matrix-sdk's default) because the loop no longer sleeps after a
/// successful response: this timeout is what keeps it from spinning.
pub(crate) const SYNC_LONG_POLL: Duration = Duration::from_secs(30);

// START_SYNC_ROUND_BUDGET
/// purpose: Wallclock ceiling for ONE background sync round, long-poll
///   included. matrix-sdk's own timeout inside `sync_once` only bounds the
///   server's hold on an OPEN request; on a blackholed route (wifi dropped
///   mid-round) no response ever arrives, nothing inside the SDK fires, and
///   an unbounded round holds the loop past any recovery window the offline
///   banner implies. A round that trips the budget is reported like any
///   other failed round (offline state, backoff).
/// input: none
/// output: none
/// sideEffects: none
// END_SYNC_ROUND_BUDGET
pub(crate) const SYNC_ROUND_BUDGET: Duration = Duration::from_secs(60);

/// (test builds) A shorter round budget for the loop against one mock server.
#[cfg(test)]
pub(crate) static TEST_ROUND_BUDGETS: Mutex<std::collections::BTreeMap<u16, Duration>> =
    Mutex::new(std::collections::BTreeMap::new());

fn round_budget(_port: Option<u16>) -> Duration {
    #[cfg(test)]
    if let Some(budget) = _port.and_then(|p| TEST_ROUND_BUDGETS.lock().unwrap().get(&p).copied()) {
        return budget;
    }
    SYNC_ROUND_BUDGET
}

// START_SYNC_PROBE_TIMINGS
/// purpose: Cadence of the reachability probe that cuts the backoff sleep
///   (its per-attempt timeout is the link watch's). A probe cycle never
///   delays resuming past the backoff delay itself, and a way that came back
///   is found within one probe cycle.
/// input: none
/// output: none
/// sideEffects: none
// END_SYNC_PROBE_TIMINGS
pub(crate) const SYNC_PROBE_INTERVAL: Duration = Duration::from_secs(2);

/// Timeline events per room asked for by the first (token-less) sync. One is
/// enough for the list preview (the latest event); the rest is back-paginated.
pub(crate) const FIRST_SYNC_TIMELINE_LIMIT: u32 = 1;

/// Filter for the first sync only: small per-room timeline and lazy-loaded
/// members, so an account with many rooms is not returned whole.
pub(crate) fn first_sync_filter() -> matrix_sdk::ruma::api::client::sync::sync_events::v3::Filter {
    use matrix_sdk::ruma::api::client::filter::{FilterDefinition, LazyLoadOptions, RoomEventFilter, RoomFilter};
    use matrix_sdk::ruma::UInt;
    let mut timeline = RoomEventFilter::default();
    timeline.limit = Some(UInt::from(FIRST_SYNC_TIMELINE_LIMIT));
    timeline.lazy_load_options = LazyLoadOptions::Enabled { include_redundant_members: false };
    let mut state = RoomEventFilter::default();
    state.lazy_load_options = LazyLoadOptions::Enabled { include_redundant_members: false };
    let mut room = RoomFilter::default();
    room.timeline = timeline;
    room.state = state;
    let mut def = FilterDefinition::default();
    def.room = room;
    def.into()
}

/// Settings for one sync tick: a token continues as before; no token is the
/// first sync and carries `first_sync_filter()`.
pub(crate) fn sync_settings_for(token: Option<&str>) -> SyncSettings {
    let base = SyncSettings::default().timeout(SYNC_LONG_POLL);
    match (token, sync_filter_for(token)) {
        (Some(t), _) => base.token(t.to_owned()),
        (None, Some(f)) => base.filter(f),
        (None, None) => base,
    }
}

/// Settings for one round of the background loop. The first round of a loop
/// (at start, or after a failed one) is never a long poll, with a token or
/// without one: the send queue is only woken by a successful round, and a held
/// poll (SYNC_LONG_POLL, nothing to report) would keep queued sends waiting
/// for up to that long after the server is back. The same holds for a first
/// sync after a sign-in: a homeserver that holds an initial sync when it has
/// nothing to report (the stand's does: the `first=true` round of an empty
/// account ends at ms=30003) kept the app in its first round for the whole
/// poll, and an invite that arrived meanwhile was delivered at the end of the
/// hold. The server answers a zero-timeout sync at once; the next round, with
/// a token, is the long poll and an event wakes it.
pub(crate) fn round_settings(was_offline: bool, token: Option<&str>) -> SyncSettings {
    let settings = sync_settings_for(token);
    if was_offline { settings.timeout(Duration::ZERO) } else { settings }
}

/// The filter a sync tick carries: only the first (token-less) one.
pub(crate) fn sync_filter_for(token: Option<&str>) -> Option<matrix_sdk::ruma::api::client::sync::sync_events::v3::Filter> {
    if token.is_none() { Some(first_sync_filter()) } else { None }
}

// START_MERGE_SYNC_PAYLOAD
/// purpose: Fold two sync payloads into one so a round that finds the result
///   slot still undrained never loses the older round's `new_events`
///   (REQ-CHAT-091). Dart's UI isolate can stall for many seconds while the
///   loop answers a round every <=5 s; overwriting the slot dropped the older
///   timeline delta for good (open chat and list preview never saw it).
/// input: older: &str - payload still in the slot; newer: &str - this round's.
/// output: String - merged payload JSON. next_batch is the newer one. Rooms
///   are matched by their `id` (room id; `room_id` is accepted too): only-older rooms are kept, only-newer rooms
///   appended. For a room in both, the newer room_json is the base and
///   `new_events` = older's then newer's, dropping a repeated event `id` (`event_id` accepted too).
///   EXCEPTION: newer `limited` true -> the newer room_json stands as is (its
///   events follow a gap; Dart back-paginates from newer.prev_batch, which
///   covers the older events too). If older was limited and newer is not, the
///   merged room keeps limited=true and older's prev_batch so the gap before
///   the older events is not forgotten. latest_event/latest_event_time come
///   from the room with the larger latest_event_time (tie -> newer). Other
///   top-level keys: newer wins, keys only older has are kept. Either input
///   failing to parse as a JSON object returns `newer` unchanged; never panics.
/// sideEffects: none
// END_MERGE_SYNC_PAYLOAD
pub(crate) fn merge_sync_payload(older: &str, newer: &str) -> String {
    use serde_json::Value;
    let (Ok(mut old_v), Ok(mut new_v)) = (
        serde_json::from_str::<Value>(older),
        serde_json::from_str::<Value>(newer),
    ) else {
        return newer.to_owned();
    };
    let (Some(old_o), Some(new_o)) = (old_v.as_object_mut(), new_v.as_object_mut()) else {
        return newer.to_owned();
    };
    let old_rooms: Vec<Value> = match old_o.remove("rooms") {
        Some(Value::Array(a)) => a,
        _ => Vec::new(),
    };
    let new_rooms: Vec<Value> = match new_o.get("rooms") {
        Some(Value::Array(a)) => a.clone(),
        _ => Vec::new(),
    };
    let rid = |r: &Value| r.get("id").or_else(|| r.get("room_id")).and_then(|x| x.as_str()).map(str::to_owned);
    let mut merged: Vec<Value> = Vec::new();
    let mut used = vec![false; new_rooms.len()];
    for o in old_rooms {
        let idx = rid(&o).and_then(|id| {
            new_rooms.iter().enumerate().position(|(i, n)| !used[i] && rid(n).as_deref() == Some(id.as_str()))
        });
        match idx {
            None => merged.push(o),
            Some(i) => {
                used[i] = true;
                merged.push(merge_room_json(&o, &new_rooms[i]));
            }
        }
    }
    for (i, n) in new_rooms.into_iter().enumerate() {
        if !used[i] {
            merged.push(n);
        }
    }
    for (k, v) in old_o.iter() {
        if !new_o.contains_key(k) {
            new_o.insert(k.clone(), v.clone());
        }
    }
    new_o.insert("rooms".to_owned(), Value::Array(merged));
    new_v.to_string()
}

fn merge_room_json(older: &serde_json::Value, newer: &serde_json::Value) -> serde_json::Value {
    use serde_json::Value;
    let flag = |v: &Value| v.get("limited").and_then(|x| x.as_bool()).unwrap_or(false);
    if flag(newer) {
        return newer.clone();
    }
    let mut out = newer.clone();
    let Some(o) = out.as_object_mut() else { return newer.clone() };
    let ev_list = |v: &Value| match v.get("new_events") {
        Some(Value::Array(a)) => a.clone(),
        _ => Vec::new(),
    };
    let mut events: Vec<Value> = Vec::new();
    let mut seen: std::collections::HashSet<String> = std::collections::HashSet::new();
    for e in ev_list(older).into_iter().chain(ev_list(newer)) {
        if let Some(id) = e.get("id").or_else(|| e.get("event_id")).and_then(|x| x.as_str()) {
            if !seen.insert(id.to_owned()) {
                continue;
            }
        }
        events.push(e);
    }
    o.insert("new_events".to_owned(), Value::Array(events));
    if flag(older) {
        o.insert("limited".to_owned(), Value::Bool(true));
        match older.get("prev_batch") {
            Some(pb) => { o.insert("prev_batch".to_owned(), pb.clone()); }
            None => { o.remove("prev_batch"); }
        }
    }
    let ts = |v: &Value| v.get("latest_event_time").and_then(|x| x.as_u64()).unwrap_or(0);
    if ts(older) > ts(newer) {
        for k in ["latest_event", "latest_event_time"] {
            match older.get(k) {
                Some(x) => { o.insert(k.to_owned(), x.clone()); }
                None => { o.remove(k); }
            }
        }
    }
    out
}

// START_SYNC_BACKOFF_SCHEDULE
/// purpose: The sync loop's failure backoff in one testable place: the
///   schedule 5s → 10s → 20s → 40s → 60s, then 60s forever. The loop starts
///   each round at 5s and doubles here after every failed round; a success
///   resets to 5s at the next round's start.
/// input: current: Duration - the delay the just-failed round slept with.
/// output: Duration - the delay for the next failure round.
/// sideEffects: none
// END_SYNC_BACKOFF_SCHEDULE
pub(crate) fn next_backoff_delay(current: Duration) -> Duration {
    match current.as_secs() {
        d if d < 60 => Duration::from_secs((d * 2).min(60)),
        _ => Duration::from_secs(60),
    }
}

// START_SYNC_BACKOFF_NUDGE
/// purpose: Sleep one backoff step, but wake early the moment the homeserver
///   answers HTTP again after it did not. Android restores package networking
///   without telling the app, and the loop used to wait out the whole
///   backoff (up to 60s) even after connectivity returned. A TCP connect is
///   not enough: a stuck proxy or a half-dead way accepts connections and
///   passes nothing. A true return only NUDGES — the next round still has to
///   succeed for the loop to believe it is online.
/// input: delay: Duration - the backoff step to sleep.
///   target: &Option<reqwest::Url> - the homeserver to ask; without it the
///   wait is a plain sleep.
///   probe_down: whether the server was last found not answering.
/// output: bool - true when a successful probe cut the sleep short.
/// sideEffects: one request over a new connection per probe.
// END_SYNC_BACKOFF_NUDGE
pub(crate) async fn wait_backoff_with_reachability_probe(
    delay: Duration,
    target: &Option<reqwest::Url>,
    probe_down: &mut bool,
) -> bool {
    let deadline = tokio::time::Instant::now() + delay;
    let probe = target.as_ref().and_then(|t| crate::link_watch::probe_client(t.as_str()));
    let (Some(homeserver), Some(probe)) = (target, probe) else {
        tokio::time::sleep(delay).await;
        return false;
    };
    loop {
        if tokio::time::Instant::now() >= deadline {
            return false;
        }
        // One probe per cycle, then a sleep of at least the probe interval:
        // the loop can never spin, whatever the probe answers. The probe is
        // cut at the deadline, so the wait never outlives its delay.
        match tokio::time::timeout_at(deadline, crate::link_watch::server_answer(&probe, homeserver)).await {
            Ok(Some(_)) if *probe_down => {
                // Silent -> answering transition: the way came back.
                *probe_down = false;
                return true;
            }
            Ok(Some(_)) => {}
            _ => *probe_down = true,
        }
        let now = tokio::time::Instant::now();
        if now >= deadline {
            return false;
        }
        tokio::time::sleep(SYNC_PROBE_INTERVAL.min(deadline - now)).await;
    }
}

// START_SYNC_FAILED_ROUND_WAIT
/// purpose: The one wait a failed sync round performs. A round the server
///   answered with any HTTP status (matrix error or a proxy's 502 html)
///   proves the route is alive: plain sleep, no probe. Only a round with
///   no answer at all may be cut short, and only by an unreachable ->
///   reachable probe transition.
/// input: delay, probe target, whether the server answered, probe state.
/// output: bool - true when the probe cut the sleep short.
/// sideEffects: outbound TCP probes only when the server did not answer.
// END_SYNC_FAILED_ROUND_WAIT
/// Test-only record, per homeserver port, of (backoff waits entered, failed
/// rounds that justify one), so a test can prove a successful round never
/// entered the backoff wait.
#[cfg(test)]
pub(crate) static BACKOFF_WAITS: std::sync::Mutex<std::collections::BTreeMap<u16, (u32, u32)>> =
    std::sync::Mutex::new(std::collections::BTreeMap::new());

pub(crate) async fn failed_round_wait(
    delay: Duration,
    target: &Option<reqwest::Url>,
    server_answered: bool,
    probe_down: &mut bool,
) -> bool {
    #[cfg(test)]
    if let Some(port) = target.as_ref().and_then(|t| t.port_or_known_default()) {
        BACKOFF_WAITS.lock().unwrap().entry(port).or_insert((0, 0)).0 += 1;
    }
    if server_answered {
        tokio::time::sleep(delay).await;
        return false;
    }
    wait_backoff_with_reachability_probe(delay, target, probe_down).await
}

// START_SYNC_ECHO_CLASSIFY
/// purpose: Recognises an "echo round": a successful /sync response whose only
///   non-empty sections are `rooms.invite` and joined rooms whose update is
///   nothing but `m.receipt` ephemeral events (no timeline, state, room
///   account data or typing; no leave, knock, presence, global account data,
///   to-device or notifications). Some servers repeat the
///   same pending invite in every incremental response, which makes the
///   long-poll return at once and the loop spin. The fingerprint covers the
///   invited room ids and each stripped-state event's (type, state_key, sender,
///   content), order-independent; it is a hash, so no event content is kept.
///   Device-list and one-time-key-count changes are consumed inside the SDK
///   and are not visible in the response; they never need a UI rebuild.
/// input: resp: &SyncResponse - the round's response.
/// output: Option<u64> - Some(fingerprint) for an invite and receipt only
///   response, None for anything else (including an empty long-poll timeout).
/// sideEffects: none
// END_SYNC_ECHO_CLASSIFY
pub(crate) fn invite_echo_fingerprint(resp: &matrix_sdk::sync::SyncResponse) -> Option<u64> {
    use std::hash::{Hash, Hasher};
    if (resp.rooms.invited.is_empty() && resp.rooms.joined.is_empty())
        || !resp.rooms.left.is_empty()
        || !resp.rooms.knocked.is_empty()
        || !resp.presence.is_empty()
        || !resp.account_data.is_empty()
        || !resp.to_device.is_empty()
        // The SDK raises a push notification for the invite itself every
        // round; only a notification for some other room is news.
        || resp.notifications.keys().any(|r| !resp.rooms.invited.contains_key(r))
    {
        return None;
    }
    let mut h = std::collections::hash_map::DefaultHasher::new();
    for (room_id, update) in &resp.rooms.invited {
        room_id.as_str().hash(&mut h);
        let mut events: Vec<String> = update
            .invite_state
            .events
            .iter()
            .map(|raw| {
                let v = raw.deserialize_as::<serde_json::Value>().unwrap_or(serde_json::Value::Null);
                let part = |k: &str| v.get(k).map(|x| x.to_string()).unwrap_or_default();
                format!("{}|{}|{}|{}", part("type"), part("state_key"), part("sender"), part("content"))
            })
            .collect();
        events.sort();
        events.hash(&mut h);
    }
    // A joined room counts only when its whole update is read receipts (no
    // timeline, state, account data, typing or member change). What is
    // hashed is who read up to which event, never the receipt's timestamp.
    for (room_id, update) in &resp.rooms.joined {
        let state_empty = match &update.state {
            matrix_sdk::sync::State::Before(e) | matrix_sdk::sync::State::After(e) => e.is_empty(),
        };
        if update.ephemeral.is_empty()
            || !update.timeline.events.is_empty()
            || update.timeline.limited
            || !state_empty
            || !update.account_data.is_empty()
            || !update.ambiguity_changes.is_empty()
            || update.avatar_changes.is_some()
        {
            return None;
        }
        let mut receipts: Vec<String> = Vec::new();
        for raw in &update.ephemeral {
            let v = raw.deserialize_as::<serde_json::Value>().ok()?;
            if v.get("type").and_then(|t| t.as_str()) != Some("m.receipt") {
                return None;
            }
            for (eid, kinds) in v.get("content").and_then(|c| c.as_object()).into_iter().flatten() {
                for (kind, users) in kinds.as_object().into_iter().flatten() {
                    for (user, data) in users.as_object().into_iter().flatten() {
                        let thread = data.get("thread_id").map(|t| t.to_string()).unwrap_or_default();
                        receipts.push(format!("{eid}|{kind}|{user}|{thread}"));
                    }
                }
            }
        }
        receipts.sort();
        "joined".hash(&mut h);
        room_id.as_str().hash(&mut h);
        update.unread_notifications.notification_count.hash(&mut h);
        update.unread_notifications.highlight_count.hash(&mut h);
        receipts.hash(&mut h);
    }
    Some(h.finish())
}

/// Fingerprint reserved for an early empty round (see `round_echo_fingerprint`).
/// Not producible by a sensible invite hash; a collision would only pace one
/// round of an invite echo, never lose data.
pub(crate) const EARLY_EMPTY_FINGERPRINT: u64 = 0xEA51_E000_E111_7700;

/// Longest error text (in chars) a failed round's log line carries.
pub(crate) const SYNC_ERROR_LOG_MAX_CHARS: usize = 300;

// START_SYNC_ERROR_LOG_TEXT
/// purpose: The text of a failed /sync round as it goes into the log line.
/// intent: The error's own text can hold the request URL (reqwest prints
///   `error sending request for url (...)`, with its query: the `since` batch
///   token, the filter) and whatever message the server sent back. The
///   client sends the access token as an `Authorization` header, never in
///   the URL, so it is not in that text; the line goes through
///   `mask_log_line` anyway (an `access_token=` value, a Bearer value, user
///   ids, long opaque runs), and masking runs BEFORE the cut so a token cut
///   in half cannot slip past the masker. Newlines become spaces: one round,
///   one line.
/// input: text: &str - `e.to_string()` of the round's error.
/// output: String - masked, single-line, at most SYNC_ERROR_LOG_MAX_CHARS chars.
/// sideEffects: none
// END_SYNC_ERROR_LOG_TEXT
pub(crate) fn sync_error_for_log(text: &str) -> String {
    crate::log_mask::mask_log_line(text)
        .chars()
        .map(|c| if c == '\n' || c == '\r' { ' ' } else { c })
        .take(SYNC_ERROR_LOG_MAX_CHARS)
        .collect()
}

/// The part appended to the round-end line of a failed round.
pub(crate) fn sync_error_log_suffix(kind: SyncErrorKind, text: &str) -> String {
    format!(" error_kind={} error={}", kind.as_str(), sync_error_for_log(text))
}

// START_SYNC_ROUND_ECHO_CLASSIFY
/// purpose: Classifies a successful /sync round for echo pacing (REQ-CHAT-089).
///   Two kinds of round are echoes: an invite-only round (see
///   `invite_echo_fingerprint`) and an "early empty" round, i.e. a response
///   with every section empty (no joined, invited, left or knocked rooms, no
///   presence, account data, to-device or notifications) that came back in less
///   than half of SYNC_LONG_POLL. A server may answer an empty incremental sync
///   at once instead of holding it for the long-poll; asking again at once
///   would hammer it. An empty round that took at least half the long-poll is a
///   normal timeout and is not an echo.
/// input: resp: &SyncResponse; elapsed: Duration - measured time of the round.
/// output: Option<u64> - Some(fingerprint) for an echo (EARLY_EMPTY_FINGERPRINT
///   for the early empty kind), None otherwise.
/// sideEffects: none
// END_SYNC_ROUND_ECHO_CLASSIFY
pub(crate) fn round_echo_fingerprint(resp: &matrix_sdk::sync::SyncResponse, elapsed: Duration) -> Option<u64> {
    if let Some(fp) = invite_echo_fingerprint(resp) {
        return Some(fp);
    }
    let empty = resp.rooms.joined.is_empty()
        && resp.rooms.invited.is_empty()
        && resp.rooms.left.is_empty()
        && resp.rooms.knocked.is_empty()
        && resp.presence.is_empty()
        && resp.account_data.is_empty()
        && resp.to_device.is_empty()
        && resp.notifications.is_empty();
    if empty && elapsed < SYNC_LONG_POLL / 2 {
        Some(EARLY_EMPTY_FINGERPRINT)
    } else {
        None
    }
}

/// What the loop remembers between rounds to spot an echo.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct EchoState {
    /// Consecutive echo rounds so far (0 = the last round was not an echo).
    pub(crate) count: u32,
    /// Fingerprint of the previous successful round, if it was invite-only.
    pub(crate) fp: Option<u64>,
}

// START_SYNC_ECHO_STEP
/// purpose: Advances the echo counter by one successful round. A round is an
///   echo when it is invite-only and its fingerprint equals the previous
///   round's; anything else resets the counter to 0.
/// input: prev: EchoState; fp: Option<u64> - `round_echo_fingerprint` of the
///   new round.
/// output: EchoState - count = prev.count + 1 on an echo, else 0.
/// sideEffects: none
// END_SYNC_ECHO_STEP
pub(crate) fn echo_step(prev: EchoState, fp: Option<u64>) -> EchoState {
    match (fp, prev.fp) {
        (Some(a), Some(b)) if a == b => EchoState { count: prev.count.saturating_add(1), fp },
        _ => EchoState { count: 0, fp },
    }
}

/// How often an echo round still refreshes the UI's "Synced" stamp: about what
/// a server honouring the 30 s long-poll would give. Shorter under test.
#[cfg(not(test))]
pub(crate) const ECHO_HEARTBEAT: Duration = Duration::from_secs(25);
#[cfg(test)]
pub(crate) const ECHO_HEARTBEAT: Duration = Duration::from_secs(4);

// START_SYNC_ECHO_PUBLISH
/// purpose: Decides whether a successful round publishes its result to the UI.
///   A normal round always does. An echo round carries nothing new, so it does
///   not (no rebuild), except as a heartbeat once ECHO_HEARTBEAT has passed
///   since the last publish, so the chat list's "Synced" stamp (set from the
///   published next_batch) does not freeze against an echoing server.
/// input: echo_round: bool; since_last_publish: Duration.
/// output: bool - true when st.result is to be set.
/// sideEffects: none
// END_SYNC_ECHO_PUBLISH
pub(crate) fn echo_publishes(echo_round: bool, since_last_publish: Duration) -> bool {
    !echo_round || since_last_publish >= ECHO_HEARTBEAT
}

// START_SYNC_ECHO_PACE
/// purpose: The wait before the next /sync request while a server keeps
///   echoing unchanged invites: 0, 0, then a flat 5 s for as long as echo
///   rounds continue, indexed by the consecutive echo count. Flat, not
///   growing: while paced, a real message reaches the app only at the next
///   request, so the cap is the extra latency a user sees. A non-echo round
///   has count 0 and so no wait.
/// input: echo_count: u32 - consecutive echo rounds including this one.
/// output: Duration - wait before the next request.
/// sideEffects: none
// END_SYNC_ECHO_PACE
pub(crate) fn echo_pace_delay(echo_count: u32) -> Duration {
    match echo_count {
        0 | 1 => Duration::ZERO,
        _ => Duration::from_secs(5),
    }
}

// START_SYNC_RESPONSE_SHAPE
/// purpose: One-line summary of what a `/sync` response carried, for the
///   round-end log: counts per section and the event types of the sections
///   that are not room timelines. A loop whose rounds come back at once
///   shows here which section keeps carrying news (no ids, no content).
/// input: resp: &SyncResponse - the round's response.
/// output: String - e.g. `join=1 inv=0 left=0 tl=2 eph=m.receipt todev=0 acct=0 pres=0`.
/// sideEffects: none
// END_SYNC_RESPONSE_SHAPE
pub(crate) fn sync_response_shape(resp: &matrix_sdk::sync::SyncResponse) -> String {
    use std::collections::BTreeMap;
    let mut tl = 0usize;
    let mut eph: BTreeMap<String, usize> = BTreeMap::new();
    let mut room_acct = 0usize;
    for update in resp.rooms.joined.values() {
        tl += update.timeline.events.len();
        room_acct += update.account_data.len();
        for raw in &update.ephemeral {
            let t = raw
                .deserialize_as::<serde_json::Value>()
                .ok()
                .and_then(|v| v.get("type").and_then(|t| t.as_str()).map(str::to_owned))
                .unwrap_or_else(|| "?".to_owned());
            *eph.entry(t).or_default() += 1;
        }
    }
    let list = |m: &BTreeMap<String, usize>| {
        if m.is_empty() {
            "0".to_owned()
        } else {
            m.iter().map(|(k, n)| format!("{k}x{n}")).collect::<Vec<_>>().join("+")
        }
    };
    let mut acct: BTreeMap<String, usize> = BTreeMap::new();
    for raw in &resp.account_data {
        let t = raw
            .deserialize_as::<serde_json::Value>()
            .ok()
            .and_then(|v| v.get("type").and_then(|t| t.as_str()).map(str::to_owned))
            .unwrap_or_else(|| "?".to_owned());
        *acct.entry(t).or_default() += 1;
    }
    format!(
        "join={} inv={} left={} tl={} eph={} room_acct={} todev={} acct={} pres={}",
        resp.rooms.joined.len(),
        resp.rooms.invited.len(),
        resp.rooms.left.len(),
        tl,
        list(&eph),
        room_acct,
        resp.to_device.len(),
        list(&acct),
        resp.presence.len(),
    )
}

// START_CRYPTO_FLUSHER
/// purpose: Sends the pending outgoing E2EE requests (device keys, one-time
///   keys, key queries, key backup) from a background task so a sync round
///   never waits for them. `Client::sync_once` awaits those requests before
///   and after the `/sync` call, each with its own request timeout, which on
///   a slow route held an already-processed room list behind crypto round
///   trips. matrix-sdk's own sliding sync sends them concurrently for the
///   same reason.
/// input: the client.
/// output: none; `kick` returns at once.
/// sideEffects: at most one flush task runs at a time; a kick that arrives
///   while it runs makes it go around once more, so a request produced during
///   a flush is never left waiting for the next round. Dropping the value
///   aborts a running flush, so the value is owned by the client handle
///   (`BareChatClient::crypto_flusher`, see `flusher_for`), never by the
///   sync task: a sync restart aborts that task and must not abort a
///   key upload in flight.
// END_CRYPTO_FLUSHER
pub(crate) struct CryptoFlusher {
    pub(crate) client: Client,
    pub(crate) running: Arc<AtomicBool>,
    pub(crate) rerun: Arc<AtomicBool>,
    pub(crate) handle: Mutex<Option<tokio::task::JoinHandle<()>>>,
}

impl CryptoFlusher {
    pub(crate) fn new(client: Client) -> Self {
        Self {
            client,
            running: Arc::new(AtomicBool::new(false)),
            rerun: Arc::new(AtomicBool::new(false)),
            handle: Mutex::new(None),
        }
    }

    pub(crate) fn kick(&self) {
        self.rerun.store(true, Ordering::SeqCst);
        if self.running.swap(true, Ordering::SeqCst) {
            return;
        }
        let client = self.client.clone();
        let running = self.running.clone();
        let rerun = self.rerun.clone();
        let task = tokio::spawn(async move {
            loop {
                rerun.store(false, Ordering::SeqCst);
                let pass_started = std::time::Instant::now();
                let result = client.send_outgoing_requests().await;
                if let Err(e) = &result {
                    tracing::warn!("crypto-flush: outgoing E2EE requests failed: {e}");
                }
                tracing::info!(
                    "crypto-flush: pass done ok={} ms={}",
                    result.is_ok(),
                    pass_started.elapsed().as_millis()
                );
                if rerun.load(Ordering::SeqCst) {
                    continue;
                }
                running.store(false, Ordering::SeqCst);
                // A kick between the check above and the store saw
                // `running` and returned: take the flag back and go again.
                if rerun.load(Ordering::SeqCst)
                    && running
                        .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                        .is_ok()
                {
                    continue;
                }
                break;
            }
        });
        *self.handle.lock().unwrap_or_else(|p| p.into_inner()) = Some(task);
    }
}

impl Drop for CryptoFlusher {
    fn drop(&mut self) {
        if let Some(task) = self.handle.lock().unwrap_or_else(|p| p.into_inner()).take() {
            task.abort();
        }
    }
}

/// The flusher of this handle's client: the one in `slot` while it still
/// belongs to the same account (user and device), else a fresh one that
/// replaces it (the old one is dropped, which aborts its flush: the client it
/// was sending for is gone). A sync restart on the same client therefore
/// keeps the very same flusher and any flush running in it.
pub(crate) fn flusher_for(slot: &mut Option<Arc<CryptoFlusher>>, client: &Client) -> Arc<CryptoFlusher> {
    if let Some(f) = slot {
        if f.client.user_id() == client.user_id() && f.client.device_id() == client.device_id() {
            return f.clone();
        }
    }
    let f = Arc::new(CryptoFlusher::new(client.clone()));
    *slot = Some(f.clone());
    f
}

// START_SYNC_LOOP_REGISTRY
// purpose: At most ONE background sync loop per client session (user id +
//   device id + store path) in this process, whatever the callers do. Every handle
//   (`BareChatClient`) owns its own `sync_task`, and a restart on the SAME
//   handle aborts the old task; but a second handle for the same session (a
//   caller that opened the store again without destroying the first handle, a
//   second engine in the process) used to keep its own loop running beside the
//   new one, each long-polling /sync and each handing out the same receipts.
// choice: starting while one runs STOPS THE OLD ONE FIRST and waits until it
//   has ended, then starts the new one (not "return the running one"): the
//   results of a loop go to the sync state of ITS handle, and the caller polls
//   the handle it just started on, so keeping the old loop would leave that
//   handle with no loop at all; and a restart is how a stale socket after an
//   Android freeze is dropped.
// sideEffects: the old task is aborted (its in-flight long-poll is dropped
//   with it) and `SyncLoopGuard::drop` marks it ended, then the start goes on.
//   Logs `sync loop start id=N`, `sync loop start: replacing running id=M`
//   (warn) and `sync loop stop id=N reason=...`. No tokens in any line.
// END_SYNC_LOOP_REGISTRY
struct SyncLoopSlot {
    id: u64,
    abort: tokio::task::AbortHandle,
    ended: Arc<(Mutex<bool>, std::sync::Condvar)>,
    reason: Arc<Mutex<&'static str>>,
}

static SYNC_LOOPS: Mutex<std::collections::BTreeMap<String, SyncLoopSlot>> =
    Mutex::new(std::collections::BTreeMap::new());
static SYNC_START_LOCK: Mutex<()> = Mutex::new(());
static NEXT_SYNC_LOOP_ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);

/// Dropped with the loop's future (task end, abort, runtime shutdown): logs the
/// stop, frees the registry slot and wakes whoever waits for the end.
struct SyncLoopGuard {
    key: String,
    id: u64,
    ended: Arc<(Mutex<bool>, std::sync::Condvar)>,
    reason: Arc<Mutex<&'static str>>,
}

// START_SYNC_LOOP_LIVE_COUNT
// purpose: (test builds) how many loop futures of one session are alive, now
//   and at most ever. The mock homeserver cannot measure that: it sees the
//   replaced loop's connection close asynchronously, after the new loop's
//   request may already have arrived.
#[cfg(test)]
pub(crate) static SYNC_LOOP_LIVE: Mutex<std::collections::BTreeMap<String, (usize, usize)>> =
    Mutex::new(std::collections::BTreeMap::new());

#[cfg(test)]
fn count_live_loop(key: &str, born: bool) {
    let mut m = SYNC_LOOP_LIVE.lock().unwrap_or_else(|p| p.into_inner());
    let (now, max) = m.entry(key.to_owned()).or_default();
    if born { *now += 1 } else { *now -= 1 }
    *max = (*max).max(*now);
}
// END_SYNC_LOOP_LIVE_COUNT

impl SyncLoopGuard {
    fn set_reason(&self, why: &'static str) {
        *self.reason.lock().unwrap_or_else(|p| p.into_inner()) = why;
    }
}

impl Drop for SyncLoopGuard {
    fn drop(&mut self) {
        let why = *self.reason.lock().unwrap_or_else(|p| p.into_inner());
        tracing::info!("sync loop stop id={} reason={why}", self.id);
        {
            let mut loops = SYNC_LOOPS.lock().unwrap_or_else(|p| p.into_inner());
            if loops.get(&self.key).map(|s| s.id) == Some(self.id) {
                loops.remove(&self.key);
            }
        }
        #[cfg(test)]
        count_live_loop(&self.key, false);
        let (flag, cv) = &*self.ended;
        *flag.lock().unwrap_or_else(|p| p.into_inner()) = true;
        cv.notify_all();
    }
}

/// How long a start waits for the loop it replaces to end.
const SYNC_LOOP_STOP_WAIT: Duration = Duration::from_secs(5);

/// Stop the running loop of `key`, if any, and wait until it has ended.
fn stop_running_sync_loop(key: &str) {
    let old = {
        let loops = SYNC_LOOPS.lock().unwrap_or_else(|p| p.into_inner());
        loops.get(key).map(|s| (s.id, s.abort.clone(), s.ended.clone(), s.reason.clone()))
    };
    let Some((id, abort, ended, reason)) = old else { return };
    let (flag, cv) = &*ended;
    if *flag.lock().unwrap_or_else(|p| p.into_inner()) { return; }
    tracing::warn!("sync loop start: replacing running id={id}");
    *reason.lock().unwrap_or_else(|p| p.into_inner()) = "replaced";
    abort.abort();
    let done = flag.lock().unwrap_or_else(|p| p.into_inner());
    let (done, _) = cv
        .wait_timeout_while(done, SYNC_LOOP_STOP_WAIT, |d| !*d)
        .unwrap_or_else(|p| p.into_inner());
    if !*done {
        tracing::warn!("sync loop id={id} did not end within {:?} after abort", SYNC_LOOP_STOP_WAIT);
    }
}

/// Start (or restart) the background sync loop. Non-blocking — returns
/// immediately; results are polled via barechat_sync_poll.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_sync_start(handle: *mut BareChatClient, since: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => { set_err(bc, "not logged in"); return -1 } };
    let since_opt = if since.is_null() || ffi_core::cstr_arg!(bc, since).is_empty() {
        None
    } else {
        Some(ffi_core::cstr_arg!(bc, since).to_owned())
    };
    let state = bc.sync.clone();
    // REQ-AUTH-034: progress and probes of THIS handle's account only.
    let account = bc.account.clone();
    spawn_redecrypt_listener(bc, client.clone());
    let redecrypted = bc.redecrypted.clone();
    let unread = bc.unread.clone();
    let crypto_flusher = flusher_for(&mut bc.crypto_flusher, &client);
    // One loop per session in the process: stop the old one (this handle's or
    // another handle's of the same user and device) and wait for its end.
    let _start_guard = SYNC_START_LOCK.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(task) = bc.sync_task.take() { task.abort(); }
    let loop_key = crate::sync_apply::session_key(&client, bc.db_path.as_deref());
    let applied = crate::sync_apply::slot(&loop_key);
    stop_running_sync_loop(&loop_key);
    let loop_id = NEXT_SYNC_LOOP_ID.fetch_add(1, Ordering::SeqCst);
    let loop_ended = Arc::new((Mutex::new(false), std::sync::Condvar::new()));
    let loop_reason: Arc<Mutex<&'static str>> = Arc::new(Mutex::new("aborted"));
    let loop_guard = SyncLoopGuard {
        key: loop_key.clone(),
        id: loop_id,
        ended: loop_ended.clone(),
        reason: loop_reason.clone(),
    };
    #[cfg(test)]
    count_live_loop(&loop_key, true);
    tracing::info!("sync loop start id={loop_id}");
    sync_status_update(&state, |s| s.loop_started());
    let db_path = bc.db_path.clone();
    let store_key = bc.store_key;
    let task = bc.rt.spawn(async move {
        // Before the loop wakes the send queue.
        if let Some(db) = db_path.as_deref() {
            crate::media_reconcile::reconcile(db, store_key.as_ref(), &client).await;
        }
        let loop_guard = loop_guard;
        // REQ-PUSH-008: `Client::latest_events()`'s `listen_to_room` below only
        // ever gets fed real data if the `EventCache` is actually subscribed to
        // sync responses first — matrix-sdk's own doc comment: "Starts
        // subscribing the EventCache to sync responses, if not done before."
        // Nothing in this app ever called this before this fix, so
        // `Room::latest_event()` (and therefore every notification this app
        // shows, for every account) silently never had real data to compute
        // from. Idempotent/cheap to call every time sync (re)starts (e.g. on
        // an account switch, which spawns a fresh sync task on the SAME
        // client) — matrix-sdk's own doc comment guarantees a no-op if
        // already subscribed.
        if let Some(ec) = client.event_cache() { let _ = ec.subscribe_to_room_generic_updates(); }
        // REQ-CHAT-064: reachability probe target for the backoff nudge in
        // the failure path below. Computed once per sync (re)start; a None
        // target (no usable host/port) degrades the wait to a plain sleep.
        let homeserver = client.homeserver().clone();
        let probe_target = homeserver.host_str().is_some().then(|| homeserver.clone());
        let budget = round_budget(homeserver.port_or_known_default());
        let mut next = since_opt;
        // Exponential backoff on failure: 5s → 10s → … → 60s, reset on success.
        let mut delay = Duration::from_secs(5);
        let mut probe_down = false;
        let mut round_no: u64 = 0;
        // True until a round succeeds after a failed round (or at start).
        let mut was_offline = true;
        // The background queue resume of a round after an outage (see
        // resume_send_queue_off_loop).
        let resume_gate = crate::e2ee_guard::QueueResumeGate::default();
        // REQ-CHAT-089: invite-echo pacing state (see echo_step).
        let mut echo = EchoState::default();
        let mut echo_wait = Duration::ZERO;
        let mut last_published = std::time::Instant::now();
        // The way to the server is watched while something waits to be sent;
        // it ends with the loop.
        let link = crate::link_watch::LinkWatch::start(account.clone(), client.clone(), resume_gate.clone());
        let _receipt_rows = crate::unread::ReceiptRows::start(account.clone(), client.clone(), state.clone(), unread.clone());
        loop {
            let settings = round_settings(was_offline, next.as_deref());
            let round_started = std::time::Instant::now();
            let first_round = round_no == 0;
            round_no += 1;
            tracing::info!(
                "sync round start first={first_round} round={round_no} token={}",
                if next.is_some() { "some" } else { "none" }
            );
            // Requests left over from before this round (a fresh login's
            // device keys, a closed client) go out beside the round, not
            // before it.
            crypto_flusher.kick();
            // Hard wallclock bound on the wait for the answer: the long-poll
            // timeout of the request only fires while the connection stays OPEN — on a
            // blackholed route nothing ever answers, and without this bound a
            // single dead round holds the loop past any recovery window.
            startup_progress_update(&account, |p| p.sync_round_started());
            let counts_before = member_count_snapshot(&client);
            // The bound covers the network only: a response being applied is
            // never cut (see sync_apply).
            // A round asked over a way that is gone is not waited for: the
            // next one starts at once and counts as the first after an outage
            // (a response already being applied is kept, see sync_apply).
            let resp = tokio::select! {
                resp = crate::sync_apply::round(&client, &applied, next.as_deref(), settings, budget) => resp,
                _ = link.renewed(round_started) => {
                    tracing::info!("sync round end first={first_round} round={round_no} outcome=link_renewed ms={}", round_started.elapsed().as_millis());
                    was_offline = true;
                    delay = Duration::from_secs(5);
                    continue;
                }
            };
            // START_SYNC_BACKOFF_PROBE_GATE
            // purpose: Whether the round's backoff wait may be cut short by
            //   the reachability probe. Only a round the server never
            //   answered (connect/timeout/reset, blackholed round) may be
            //   nudged — REQ-CHAT-064 is about a route that came back. A
            //   round the server DID answer with a status error (4xx/5xx)
            //   proves the route is already up: probing a live server every
            //   probe cycle would hammer it and skip the backoff the
            //   schedule exists for, so that wait stays a plain sleep.
            //   Defaults to true: a round that timed out inside
            //   SYNC_ROUND_BUDGET never got an answer, which is exactly the
            //   blackhole the nudge exists for.
            // input: transport-failure flag of this round, set in the match.
            // output: none
            // sideEffects: none here; outbound probes only in the wait.
            // END_SYNC_BACKOFF_PROBE_GATE
            let mut server_answered = false;
            let mut payload: Option<String> = None;
            // Rooms whose member list the server must still be asked for; the
            // fetch starts after this round's payload is published.
            let mut recount: Vec<matrix_sdk::ruma::OwnedRoomId> = Vec::new();
            let mut nb: Option<String> = None;
            let mut refill_pending = false;
            let mut echo_round = false;
            // What this round's response held, for the round-end log line:
            // a loop that returns at once every round is explained by this.
            let mut round_shape = String::new();
            // Why a failed round failed (" error_kind=.. error=.."), empty for
            // a round that answered; closes the "outcome=error" gap in the log.
            let mut round_error = String::new();
            let round_outcome = match &resp {
                Ok(Ok(_)) => "ok",
                Ok(Err(_)) => "error",
                Err(_) => "timeout",
            };
            match resp {
                Ok(Ok(resp)) => {
                    round_shape = sync_response_shape(&resp);
                    link.round_answered(round_started);
                    echo = echo_step(echo, round_echo_fingerprint(&resp, round_started.elapsed()));
                    echo_round = echo.count >= 1;
                    // An event the SDK redecrypted since the last rebuild waits in
                    // `redecrypted` for its room to be rebuilt; an echo round
                    // rebuilds nothing, so a room with such an event in this
                    // response is rebuilt (one round, then the buffer is empty).
                    if echo_round {
                        let pending = redecrypted.lock().map(|b| b.iter().any(|(r, _)| {
                            resp.rooms.joined.keys().any(|k| k.as_str() == r)
                        })).unwrap_or(false);
                        if pending { echo_round = false; }
                    }
                    echo_wait = echo_pace_delay(echo.count);
                    delay = Duration::from_secs(5);
                    let now_ms = unix_ms_now();
                    session_event(&account, crate::session_model::SessionEvent::SyncOk { now_ms, rooms_count: resp.rooms.joined.len() as u32 });
                    sync_status_update(&state, |s| s.round_ok(now_ms));
                    // The measured network state the send waits read: an
                    // answered round proves the network is back.
                    account.network.set(false);
                    startup_progress_update(&account, |p| { p.first_sync_done(); p.sync_round_ok(); });
                    // REQ-E2EE-003: keep the one-time-key pool refilled on
                    // every successful sync round (see refill_own_one_time_keys'
                    // own doc comment; the background loop is the app's steady
                    // state, so this is where a long-lived session heals its
                    // pool).
                    // It runs after the payload is published (below): its
                    // /keys/upload poll has its own network timeout and must
                    // not hold the room list.
                    refill_pending = true;
                    nb = Some(resp.next_batch.clone());
                    // The response may have produced new crypto requests
                    // (key queries for new devices, key backup).
                    crypto_flusher.kick();
                    // REQ-CHAT-064 fix: a successful sync tick is this app's
                    // own "we're online" signal. matrix-sdk's SendQueue does
                    // NOT auto-detect reconnection on its own — its own doc
                    // comment: a room whose queue disabled itself after a
                    // send error "must be manually re-enabled by the
                    // caller (e.g. after network is back)". Without this,
                    // a message queued while offline would stay wedged
                    // forever even once connectivity returned, reproducing
                    // exactly the "resend never happens" half of REQ-CHAT-064.
                    // `SendQueue::set_enabled(true)` is cheap and idempotent
                    // when already enabled (matrix-sdk-0.18.0
                    // send_queue/mod.rs: re-enables every known room's local
                    // queue and reloads any room with unsent requests from
                    // the persisted store), so calling it on every tick is
                    // safe.
                    // After a failed round (or at the first round, when the
                    // queue may hold requests persisted by an earlier run) the
                    // recipients' devices are re-asked before the queue
                    // encrypts anything: see e2ee_guard::enable_send_queue.
                    crate::e2ee_guard::resume_send_queue_off_loop(&account, &client, &mut was_offline, &resume_gate).await;
                    let mut rooms: Vec<serde_json::Value> = Vec::new();
                    // An echoed receipt-only update is not rebuilt either.
                    for (room_id, update) in resp.rooms.joined.iter().filter(|_| !echo_round) {
                        if let Some(room) = client.get_room(room_id) {
                            // REQ-PUSH-008: matrix-sdk 0.18's `Room::latest_event()` (read
                            // inside `room_to_json_async` below, and the sole source of
                            // `BCRoom.latestEvent` on the Dart side, which
                            // SyncUseCase._poll's entire notification-triggering logic
                            // gates on) is LAZY — it stays `LatestEventValue::None`
                            // forever unless `Client::latest_events().listen_to_room(...)`
                            // has been called for that room at least once (see
                            // matrix-sdk's own `latest_events` module doc comment: "until
                            // `listen_to_room` is called... no latest event will ever be
                            // computed"). Nothing here ever called it before this fix — a
                            // real, pre-existing gap discovered while verifying
                            // REQ-PUSH-008's background-account sync path live against a
                            // real homeserver (a fake/mocked backend in the Dart unit
                            // tests, and tool/e2e_server_check.dart's raw-FFI-only checks,
                            // both bypass this Dart-level notification gate entirely, so
                            // neither ever exercised it). Idempotent and cheap once a room
                            // is already registered — safe to call on every poll.
                            if let Some(le) = client.latest_events().await { let _ = le.listen_to_room(&room_id).await; }
                            let mut room_json = joined_room_json_async(&account, &client, &room, update, counts_before.get(room_id).copied()).await;
                            if crate::room_json::member_fetch_wanted(&room, update, &room_json) { recount.push(room_id.clone()); }
                            room_json["membership"] = serde_json::json!("join");
                            if let Some(flag) = room_encrypted_nonblocking(&account, &client, &room) {
                                room_json["is_encrypted"] = serde_json::json!(flag);
                            }
                            let typing_ids = typing_user_ids_excluding_self(
                                update.ephemeral.iter().filter_map(|raw| raw.deserialize_as::<serde_json::Value>().ok()),
                                client.user_id().map(|u| u.as_str()),
                            );
                            room_json["typing_user_ids"] = serde_json::json!(typing_ids);
                            let mut new_events_json: Vec<serde_json::Value> =
                                update.timeline.events.iter().filter_map(timeline_event_to_json).collect();
                            drain_redecrypted(&redecrypted, room_id.as_str(), &mut new_events_json);
                            crate::timeline_view::tag_room_events(&account, room_id.as_str(), &mut new_events_json);
                            // REQ-PUSH-008: `listen_to_room` above reliably seeds
                            // `latest_event` ONCE (via matrix-sdk's own "was None,
                            // recompute now" catch-up path), but was observed live
                            // (against a real homeserver, two concurrently-syncing
                            // accounts) to then get stuck on that first value —
                            // matrix-sdk's reactive recomputation on later
                            // `sync_once()` rounds did not reliably fire again in
                            // this app's manual poll-loop usage pattern. Rather than
                            // depend further on that internal, event-driven
                            // mechanism, fall back to whatever this poll's OWN
                            // timeline delta actually contains (already proven
                            // reliable — it's the same data `new_events` below is
                            // built from) whenever it's at least as fresh as
                            // `room.latest_event()`'s value, so a genuinely new
                            // message is never silently missed by the one field
                            // SyncUseCase._poll()'s entire notification-triggering
                            // logic (and the chat list's own preview text,
                            // chat_list_item.dart) actually reads.
                            let ignored = crate::social::ignored_user_ids(&account, &client).await;
                            let preview_events = crate::room_json::preview_events_without_ignored(
                                &new_events_json, &ignored,
                            );
                            let preview_events = crate::room_json::preview_events_of_room(
                                preview_events,
                                room.encryption_state().is_encrypted(),
                            );
                            if let Some(last) = preview_event_from_delta(&preview_events) {
                                let last_ts = last.get("origin_server_ts").and_then(|t| t.as_u64()).unwrap_or(0);
                                let existing_ts = room_json.get("latest_event_time").and_then(|t| t.as_u64()).unwrap_or(0);
                                if last_ts >= existing_ts {
                                    room_json["latest_event"] = preview_event_value(&last);
                                    room_json["latest_event_time"] = serde_json::json!(last_ts);
                                }
                            }
                            room_json["new_events"] = serde_json::json!(new_events_json);
                            // Merge into the core store WITHOUT the 0/0 fallback: the
                            // production loop never had it (barechat_sync only).
                            finish_unread(&unread, room_id.as_str(), &mut room_json, &new_events_json, "", false);

                            // The server says "this timeline is a tail, the rest
                            // starts at prev_batch" — and that pair was being
                            // dropped here, so the Dart side could never tell a
                            // capped sync from a complete one and the room
                            // showed the tail as if it were the whole history.
                            // matrix-sdk already parsed both off the sync
                            // response; they just never left this function.
                            room_json["limited"] = serde_json::json!(update.timeline.limited);
                            room_json["prev_batch"] = match &update.timeline.prev_batch {
                                Some(token) => serde_json::json!(token),
                                None => serde_json::Value::Null,
                            };
                            rooms.push(room_json);
                        }
                    }
                    // An echoed unchanged invite is not rebuilt (nothing new for Dart).
                    for (room_id, _update) in resp.rooms.invited.iter().filter(|_| !echo_round) {
                        if let Some(room) = client.get_room(room_id) {
                            let mut room_json = room_to_json_async(&account, &client, &room).await;
                            room_json["membership"] = serde_json::json!("invite");
                            rooms.push(room_json);
                        }
                    }
                    for (room_id, _update) in &resp.rooms.left {
                        evict_unread(&unread, room_id.as_str());
                        if let Some(room) = client.get_room(room_id) {
                            let mut room_json = room_to_json_async(&account, &client, &room).await;
                            room_json["membership"] = serde_json::json!("leave");
                            rooms.push(room_json);
                        }
                    }
                    // The core's chat list takes the same rows Dart merges (one tick, once).
                    account.feed_chat_list(client.user_id().map(|u| u.as_str()), &rooms, false);
                    crate::chat_list_hydrate::spawn_hydration(&tokio::runtime::Handle::current(), account.clone(), client.clone());
                    payload = Some(serde_json::json!({
                        "next_batch": resp.next_batch,
                        "rooms": rooms,
                    }).to_string());
                }
                Ok(Err(e)) => {
                    // REQ-CHAT-064: the server DID answer this round — the
                    // route is up, so the backoff holds and the probe must
                    // not cut it (see the probe gate above).
                    server_answered = e.as_ruma_api_error().is_some();
                    {
                        let mut st = state.lock().unwrap();
                        st.error = Some(e.to_string());
                        let wp = st.wake_port;
                        drop(st);
                        post_dart_signal(wp);
                    }
                    let err_kind = classify_sync_error(e.client_api_error_kind(), server_answered);
                    // Only a round the server never answered means the network
                    // is down; a server or auth answer proves it is up. The send
                    // waits read this to answer Queued at once while offline.
                    account.network.set(err_kind == SyncErrorKind::Network);
                    round_error = sync_error_log_suffix(err_kind, &e.to_string());
                    // The session model decides whether the session is over
                    // (hard or soft unknown token): then the loop stops.
                    let status = e.as_client_api_error().map(|c| c.status_code.as_u16());
                    let ended = session_sync_failed(
                        &account,
                        sync_failure_of(e.client_api_error_kind(), status, server_answered),
                        unix_ms_now(),
                    );
                    sync_status_update(&state, |s| s.round_failed(err_kind));
                    startup_progress_update(&account, |p| p.sync_round_failed(&e.to_string()));
                    was_offline = true;
                    client.doubt_device_lists();
                    if ended {
                        tracing::info!(
                            "sync round end first={first_round} round={round_no} outcome=session_ended ms={}",
                            round_started.elapsed().as_millis()
                        );
                        // The server revoked the token (hard, or soft: a new
                        // sign-in is needed either way): stop retrying. Only a
                        // hard end raises the legacy flag Dart reads through
                        // barechat_session_ended and marks the startup progress;
                        // a soft logout keeps the account.
                        if session_is_hard_ended(&account) {
                            startup_progress_update(&account, |p| p.sync_session_ended());
                        }
                        let wp = { let st = state.lock().unwrap(); st.wake_port };
                        post_dart_signal(wp);
                        loop_guard.set_reason("session_ended");
                        break;
                    }
                }
                Err(_elapsed) => {
                    // REQ-CHAT-064: the round outlived SYNC_ROUND_BUDGET — the
                    // route is blackholed (the long-poll timeout inside
                    // sync_once only runs while the connection is open).
                    // Report offline like any failed round; the backoff path
                    // below and its reachability probe take it from here.
                    {
                        let mut st = state.lock().unwrap();
                        st.error =
                            Some("sync round timed out; network unreachable".to_string());
                        let wp = st.wake_port;
                        drop(st);
                        post_dart_signal(wp);
                    }
                    round_error = sync_error_log_suffix(SyncErrorKind::Network, "sync round timed out; network unreachable");
                    session_event(&account, crate::session_model::SessionEvent::SyncError { now_ms: unix_ms_now(), failure: crate::session_model::SyncFailure::Timeout });
                    sync_status_update(&state, |s| s.round_failed(SyncErrorKind::Network));
                    account.network.set(true);
                    was_offline = true;
                    client.doubt_device_lists();
                    startup_progress_update(&account, |p| p.sync_round_failed("sync round timed out; network unreachable"));
                }
            }
            if let (Some(p), Some(n)) = (payload, nb) {
                next = Some(n.clone());
                tracing::info!(
                    "sync round end first={first_round} round={round_no} outcome={round_outcome} ms={} shape={round_shape} echo={} pace_ms={}",
                    round_started.elapsed().as_millis(),
                    echo.count,
                    echo_wait.as_millis()
                );
                {
                    let mut st = state.lock().unwrap();
                    // REQ-CHAT-089: an echo round carries nothing new; keep the
                    // slot as is (no UI rebuild) but still advance next_batch.
                    // Every ECHO_HEARTBEAT it publishes the payload anyway
                    // (invites are not rebuilt in an echo round, so it holds
                    // only next_batch and the empty rooms) so "Synced" stays
                    // fresh. A still-undrained slot is never overwritten.
                    let mut did_publish = false;
                    if echo_publishes(echo_round, last_published.elapsed())
                        && (!echo_round || st.result.is_none())
                    {
                        // REQ-CHAT-091: an undrained slot of an earlier round is
                        // merged, never overwritten, so its new_events survive.
                        st.result = Some(match st.result.take() {
                            Some(old) => merge_sync_payload(&old, &p),
                            None => p,
                        });
                        last_published = std::time::Instant::now();
                        did_publish = true;
                    }
                    st.next_batch = Some(n);
                    crate::sync_apply::published(&applied);
                    let wp = st.wake_port;
                    drop(st);
                    if did_publish { post_dart_signal(wp); }
                }
                for id in recount.drain(..) {
                    spawn_member_recount(account.clone(), client.clone(), id, Some(state.clone()), Some(unread.clone()));
                }
                if echo_round {
                    // Stop/logout abort this task, which ends the sleep too.
                    tokio::time::sleep(echo_wait).await;
                    continue;
                }
                // Success: the long-poll above already waited for events on
                // the server, so go straight to the next one — no sleep. The
                // result slot holds ONE payload, so before overwriting it
                // let the consumer (barechat_sync_poll) take this one, but
                // for at most 5s. That keeps new_events from being lost when
                // two responses arrive within one Dart poll interval, and
                // bounds the request rate if a server ever answers
                // instantly.
                wait_slot_drained(&state, SLOT_DRAIN_WAIT).await;
                if refill_pending {
                    // Keys first, as before: the flush above may still be
                    // uploading this device's keys, and the refill polls the
                    // same endpoint. Calls are serialised inside the SDK.
                    let _ = client.send_outgoing_requests().await;
                    refill_own_one_time_keys(&client).await;
                }
            } else {
                tracing::info!(
                    "sync round end first={first_round} round={round_no} outcome={round_outcome} ms={}{round_error}",
                    round_started.elapsed().as_millis()
                );
                // Failure: back off 5s -> 10s -> ... -> 60s, but cut the sleep
                // the moment the homeserver answers a TCP connection again —
                // only after a round that died without an answer
                // (REQ-CHAT-064: connectivity coming back must not wait out
                // the whole backoff before the next round even starts; a
                // status error already proves the route is up, so the
                // backoff holds — see the probe gate above).
                #[cfg(test)]
                if let Some(port) = homeserver.port_or_known_default() {
                    BACKOFF_WAITS.lock().unwrap().entry(port).or_insert((0, 0)).1 += 1;
                }
                // Nobody answered: the pooled connections are as suspect as
                // the one that failed, the next request takes a new one.
                // The first such round of a streak is itself the "silent"
                // half of the transition the probe waits for.
                if !server_answered {
                    crate::link_watch::drop_pooled(&client);
                    probe_down |= delay == Duration::from_secs(5);
                }
                // While something waits to be sent the link watch probes the
                // server itself: one prober, not two.
                let target = if link.watching() { &None } else { &probe_target };
                tokio::select! {
                    _ = failed_round_wait(delay, target, server_answered, &mut probe_down) => {
                        delay = next_backoff_delay(delay);
                    }
                    _ = link.renewed(round_started) => delay = Duration::from_secs(5),
                }
            }
        }
    });
    SYNC_LOOPS.lock().unwrap_or_else(|p| p.into_inner()).insert(
        loop_key,
        SyncLoopSlot { id: loop_id, abort: task.abort_handle(), ended: loop_ended, reason: loop_reason },
    );
    bc.sync_task = Some(task);
    0
}

/// Register a Dart NativePort to be signaled when sync has a result/error ready.
/// Pass port=0 to clear. Thread-safe; signal is an int64 Dart message.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_sync_register_wake(handle: *mut BareChatClient, port: i64) -> i32 {
    let bc = handle_mut!(handle, -1);
    let mut st = match bc.sync.lock() { Ok(s) => s, Err(_) => return -1 };
    st.wake_port = port;
    // If something is already ready, wake immediately so Dart doesn't miss it.
    let ready = st.result.is_some() || st.error.is_some();
    drop(st);
    if ready && port != 0 { post_dart_signal(port); }
    0
}

/// Poll the background sync loop. Returns JSON, or empty string if no result
/// is ready yet. The result slot is cleared after reading.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_sync_poll(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    // UI-isolate read: never wait for the sync task's lock. Busy -> "{}" (nothing
    // yet); the slot keeps its payload for the next poll.
    let mut st = match bc.sync.try_lock() {
        Ok(s) => s,
        Err(std::sync::TryLockError::WouldBlock) => return to_c_string("{}"),
        Err(std::sync::TryLockError::Poisoned(_)) => return to_c_string(r#"{"error":"sync lock poisoned"}"#),
    };
    if let Some(e) = st.error.take() {
        return to_c_string(&error_payload(&e));
    }
    match st.result.take() {
        Some(p) => to_c_string(&p),
        None => to_c_string("{}"),
    }
}

/// The longest a finished round waits for the UI to take the payload slot.
pub(crate) const SLOT_DRAIN_WAIT: Duration = Duration::from_secs(5);

/// Waits until the UI has taken the payload slot (`result` is None), but at
/// most `limit` of REAL elapsed time. The limit is measured on the clock, not
/// by summing the nominal 50 ms sleeps: on a loaded host each sleep returns
/// late, and a sum of nominal lengths would stretch the wait several times.
pub(crate) async fn wait_slot_drained(state: &Mutex<SyncState>, limit: Duration) {
    let started = tokio::time::Instant::now();
    while started.elapsed() < limit && state.lock().unwrap().result.is_some() {
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}

// START_SYNC_BACKOFF_NUDGE_TEST
/// purpose: Pin the two behaviors that make the sync loop recover promptly
///   after connectivity returns: the backoff schedule, and the reachability
///   probe that cuts the backoff sleep. Loopback-only: a listening socket
///   stands in for the homeserver and a refused loopback port for a dead
///   route, so the tests prove the real timing properties without any
///   network or server.
/// input: none
/// output: none
/// sideEffects: binds a loopback listener in one test.
// END_SYNC_BACKOFF_NUDGE_TEST
#[cfg(test)]
mod sync_backoff_nudge_tests {
    use super::*;

    #[test]
    fn backoff_schedule_doubles_and_caps_at_60s() {
        let mut d = Duration::from_secs(5);
        for expected_secs in [10u64, 20, 40, 60, 60, 60] {
            d = next_backoff_delay(d);
            assert_eq!(d, Duration::from_secs(expected_secs));
        }
    }

    #[test]
    fn round_budget_exceeds_server_long_poll() {
        // A healthy round must never trip SYNC_ROUND_BUDGET: the server may
        // hold the long-poll open for SYNC_LONG_POLL, plus TLS and a slow
        // round trip on top. This lock fails loudly if anyone shrinks either
        // constant into an overlap.
        assert!(SYNC_ROUND_BUDGET >= SYNC_LONG_POLL + Duration::from_secs(15));
    }

    /// A server on loopback that answers every request with 200.
    async fn answering() -> Option<reqwest::Url> {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else { return };
                let _ = sock.read(&mut [0u8; 4096]).await;
                let _ = sock.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}").await;
            }
        });
        Some(format!("http://{addr}").parse().unwrap())
    }

    /// Connections are accepted and nothing ever comes back (a stuck proxy):
    /// that is not "the server is there".
    #[tokio::test]
    async fn an_accepted_connection_without_an_answer_does_not_end_the_wait() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let target = Some(format!("http://{}", listener.local_addr().unwrap()).parse().unwrap());
        let started = std::time::Instant::now();
        let nudged =
            wait_backoff_with_reachability_probe(Duration::from_secs(3), &target, &mut true).await;
        assert!(!nudged, "a TCP connect alone ended the wait");
        assert!(started.elapsed() >= Duration::from_secs(3));
    }

    #[tokio::test]
    async fn probe_cuts_backoff_sleep_when_homeserver_answers() {
        let target = answering().await;
        let started = std::time::Instant::now();
        let nudged =
            wait_backoff_with_reachability_probe(Duration::from_secs(30), &target, &mut true).await;
        assert!(nudged, "a listening homeserver must nudge the wait");
        // The whole point: the wait did NOT run out its full 30s delay.
        assert!(
            started.elapsed() < Duration::from_secs(5),
            "probe must cut the sleep, took {:?}",
            started.elapsed()
        );
    }

    #[tokio::test]
    async fn probe_sleeps_full_delay_when_homeserver_refuses() {
        // Loopback port 1: nothing listens there, the kernel refuses the
        // connect immediately — the deterministic stand-in for a route that
        // is up but the server absent.
        let target = Some("http://127.0.0.1:1".parse().unwrap());
        let started = std::time::Instant::now();
        let nudged =
            wait_backoff_with_reachability_probe(Duration::from_millis(300), &target, &mut false).await;
        assert!(!nudged, "a refused port must not count as reachable");
        assert!(
            started.elapsed() >= Duration::from_millis(300),
            "wait must not return before its delay, took {:?}",
            started.elapsed()
        );
    }

    #[tokio::test]
    async fn probe_wakes_only_on_unreachable_to_reachable_transition() {
        let target = answering().await;
        // Reachable all along (never seen down): no early wake, full delay.
        let started = std::time::Instant::now();
        let mut down = false;
        let nudged =
            wait_backoff_with_reachability_probe(Duration::from_millis(500), &target, &mut down).await;
        assert!(!nudged);
        assert!(started.elapsed() >= Duration::from_millis(500));
    }

    /// A proxy that answers every request with 502 text/html: the sync loop
    /// must keep its backoff, not spin.
    #[tokio::test]
    async fn sync_against_502_html_proxy_does_not_hot_loop() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else { return };
                tokio::spawn(async move {
                    let mut buf = [0u8; 4096];
                    let _ = sock.read(&mut buf).await;
                    let body = "<html>Bad Gateway</html>";
                    let resp = format!(
                        "HTTP/1.1 502 Bad Gateway\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                });
            }
        });
        let client = matrix_sdk::Client::builder()
            .homeserver_url(format!("http://{addr}"))
            .request_config(matrix_sdk::config::RequestConfig::new().disable_retry())
            .build()
            .await
            .unwrap();
        let target = Some(format!("http://{addr}").parse().unwrap());
        let mut delay = Duration::from_secs(5);
        let mut probe_down = false;
        let mut rounds = 0u32;
        let started = std::time::Instant::now();
        while started.elapsed() < Duration::from_secs(10) {
            let resp = tokio::time::timeout(
                Duration::from_secs(5),
                client.sync_once(sync_settings_for(None)),
            )
            .await;
            let Ok(Err(e)) = resp else { panic!("expected an HTTP error round, got {resp:?}") };
            rounds += 1;
            let answered = e.as_ruma_api_error().is_some();
            let remaining = Duration::from_secs(10).saturating_sub(started.elapsed());
            let _ = tokio::time::timeout(
                remaining,
                failed_round_wait(delay, &target, answered, &mut probe_down),
            )
            .await;
            delay = next_backoff_delay(delay);
        }
        assert!(rounds <= 3, "502 html proxy drove {rounds} sync rounds in 10s");
    }

    #[tokio::test]
    async fn probe_without_target_is_a_plain_sleep() {
        let started = std::time::Instant::now();
        let nudged =
            wait_backoff_with_reachability_probe(Duration::from_millis(100), &None, &mut false).await;
        assert!(!nudged);
        assert!(started.elapsed() >= Duration::from_millis(100));
    }
}

// ──────────────── generic async job poll ────────────────

/// Register a Dart NativePort to be signaled when a job slot finishes.
/// Pass port=0 to clear. If the job is already finished, signals immediately.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_job_register_wake(handle: *mut BareChatClient, op: *const c_char, port: i64) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let slot = match bc.jobs.lock() {
        Ok(jobs) => jobs.get(&op_name).map(|s| s.state.clone()),
        Err(_) => return -1,
    };
    let Some(state) = slot else { return -1; };
    let mut st = match state.lock() { Ok(s) => s, Err(_) => return -1 };
    st.wake_port = port;
    let ready = st.error.is_some() || st.result.is_some();
    drop(st);
    if ready && port != 0 { post_dart_signal(port); }
    0
}

/// Poll the result of a background async job started via spawn_async_job.
/// Returns the JSON result, or `{"error":"..."}` on failure, or `{}` while
/// the job is still running. The result or error is taken (moved out of the job
/// state) by the first poll that sees it, so a second poll of the same op gives
/// `{}` again. A fixed-name slot stays in `bc.jobs` until a new job with the
/// same op name replaces it; a per-call slot (a name with ':') is removed as soon
/// as its result or error is read, so a later poll of it gives
/// `{"error":"no such job"}`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_job_poll(handle: *mut BareChatClient, op: *const c_char) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let slot = match bc.jobs.lock() {
        Ok(jobs) => jobs.get(&op_name).map(|s| s.state.clone()),
        Err(_) => return to_c_string(r#"{"error":"jobs lock poisoned"}"#),
    };
    let Some(state) = slot else {
        return to_c_string(r#"{"error":"no such job"}"#);
    };
    let mut st = match state.lock() {
        Ok(s) => s,
        Err(_) => return to_c_string(r#"{"error":"job state poisoned"}"#),
    };
    let finished = st.error.is_some() || st.result.is_some();
    if finished && is_per_call_slot(&op_name) {
        // A per-call slot (`messages:7`, `redact:3`) is read once; drop it so
        // the jobs map does not grow by one entry per call.
        drop_finished_slot(bc, &op_name);
    }
    if let Some(e) = st.error.take() {
        // serde_json-encoded (not the naive `format!` this used before) so an
        // error message containing a literal quote or backslash — e.g.
        // describe_build_error's TLS/discovery diagnostics (REQ-AUTH-008/018),
        // which concatenate a whole std::error::Error::source() chain —
        // can't produce invalid JSON that jsonDecode() chokes on.
        return to_c_string(&error_payload(&e));
    }
    match st.result.take() {
        Some(p) => to_c_string(&p),
        None => to_c_string("{}"),
    }
}

/// purpose: The single rule for which job slots are private to one call: a name
///   with a ':' (`messages:7`, `redact:3`, built by the Dart side's one slot-id
///   helper). Such a slot is dropped once its result has been read.
/// input: op: &str - the job slot name.
/// output: bool - true when the slot belongs to one call only.
/// sideEffects: none.
pub(crate) fn is_per_call_slot(op: &str) -> bool {
    op.contains(':')
}

/// purpose: Remove the job slot `op` from the client's job map (a finished
///   per-call slot whose result has been read). The poller still holds the
///   slot's state `Arc`, so its already-taken result stays readable for it.
/// input: bc: &BareChatClient; op: &str - the slot name.
/// output: none.
/// sideEffects: removes one entry from `bc.jobs`.
pub(crate) fn drop_finished_slot(bc: &BareChatClient, op: &str) {
    if let Ok(mut jobs) = bc.jobs.lock() {
        jobs.remove(op);
    }
}

#[cfg(test)]
#[path = "tests_sync_echo_pacing.rs"]
mod tests_sync_echo_pacing;

#[cfg(test)]
#[path = "tests_sync_slot_merge.rs"]
mod tests_sync_slot_merge;

#[cfg(test)]
mod sync_response_shape_tests {
    use super::*;
    use matrix_sdk::sync::{JoinedRoomUpdate, SyncResponse};

    fn empty() -> SyncResponse {
        SyncResponse {
            next_batch: "s1".to_owned(),
            rooms: Default::default(),
            presence: Vec::new(),
            account_data: Vec::new(),
            to_device: Vec::new(),
            notifications: Default::default(),
        }
    }

    #[test]
    fn empty_response_reads_all_zero() {
        assert_eq!(
            sync_response_shape(&empty()),
            "join=0 inv=0 left=0 tl=0 eph=0 room_acct=0 todev=0 acct=0 pres=0"
        );
    }

    #[test]
    fn ephemeral_types_and_room_counts_show() {
        let mut resp = empty();
        let mut upd = JoinedRoomUpdate::default();
        let raw: matrix_sdk::ruma::serde::Raw<matrix_sdk::ruma::events::AnySyncEphemeralRoomEvent> =
            serde_json::from_str(r#"{"type":"m.receipt","content":{}}"#).unwrap();
        upd.ephemeral.push(raw);
        let rid = matrix_sdk::ruma::room_id!("!a:localhost").to_owned();
        resp.rooms.joined.insert(rid, upd);
        assert_eq!(
            sync_response_shape(&resp),
            "join=1 inv=0 left=0 tl=0 eph=m.receiptx1 room_acct=0 todev=0 acct=0 pres=0"
        );
    }
}

#[cfg(test)]
mod slot_drain_wait_tests {
    use super::*;

    /// A host so loaded that every timer wake-up is late: another task on the
    /// same single thread blocks it for 200 ms at a time. The wait must still
    /// end after `limit` of real time (here 1 s), not after limit/50ms wake-ups.
    #[tokio::test(flavor = "current_thread")]
    async fn slot_wait_counts_real_time_on_a_loaded_runtime() {
        let state = Mutex::new(SyncState {
            next_batch: None,
            result: Some("undrained".to_owned()),
            error: None,
            status: Default::default(),
            wake_port: 0,
        });
        let hog = tokio::spawn(async {
            loop {
                std::thread::sleep(Duration::from_millis(200));
                tokio::task::yield_now().await;
            }
        });
        let started = std::time::Instant::now();
        wait_slot_drained(&state, Duration::from_secs(1)).await;
        let took = started.elapsed();
        hog.abort();
        assert!(took >= Duration::from_secs(1), "must wait the full limit when nobody drains: {took:?}");
        assert!(took < Duration::from_millis(2500), "a 1 s wait took {took:?} on a loaded runtime: late wake-ups were counted as 50 ms each");
    }

    /// A drained slot ends the wait at once.
    #[tokio::test(flavor = "current_thread")]
    async fn slot_wait_returns_when_the_slot_is_empty() {
        let state = Mutex::new(SyncState {
            next_batch: None, result: None, error: None, status: Default::default(), wake_port: 0,
        });
        let started = std::time::Instant::now();
        wait_slot_drained(&state, Duration::from_secs(5)).await;
        assert!(started.elapsed() < Duration::from_millis(500));
    }
}
