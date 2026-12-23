// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: The core-side sources the chat list model needs besides the tick's
//!   row JSON: the display name of the latest event's sender (local member
//!   store), which rooms the push rules mute (local account data), and the
//!   event time / member count of a room the sync left with no evidence at all.
//!   All of it runs in one background task per account after a tick or a
//!   snapshot; it never blocks the FFI caller and never holds the model lock
//!   across an await. Only the backfill reaches the network, and only for a
//!   joined room the sync left with no evidence (no event, no time, no member
//!   count: e.g. the first sync of a fresh sign-in returned neither summary
//!   nor members nor a usable timeline), once per room. A read the server
//!   refused is not repeated until a restart or a membership change; one that
//!   failed otherwise is repeated on a later tick with a growing pause.
//!   The preview is NOT chosen here: Dart is the one place a preview is
//!   chosen, and the core takes the event it chose through
//!   `barechat_chat_list_latest_event` (chat_list.rs `set_latest_event`).
//!   The pure parts (derive the mute set) take plain data and are tested
//!   without a server.

use crate::chat_list::{ChatListModel, LatestEvent, pick_preview};
use crate::client_types::AccountState;
use matrix_sdk::Client;
use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, SystemTime};
use tokio::time::Instant;

/// Rooms read at once by one hydration pass.
const HYDRATE_CONCURRENCY: usize = 8;
/// Events one backfill page asks the server for.
const BACKFILL_EVENTS: u16 = 20;
/// Pause after the first failed read; doubles with every further failure.
const RETRY_FIRST: Duration = Duration::from_secs(30);
/// The pause stops growing here (a server's `retry_after` may ask for more).
const RETRY_MAX: Duration = Duration::from_secs(15 * 60);

/// One hydration task per account at a time; a request that arrives while one
/// runs makes it run once more instead of starting a second.
#[derive(Default)]
pub(crate) struct HydrateGate {
    running: AtomicBool,
    again: AtomicBool,
    /// What the backfill learned about each room it has asked the server for.
    backfilled: Mutex<HashMap<String, Asked>>,
}

/// Whether a room may be asked of the server again.
enum Asked {
    /// The page was read.
    Done,
    /// The server refused the read.
    Refused,
    /// The read failed `failures` times in a row; not before `at`.
    Later { at: Instant, failures: u32 },
}

/// Why a server read did not happen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum ReadFailure {
    /// The server answered that it will not serve this room (403, 404).
    Refused,
    /// No answer, a busy or failing server, or a local error.
    Transient { retry_after: Option<Duration> },
}

fn read_failure(e: &matrix_sdk::Error) -> ReadFailure {
    use ruma::api::error::{ErrorKind, RetryAfter};
    if matches!(e.as_client_api_error().map(|c| c.status_code.as_u16()), Some(403 | 404)) {
        return ReadFailure::Refused;
    }
    let retry_after = match e.client_api_error_kind() {
        Some(ErrorKind::LimitExceeded(data)) => data.retry_after.map(|r| match r {
            RetryAfter::Delay(d) => d,
            RetryAfter::DateTime(at) => at.duration_since(SystemTime::now()).unwrap_or_default(),
        }),
        _ => None,
    };
    ReadFailure::Transient { retry_after }
}

impl Asked {
    /// The entry that follows `before` after a read that ended in `failure`.
    fn after(before: Option<&Asked>, failure: Option<ReadFailure>, now: Instant) -> Asked {
        match failure {
            None => Asked::Done,
            Some(ReadFailure::Refused) => Asked::Refused,
            Some(ReadFailure::Transient { retry_after }) => {
                let failures = match before {
                    Some(Asked::Later { failures, .. }) => failures.saturating_add(1),
                    _ => 1,
                };
                let grown = RETRY_FIRST.saturating_mul(1u32 << (failures - 1).min(16)).min(RETRY_MAX);
                Asked::Later { at: now + grown.max(retry_after.unwrap_or_default()), failures }
            }
        }
    }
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
///   the account's chat list model: sender names, the mute set, and the
///   event time / member count of a room with no evidence at all. Returns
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
    let ids = lock_model(account).room_ids();

    // 1. Rooms the sync left with no evidence at all: ask the server.
    let todo_fill: Vec<String> = {
        let (need, joined) = {
            let m = lock_model(account);
            (m.needs_backfill(), m.joined_ids())
        };
        let mut asked = account.hydrate_gate.backfilled.lock().unwrap_or_else(|e| e.into_inner());
        // Leaving a room forgets what was learned about it.
        asked.retain(|id, _| joined.contains(id));
        let now = Instant::now();
        need.into_iter()
            .filter(|id| match asked.get(id) {
                None => true,
                Some(Asked::Later { at, .. }) => now >= *at,
                Some(Asked::Done | Asked::Refused) => false,
            })
            .collect()
    };
    if !todo_fill.is_empty() {
        let filled: Vec<(String, Result<Backfill, ReadFailure>)> =
            map_owned_bounded(todo_fill, client, |c, id| async move {
                let r = backfill_room(&c, &id).await;
                (id, r)
            })
            .await;
        for (id, r) in filled {
            let failure = match r {
                Ok(b) => {
                    let mut m = lock_model(account);
                    if let Some(ev) = b.preview {
                        m.set_latest_event(&id, ev);
                    }
                    m.apply_backfill(&id, b.time, b.members);
                    b.page_failure
                }
                Err(failure) => Some(failure),
            };
            let mut asked = account.hydrate_gate.backfilled.lock().unwrap_or_else(|e| e.into_inner());
            let next = Asked::after(asked.get(&id), failure, Instant::now());
            asked.insert(id, next);
        }
    }

    // 2. Sender names of the latest events.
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
    /// The newest previewable event the backfill page found (an undecryptable
    /// one included); `None` when the room has nothing to preview.
    pub preview: Option<LatestEvent>,
    /// Time of the newest event of ANY kind (undecryptable included); 0 = none.
    pub time: i64,
    /// Joined members once loaded; 0 = unknown.
    pub members: u32,
    /// Why the back-pagination page was not read; `None` when it was. Without
    /// the page `preview` and `time` are empty: the local cache may be older
    /// than the room's latest event.
    pub page_failure: Option<ReadFailure>,
}

/// One back-pagination page of the room's timeline (the newest events, an
/// undecryptable one included) and the member list, then what the local cache
/// and store hold. `Err` when neither the page nor the members could be read.
pub(crate) async fn backfill_room(client: &Client, room_id: &str) -> Result<Backfill, ReadFailure> {
    use matrix_sdk::RoomMemberships;
    use matrix_sdk::event_cache::EventCacheError;
    const LOCAL: ReadFailure = ReadFailure::Transient { retry_after: None };
    let rid = ruma::RoomId::parse(room_id).map_err(|_| LOCAL)?;
    let room = client.get_room(&rid).ok_or(LOCAL)?;
    let ec = client.event_cache().ok_or(LOCAL)?;
    let (cache, _handles) = ec.room(room.room_id()).await.map_err(|_| LOCAL)?;
    let paged = cache.pagination().run_backwards_once(BACKFILL_EVENTS).await;
    let members_ok = room.sync_members().await.is_ok();
    let page_failure = paged.err().map(|e| match e {
        EventCacheError::PaginationError(e) => read_failure(&e),
        _ => LOCAL,
    });
    if let Some(failure) = page_failure {
        if !members_ok {
            return Err(failure);
        }
    }
    let jsons: Vec<serde_json::Value> = if page_failure.is_none() {
        let events = cache.events().await.map_err(|_| LOCAL)?;
        events.iter().filter_map(crate::room_json::timeline_event_to_json).collect()
    } else {
        Vec::new()
    };
    let time = crate::room_json::row_latest_from_cached(&jsons).map_or(0, |(t, _)| t as i64);
    let preview = pick_preview(&jsons);
    let members = room
        .members_no_sync(RoomMemberships::JOIN)
        .await
        .map(|m| m.len() as u32)
        .unwrap_or(0);
    Ok(Backfill { preview, time, members, page_failure })
}
