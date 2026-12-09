// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: The core-side sources the chat list model needs besides the tick's
//!   row JSON: a preview for rooms whose row carries none (read from the LOCAL
//!   event cache), the display name of the latest event's sender (local member
//!   store), and which rooms the push rules mute (local account data). All of
//!   it runs in one background task per account after a tick or a snapshot; it
//!   never blocks the FFI caller and never holds the model lock across an
//!   await. Only the backfill reaches the network, and only for a joined room
//!   the sync left with no evidence at all (no event, no time, no member count:
//!   e.g. the first sync of a fresh sign-in returned neither summary nor
//!   members nor a usable timeline), once per room. The pure parts (pick the preview, apply the
//!   results, derive the mute set) take plain data and are tested without a
//!   server.

use crate::chat_list::{ChatListModel, LatestEvent};
use crate::client_types::AccountState;
use matrix_sdk::Client;
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

/// Rooms read at once by one hydration pass.
const HYDRATE_CONCURRENCY: usize = 8;
/// A room whose local cache gave no preview is read again (a later tick may
/// have filled the cache) at most this many times for the same latest-event time.
const MAX_EMPTY_ATTEMPTS: u32 = 3;
/// Events one backfill page asks the server for.
const BACKFILL_EVENTS: u16 = 20;

/// One hydration task per account at a time; a request that arrives while one
/// runs makes it run once more instead of starting a second.
#[derive(Default)]
pub(crate) struct HydrateGate {
    running: AtomicBool,
    again: AtomicBool,
    /// room id -> (latest event time, reads that found nothing).
    tried: Mutex<HashMap<String, (i64, u32)>>,
    /// Rooms already asked of the server by the backfill (once each, unless the
    /// read failed).
    backfilled: Mutex<HashSet<String>>,
}

impl HydrateGate {
    /// Whether a hydration pass is running or queued.
    pub(crate) fn is_running(&self) -> bool {
        self.running.load(Ordering::Acquire) || self.again.load(Ordering::Acquire)
    }
}

/// Clears `running` even when the task panics.
struct RunningGuard<'a>(&'a AtomicBool);
impl Drop for RunningGuard<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::Release);
    }
}

// START_SPAWN_CHAT_LIST_HYDRATION
/// purpose: Starts the background task that fills what the tick rows left out of
///   the account's chat list model: previews, sender names, the mute set. Returns
///   at once; a task already running is asked to run once more.
/// input: a tokio runtime handle, the account, the client.
/// output: none.
/// sideEffects: spawns a task; later mutates the account's chat list model.
// END_SPAWN_CHAT_LIST_HYDRATION
pub(crate) fn spawn_hydration(rt: &tokio::runtime::Handle, account: Arc<AccountState>, client: Client) {
    let gate = &account.hydrate_gate;
    if gate.running.swap(true, Ordering::AcqRel) {
        gate.again.store(true, Ordering::Release);
        return;
    }
    rt.spawn(async move {
        loop {
            {
                let _guard = RunningGuard(&account.hydrate_gate.running);
                account.hydrate_gate.again.store(false, Ordering::Release);
                hydrate_pass(&account, &client).await;
            }
            // A request that came in while the pass ran: take the slot again.
            if account.hydrate_gate.again.load(Ordering::Acquire)
                && !account.hydrate_gate.running.swap(true, Ordering::AcqRel)
            {
                continue;
            }
            break;
        }
    });
}

fn lock_model(account: &AccountState) -> std::sync::MutexGuard<'_, ChatListModel> {
    account.chat_list.lock().unwrap_or_else(|e| e.into_inner())
}

async fn hydrate_pass(account: &AccountState, client: &Client) {
    // 1. Previews. The lock is held only to read the list and to write the result.
    let (need, ids) = {
        let m = lock_model(account);
        (m.needs_preview(), m.room_ids())
    };
    let todo = {
        let mut tried = account.hydrate_gate.tried.lock().unwrap_or_else(|e| e.into_inner());
        let need_ids: HashSet<&str> = need.iter().map(|(id, _)| id.as_str()).collect();
        tried.retain(|id, _| need_ids.contains(id.as_str()));
        todo_from_need(&need, &tried)
    };
    if !todo.is_empty() {
        let found: Vec<(String, Option<LatestEvent>)> =
            map_owned_bounded(todo.clone(), client, |c, (id, _)| async move {
                let ev = read_local_preview(&c, &id).await;
                (id, ev)
            })
            .await;
        {
            let mut tried = account.hydrate_gate.tried.lock().unwrap_or_else(|e| e.into_inner());
            for ((id, time), (_, ev)) in todo.iter().zip(&found) {
                if ev.is_some() {
                    tried.remove(id);
                } else {
                    let e = tried.entry(id.clone()).or_insert((*time, 0));
                    if e.0 != *time {
                        *e = (*time, 0);
                    }
                    e.1 += 1;
                }
            }
        }
        apply_hydrated(&mut lock_model(account), found);
    }

    // 1b. Rooms the sync left with no evidence at all: ask the server once.
    let todo_fill: Vec<String> = {
        let need = lock_model(account).needs_backfill();
        let mut done = account.hydrate_gate.backfilled.lock().unwrap_or_else(|e| e.into_inner());
        need.into_iter().filter(|id| done.insert(id.clone())).collect()
    };
    if !todo_fill.is_empty() {
        let filled: Vec<(String, Result<Backfill, ()>)> =
            map_owned_bounded(todo_fill, client, |c, id| async move {
                let r = backfill_room(&c, &id).await;
                (id, r)
            })
            .await;
        for (id, r) in filled {
            match r {
                Ok(b) => {
                    let mut m = lock_model(account);
                    if let Some(ev) = b.preview {
                        m.hydrate_preview(&id, ev);
                    }
                    m.apply_backfill(&id, b.time, b.members);
                }
                // The read failed (offline): a later tick may try again.
                Err(()) => {
                    account.hydrate_gate.backfilled.lock().unwrap_or_else(|e| e.into_inner()).remove(&id);
                }
            }
        }
    }

    // 2. Sender names of the (now possibly hydrated) latest events.
    let names_todo = lock_model(account).needs_sender_name();
    if !names_todo.is_empty() {
        let names: Vec<(String, Option<String>)> =
            map_owned_bounded(names_todo, client, |c, (room, sender)| async move {
                let name = read_local_sender_name(&c, &room, &sender).await;
                (room, name)
            })
            .await;
        let mut m = lock_model(account);
        for (room, name) in names {
            if let Some(n) = name {
                m.set_latest_sender_name(&room, &n);
            }
        }
    }

    // 3. The mute set, from the push rules the account already holds locally.
    if let Ok(rules) = client.account().push_rules().await {
        let muted = muted_room_ids(&rules, &ids);
        lock_model(account).set_muted_ids(muted);
    }
}

/// `room_list::map_bounded` over owned items, at most `HYDRATE_CONCURRENCY` in
/// flight, input order kept. Not `map_bounded` itself: its `Fn(&'a T)` shape
/// inside a spawned task makes rustc reject the task's `Send` proof ("`FnOnce`
/// is not general enough"); owned items have no borrow to be general over.
async fn map_owned_bounded<T, R, F, Fut>(items: Vec<T>, client: &Client, f: F) -> Vec<R>
where
    F: Fn(Client, T) -> Fut,
    Fut: std::future::Future<Output = R>,
{
    use futures_util::StreamExt;
    futures_util::stream::iter(items.into_iter().map(|it| f(client.clone(), it)))
        .buffered(HYDRATE_CONCURRENCY)
        .collect()
        .await
}

/// The rooms to read: those whose cache read already came back empty for the
/// same latest-event time `MAX_EMPTY_ATTEMPTS` times are left alone.
pub(crate) fn todo_from_need(need: &[(String, i64)], tried: &HashMap<String, (i64, u32)>) -> Vec<(String, i64)> {
    need.iter()
        .filter(|(id, time)| match tried.get(id) {
            Some((t, n)) => !(t == time && *n >= MAX_EMPTY_ATTEMPTS),
            None => true,
        })
        .cloned()
        .collect()
}

/// The newest event of `events` (JSON as `timeline_event_to_json` emits, oldest
/// first) that can stand as a preview: not a reaction, a redaction, bare state
/// or an edit (an edit never is the visible message).
pub(crate) fn pick_preview(events: &[serde_json::Value]) -> Option<LatestEvent> {
    events.iter().rev().find_map(|j| {
        let ev: LatestEvent = serde_json::from_value(j.clone()).ok()?;
        let is_edit = ev
            .content
            .as_ref()
            .and_then(|c| c.pointer("/m.relates_to/rel_type"))
            .and_then(|r| r.as_str())
            == Some("m.replace");
        (!ev.id.is_empty() && !ev.is_unpreviewable() && !is_edit).then_some(ev)
    })
}

/// Hands the results of the local reads to the model. `hydrate_preview` itself
/// refuses a room that gained a real preview while the read ran (a later tick
/// always wins). Returns how many rooms took the preview.
pub(crate) fn apply_hydrated(model: &mut ChatListModel, found: Vec<(String, Option<LatestEvent>)>) -> usize {
    let mut n = 0;
    for (id, ev) in found {
        if let Some(ev) = ev {
            if model.hydrate_preview(&id, ev) {
                n += 1;
            }
        }
    }
    n
}

/// The rooms among `ids` the ruleset mutes: what the SDK calls the user defined
/// `Mute` mode, an enabled override rule with an `event_match` condition on this
/// room id and no notifying action (`NotificationSettings::
/// get_user_defined_room_notification_mode`, whose rules type is crate-private).
pub(crate) fn muted_room_ids(rules: &ruma::push::Ruleset, ids: &[String]) -> HashSet<String> {
    use ruma::push::PushCondition;
    let wanted: HashSet<&str> = ids.iter().map(String::as_str).collect();
    let mut out = HashSet::new();
    for rule in rules.override_.iter() {
        if !rule.enabled || rule.actions.iter().any(|a| a.should_notify()) {
            continue;
        }
        for c in &rule.conditions {
            if let PushCondition::EventMatch(d) = c {
                if d.key == "room_id" && wanted.contains(d.pattern.as_str()) {
                    out.insert(d.pattern.clone());
                }
            }
        }
    }
    out
}

/// The room's newest previewable event from the LOCAL event cache; `None` when
/// the room, the cache or a previewable event is missing. No network.
async fn read_local_preview(client: &Client, room_id: &str) -> Option<LatestEvent> {
    let rid = ruma::RoomId::parse(room_id).ok()?;
    let room = client.get_room(&rid)?;
    let (cache, _handles) = room.event_cache().await.ok()?;
    let events = cache.events().await.ok()?;
    let jsons: Vec<serde_json::Value> =
        events.iter().filter_map(crate::room_json::timeline_event_to_json).collect();
    pick_preview(&jsons)
}

/// The sender's display name from the local member store; `None` when unknown.
async fn read_local_sender_name(client: &Client, room_id: &str, sender: &str) -> Option<String> {
    let rid = ruma::RoomId::parse(room_id).ok()?;
    let uid = ruma::UserId::parse(sender).ok()?;
    let room = client.get_room(&rid)?;
    let member = room.get_member_no_sync(&uid).await.ok()??;
    member.display_name().filter(|n| !n.is_empty()).map(str::to_owned)
}

/// What the server read found for one evidence-less room.
pub(crate) struct Backfill {
    pub preview: Option<LatestEvent>,
    /// Time of the newest event of ANY kind (undecryptable included); 0 = none.
    pub time: i64,
    /// Joined members once loaded; 0 = unknown.
    pub members: u32,
}

/// One back-pagination page of the room's timeline (the newest events, an
/// undecryptable one included) and the member list, then what the local cache
/// and store hold. `Err` only when no read could reach the server.
async fn backfill_room(client: &Client, room_id: &str) -> Result<Backfill, ()> {
    use matrix_sdk::RoomMemberships;
    let rid = ruma::RoomId::parse(room_id).map_err(|_| ())?;
    let room = client.get_room(&rid).ok_or(())?;
    let (cache, _handles) = room.event_cache().await.map_err(|_| ())?;
    let paged = cache.pagination().run_backwards_once(BACKFILL_EVENTS).await;
    let members_ok = room.sync_members().await.is_ok();
    if paged.is_err() && !members_ok {
        return Err(());
    }
    let events = cache.events().await.map_err(|_| ())?;
    let jsons: Vec<serde_json::Value> =
        events.iter().filter_map(crate::room_json::timeline_event_to_json).collect();
    let time = crate::room_json::row_latest_from_cached(&jsons).map_or(0, |(t, _)| t as i64);
    let members = room
        .members_no_sync(RoomMemberships::JOIN)
        .await
        .map(|m| m.len() as u32)
        .unwrap_or(0);
    Ok(Backfill { preview: pick_preview(&jsons), time, members })
}
