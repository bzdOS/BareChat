// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── rooms ────────────────

/// purpose: Maximum number of rooms whose list entry is built at once.
pub(crate) const ROOM_LIST_CONCURRENCY: usize = 8;

/// purpose: Run `f` over `items` with at most `limit` futures in flight at
/// once; results come back in the order of `items`.
pub(crate) async fn map_bounded<'a, T, R, F, Fut>(items: &'a [T], limit: usize, f: F) -> Vec<R>
where
    F: Fn(&'a T) -> Fut,
    Fut: std::future::Future<Output = R>,
{
    use futures_util::StreamExt;
    futures_util::stream::iter(items.iter().map(f)).buffered(limit.max(1)).collect().await
}

#[cfg(test)]
mod map_bounded_tests {
    use super::map_bounded;
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[tokio::test]
    async fn runs_in_parallel_up_to_the_limit_and_keeps_order() {
        let (now, peak) = (AtomicUsize::new(0), AtomicUsize::new(0));
        let items: Vec<u32> = (0..40).collect();
        let out = map_bounded(&items, 8, |i| {
            let (now, peak) = (&now, &peak);
            async move {
                let n = now.fetch_add(1, Ordering::SeqCst) + 1;
                peak.fetch_max(n, Ordering::SeqCst);
                tokio::time::sleep(std::time::Duration::from_millis(5)).await;
                now.fetch_sub(1, Ordering::SeqCst);
                *i * 2
            }
        }).await;
        assert_eq!(out, (0..40).map(|i| i * 2).collect::<Vec<_>>(), "order of the input is kept");
        assert_eq!(peak.load(Ordering::SeqCst), 8, "exactly the cap runs at once, not one by one and not more");
    }

    #[tokio::test]
    async fn limit_one_is_sequential_and_zero_does_not_hang() {
        let (now, peak) = (AtomicUsize::new(0), AtomicUsize::new(0));
        let items = [1u8, 2, 3];
        let out = map_bounded(&items, 0, |i| {
            let (now, peak) = (&now, &peak);
            async move {
                let n = now.fetch_add(1, Ordering::SeqCst) + 1;
                peak.fetch_max(n, Ordering::SeqCst);
                tokio::task::yield_now().await;
                now.fetch_sub(1, Ordering::SeqCst);
                *i
            }
        }).await;
        assert_eq!(out, vec![1, 2, 3]);
        assert_eq!(peak.load(Ordering::SeqCst), 1);
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_rooms(handle: *const BareChatClient) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    match &bc.client {
        Some(client) => {
            let joined = client.joined_rooms();
            let rooms: Vec<serde_json::Value> = bc.rt.block_on(async {
                // Bounded parallelism, list order kept. The list is what the
                // device has saved: no row waits for the server.
                let mut out = map_bounded(&joined, ROOM_LIST_CONCURRENCY, |r| room_row_from_store(&bc.account, client, r)).await;
                for (j, r) in out.iter_mut().zip(&joined) {
                    seed_unread(&bc.unread, r.room_id().as_str(), j);
                }
                out
            });
            // The snapshot seeds the core's chat list (unknown rooms only).
            bc.account.feed_chat_list(client.user_id().map(|u| u.as_str()), &rooms, true);
            crate::chat_list_hydrate::spawn_hydration(bc.rt.handle(), bc.account.clone(), client.clone());
            // What the server says about a space's children follows the list.
            let _rt = bc.rt.enter();
            for (row, room) in rooms.iter().zip(&joined) {
                if row["is_space"] == true {
                    crate::sync_loop::spawn_row_refresh(bc.account.clone(), client.clone(), room.clone(), bc.sync.clone(), bc.unread.clone());
                }
            }
            to_c_string(&serde_json::to_string(&rooms).unwrap_or_default())
        }
        None => to_c_string("[]"),
    }
}

// START_BARECHAT_CHAT_LIST_STATE
/// purpose: The chat list this account shows, ready-made: sections (invites,
///   favourites, active, inactive), preview kinds, badge counts, built from the
///   rows the sync ticks and `barechat_get_rooms` fed the core's model.
/// input: `config_json`: a ChatListConfig (every key optional; empty = default).
/// output: `{"ok":true,"rev":N,"state":{...}}` or `{"ok":false,"error":"..."}`.
/// sideEffects: remembers the answer; the list is built again only when the
///   model's `rev` or the config changed, or the clock moved by
///   [`crate::chat_list::LastAnswer::MAX_AGE_MS`].
/// Never waits for the model: locked (a sync worker is feeding it) -> the last
/// answer for this config, else `{"ok":false,"error":"busy"}`.
// END_BARECHAT_CHAT_LIST_STATE
#[unsafe(no_mangle)]
pub extern "C" fn barechat_chat_list_state(handle: *const BareChatClient, config_json: *const c_char) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let cfg = ffi_core::cstr_arg!(config_json).to_owned();
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let m = match bc.account.chat_list.try_lock() {
        Ok(m) => Some(m),
        Err(std::sync::TryLockError::Poisoned(p)) => Some(p.into_inner()),
        Err(std::sync::TryLockError::WouldBlock) => None,
    };
    let last = || bc.account.chat_list_last.lock().unwrap_or_else(|p| p.into_inner());
    // Copying the answer out happens with no lock held.
    let kept = |holds: &dyn Fn(&crate::chat_list::LastAnswer) -> bool| {
        last().as_ref().filter(|a| holds(a)).map(|a| a.json.clone())
    };
    let Some(m) = m else {
        return match kept(&|a| a.cfg == cfg) {
            Some(json) => to_c_string(&json),
            None => err_json("busy"),
        };
    };
    let rev = m.rev;
    if let Some(json) = kept(&|a| a.holds(&cfg, rev, now_ms)) {
        drop(m);
        return to_c_string(&json);
    }
    let json: std::sync::Arc<str> = crate::chat_list::chat_list_state_json(&m, &cfg, now_ms).into();
    drop(m);
    let out = to_c_string(&json);
    *last() = Some(crate::chat_list::LastAnswer { cfg, rev, at_ms: now_ms, json });
    out
}

// START_BARECHAT_CHAT_LIST_LATEST_EVENT
/// purpose: Hands the latest event Dart chose for one room to the core's chat
///   list model. Dart is the one place a preview is chosen; the core keeps the
///   event and its time only for the list's order, and only when the room has
///   no previewable event yet (a later sync tick always wins).
/// input: `handle`, `room_id`, `event_json` a LatestEvent object (the keys
///   `room_json` emits).
/// output: 0 when the event was taken or there was nothing to take; -1 on a
///   null argument.
/// sideEffects: mutates the account's chat list model.
// END_BARECHAT_CHAT_LIST_LATEST_EVENT
#[unsafe(no_mangle)]
pub extern "C" fn barechat_chat_list_latest_event(
    handle: *const BareChatClient,
    room_id: *const c_char,
    event_json: *const c_char,
) -> i32 {
    let bc = handle_ref!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let ev_json = ffi_core::cstr_arg!(bc, event_json);
    let Ok(ev) = serde_json::from_str::<crate::chat_list::LatestEvent>(ev_json) else { return 0 };
    // UI-isolate write: a locked model takes it from a worker instead.
    let mut m = match bc.account.chat_list.try_lock() {
        Ok(m) => m,
        Err(std::sync::TryLockError::Poisoned(p)) => p.into_inner(),
        Err(std::sync::TryLockError::WouldBlock) => {
            let account = bc.account.clone();
            bc.rt.spawn_blocking(move || {
                account.chat_list.lock().unwrap_or_else(|e| e.into_inner()).set_latest_event(&rid, ev);
            });
            return 0;
        }
    };
    m.set_latest_event(&rid, ev);
    0
}

// START_BARECHAT_CHAT_LIST_COMPUTE
/// purpose: The chat list for a given row list, with no account or handle:
///   the same rules as `barechat_chat_list_state`, fed a fresh model.
/// input: `rows_json` array of room rows (the `barechat_get_rooms` shape),
///   `own_user` the signed-in user id ("" = none), `config_json` a
///   ChatListConfig (every key optional; empty = default).
/// output: `{"ok":true,"rev":N,"state":{...}}` or `{"ok":false,"error":"..."}`.
/// sideEffects: none (reads the system clock unless the config sets `now_ms`).
// END_BARECHAT_CHAT_LIST_COMPUTE
#[unsafe(no_mangle)]
pub extern "C" fn barechat_chat_list_compute(
    rows_json: *const c_char,
    own_user: *const c_char,
    config_json: *const c_char,
) -> *mut c_char {
    let rows = ffi_core::cstr_arg!(rows_json).to_owned();
    let own = ffi_core::cstr_arg!(own_user).to_owned();
    let cfg = ffi_core::cstr_arg!(config_json).to_owned();
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    to_c_string(&crate::chat_list::chat_list_compute_json(&rows, &own, &cfg, now_ms))
}

/// REQ-ROOM/multi-account live verification: `room.state()` (matrix-sdk's
/// own authoritative per-room membership, updated by every sync response —
/// see `matrix-sdk-base-0.18.0/src/room/state.rs`) as the same lowercase
/// strings `barechat_get_rooms`/`barechat_sync` already write into this
/// field from the sync-response bucket a room appeared in (join/invite/
/// leave), so callers reading `BCRoom.membership` (via
/// `domain/models.dart`'s `parseMembership`) see the same vocabulary
/// regardless of which FFI call produced the JSON.
pub(crate) fn room_state_str(state: matrix_sdk::RoomState) -> &'static str {
    match state {
        matrix_sdk::RoomState::Joined => "join",
        matrix_sdk::RoomState::Invited => "invite",
        matrix_sdk::RoomState::Left => "leave",
        matrix_sdk::RoomState::Knocked => "knock",
        matrix_sdk::RoomState::Banned => "ban",
    }
}

/// purpose: One room's JSON as `barechat_get_room` returns it, including the
/// room's own membership. Reaches the network: `room_to_json_async` asks the
/// server for the space marker state event (and the space children of a space).
pub(crate) async fn single_room_json(state: &Arc<AccountState>, client: &Client, room: &Room) -> serde_json::Value {
    // The membership is `room_to_json`'s own (the room's state, not a
    // hardcoded "join": found live in multi_account_sync_test.dart, where a
    // caller polling `getRoom(...)?.membership` for a just-sent join, invite or
    // leave saw a false "join" from the very first call).
    room_to_json_async(state, client, room).await
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_room(
    handle: *const BareChatClient,
    room_id: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let rid = ffi_core::cstr_arg!(bc, room_id);
    match &bc.client {
        Some(client) => {
            if let Ok(rid) = RoomId::parse(rid) {
                if let Some(room) = client.get_room(&rid) {
                    let json = bc.rt.block_on(single_room_json(&bc.account, client, &room));
                    return to_c_string(&json.to_string());
                }
            }
            to_c_string("null")
        }
        None => to_c_string("null"),
    }
}

/// purpose: Non-blocking twin of `barechat_get_room`. Returns 0 at once and runs
/// the lookup as a job under `op`, result via `barechat_job_poll(handle, op)`
/// (the same JSON). Returns -1 and starts no job for an unknown room (the
/// caller answers `null`). The lookup asks the server
/// for the space marker, so it is bounded by `JOB_NETWORK_TIMEOUT`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_room_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let found = bc.client.clone().and_then(|c| {
        RoomId::parse(&rid).ok().and_then(|r| c.get_room(&r)).map(|room| (c, room))
    });
    let Some((client, room)) = found else { return -1 };
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        match tokio::time::timeout(JOB_NETWORK_TIMEOUT, single_room_json(&account, &client, &room)).await {
            Ok(json) => Ok(json.to_string()),
            Err(_) => Err("room lookup timed out".to_owned()),
        }
    })
}

ffi_core::ffi_room_void!(BareChatClient, barechat_leave_room, |room: Room| async move { room.leave().await });

ffi_core::ffi_room_str!(BareChatClient, barechat_set_room_name, |room: Room, name: String| async move {
    room.set_name(name).await
});

ffi_core::ffi_room_str!(BareChatClient, barechat_set_room_topic, |room: Room, topic: String| async move {
    room.set_room_topic(&topic).await
});

ffi_core::ffi_room_str!(BareChatClient, barechat_pin_event, |room: Room, event_id: String| async move {
    let eid = EventId::parse(&event_id).map_err(|_| "invalid event id".to_string())?;
    room.pin_event(&eid).await.map_err(|e| e.to_string())
});

ffi_core::ffi_room_str!(BareChatClient, barechat_unpin_event, |room: Room, event_id: String| async move {
    let eid = EventId::parse(&event_id).map_err(|_| "invalid event id".to_string())?;
    room.unpin_event(&eid).await.map_err(|e| e.to_string())
});

ffi_core::ffi_room_str!(BareChatClient, barechat_invite_user, |room: Room, uid: String| async move {
    let uid = UserId::parse(&uid).map_err(|_| "invalid user id".to_string())?;
    room.invite_user_by_id(&uid).await.map_err(|e| e.to_string())
});

ffi_core::ffi_room_kick!(BareChatClient, barechat_kick_user, |room: Room, uid: OwnedUserId, reason: Option<String>| async move {
    room.kick_user(&uid, reason.as_deref()).await
});

ffi_core::ffi_room_kick!(BareChatClient, barechat_ban_user, |room: Room, uid: OwnedUserId, reason: Option<String>| async move {
    room.ban_user(&uid, reason.as_deref()).await
});

ffi_core::ffi_room_str!(BareChatClient, barechat_unban_user, |room: Room, uid: String| async move {
    let uid = UserId::parse(&uid).map_err(|_| "invalid user id".to_string())?;
    room.unban_user(&uid, None).await.map_err(|e| e.to_string())
});

#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_room_avatar(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    avatar_url: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let mxc_str = ffi_core::cstr_arg!(bc, avatar_url);
    match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(room) => {
            let mxc_ref: &MxcUri = mxc_str.into();
    let res = bc.rt.block_on(async { room.set_avatar_url(mxc_ref, None).await });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
        }
        Err(e) => e,
    }
}

// ──────────────── members ────────────────

/// REQ-FIND-011 (#1574): search the homeserver's user directory
/// (`POST /_matrix/client/v3/user_directory/search`) by display name or
/// user id — lets the UI find a person to start a DM with without already
/// knowing their exact Matrix ID. Unlike `barechat_get_members` (which only
/// ever forces at most one lazy-loading catch-up fetch per room, then reads
/// the local cache), this always queries every user on the server, so it's
/// job-polled like `barechat_get_messages` rather than a direct blocking
/// call.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_search_user_directory(
    handle: *mut BareChatClient,
    query: *const c_char,
    limit: i32,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let query = ffi_core::cstr_arg!(bc, query).to_owned();
    let lim = limit.max(1).min(50) as u64;

    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        let response = client.search_users(&query, lim).await.map_err(|e| e.to_string())?;
        let results: Vec<serde_json::Value> = response.results.iter().map(|u| {
            serde_json::json!({
                "user_id": u.user_id.as_str(),
                "display_name": u.display_name,
                "avatar_url": u.avatar_url.as_ref().map(|a| a.to_string()),
            })
        }).collect();
        Ok(serde_json::json!({"results": results, "limited": response.limited}).to_string())
    })
}

/// REQ-FIND-011 (#2789/#3067): member display names used to come out
/// blank/stale for rooms where the homeserver lazy-loads membership (the
/// default, recommended Matrix server behaviour) — matrix-sdk's local
/// member store for such a room is only ever as complete as whatever
/// `m.room.member` events an ordinary `/sync` happened to include, which
/// can leave it missing members (or their current display name/avatar)
/// entirely until *something* explicitly asks the server for the full
/// list. `members_no_sync` only ever reads that (possibly incomplete)
/// local cache and never fixes it. `members()` fixes this: it calls
/// `sync_members()` first, which itself is a real network round-trip
/// (`GET /rooms/{roomId}/members`) ONLY the first time a room's members
/// aren't yet fully synced (`are_members_synced()`), and is a cheap no-op
/// on every subsequent call for that room — so this stays a fast local
/// read in the steady state, and only pays a one-time network cost to
/// self-heal a room that was never fully synced.
/// purpose: Matrix spec "Calculating the display name for a user", over one
/// room's member list. `members` is (user id, self-asserted display name, the
/// SDK's own `name_ambiguous` flag). A name that another listed member also
/// uses, that the SDK already flags as ambiguous, or that looks like a Matrix
/// user id (starts with '@' and contains ':') is shown as `name (user id)`.
/// Members without a (non-empty) display name give `None`; the result is in
/// the order of `members`.
pub(crate) fn disambiguate_member_names(members: &[(String, Option<String>, bool)]) -> Vec<Option<String>> {
    let mut counts: std::collections::HashMap<&str, usize> = std::collections::HashMap::new();
    for (_, n, _) in members {
        if let Some(n) = n.as_deref().filter(|n| !n.is_empty()) {
            *counts.entry(n).or_insert(0) += 1;
        }
    }
    members
        .iter()
        .map(|(id, n, sdk_ambiguous)| {
            let n = n.as_deref().filter(|n| !n.is_empty())?;
            let ambiguous = *sdk_ambiguous
                || counts.get(n).copied().unwrap_or(0) > 1
                || (n.starts_with('@') && n.contains(':'));
            Some(if ambiguous { format!("{n} ({id})") } else { n.to_owned() })
        })
        .collect()
}

/// purpose: A room's members as the JSON array `barechat_get_members` returns.
/// `local_only` reads the local store (`members_no_sync`, no request); otherwise
/// `members()` runs, which asks the server once when the room's members are not
/// yet fully synced. `None` when the read failed.
pub(crate) async fn room_members_json(room: &Room, local_only: bool) -> Option<String> {
    use ruma::events::room::power_levels::UserPowerLevel;
    let members = if local_only {
        room.members_no_sync(RoomMemberships::empty()).await.ok()?
    } else {
        room.members(RoomMemberships::empty()).await.ok()?
    };
    let raw: Vec<(String, Option<String>, bool)> = members
        .iter()
        .map(|m| (m.user_id().to_string(), m.display_name().map(str::to_owned), m.name_ambiguous()))
        .collect();
    let shown = disambiguate_member_names(&raw);
    let json: Vec<serde_json::Value> = members.iter().enumerate().map(|(i, m)| {
        let level: Option<i64> = match m.power_level() {
            UserPowerLevel::Infinite => Some(100),
            UserPowerLevel::Int(v) => Some(i64::from(v)),
            _ => None,
        };
        serde_json::json!({
            "user_id": m.user_id().as_str(),
            "display_name": m.display_name(),
            "avatar_url": m.avatar_url().map(|u| u.to_string()),
            "membership": m.membership().to_string(),
            "power_level": level,
            "disambiguated_name": shown[i],
        })
    }).collect();
    Some(serde_json::to_string(&json).unwrap_or_default())
}

/// purpose: Upper bound for one network-reaching read run as a job, so a dead
/// connection ends the job with an error instead of leaving it pending forever.
pub(crate) const JOB_NETWORK_TIMEOUT: Duration = Duration::from_secs(60);

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_members(
    handle: *const BareChatClient,
    room_id: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let rid = ffi_core::cstr_arg!(bc, room_id);

    match &bc.client {
        Some(client) => {
            if let Ok(rid) = RoomId::parse(rid) {
                if let Some(room) = client.get_room(&rid) {
                    if let Some(json) = bc.rt.block_on(room_members_json(&room, false)) {
                        return to_c_string(&json);
                    }
                }
            }
            to_c_string("[]")
        }
        None => to_c_string("[]"),
    }
}

/// purpose: Non-blocking twin of `barechat_get_members`. Returns 0 at once and
/// runs the read as a job under `op`, result via `barechat_job_poll(handle, op)`
/// (same JSON array as the blocking call). Returns -1 and starts no job when
/// there is no client or no such room (the caller answers `[]`). With
/// `local_only` != 0 only the local store is read (no request, answers in
/// milliseconds); with 0 the full list is read, which may ask the server and
/// is bounded by `JOB_NETWORK_TIMEOUT`. `op` must be unique per call.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_members_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    local_only: i32,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let room = RoomId::parse(&rid).ok().and_then(|r| bc.client.as_ref().and_then(|c| c.get_room(&r)));
    // No client or no such room: nothing to read, so no job is started and the
    // caller answers `[]` at once (like the blocking call).
    let Some(room) = room else { return -1 };
    let local = local_only != 0;
    spawn_async_job(bc, &op_name, async move {
        if local {
            return Ok(room_members_json(&room, true).await.unwrap_or_else(|| "[]".to_owned()));
        }
        match tokio::time::timeout(JOB_NETWORK_TIMEOUT, room_members_json(&room, false)).await {
            Ok(Some(json)) => Ok(json),
            Ok(None) => Ok("[]".to_owned()),
            Err(_) => Err("members request timed out".to_owned()),
        }
    })
}
