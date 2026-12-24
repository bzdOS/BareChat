// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: sync_apply
// purpose: One sync round of the background loop in two halves: the fetch is
//   bounded by the round budget and may be dropped, the apply is never dropped
//   and its result is kept until the loop has published it.
// invariants: an applied delta reaches the result slot of the session exactly
//   once, whatever happens to the loop that fetched it (deadline, replacement,
//   abort).
// END_AI_HEADER

use std::collections::BTreeMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use matrix_sdk::config::SyncSettings;
use matrix_sdk::room::MessagesOptions;
use matrix_sdk::ruma::OwnedRoomId;
use matrix_sdk::sync::SyncResponse;
use matrix_sdk::Client;
use matrix_sdk_base::store::StateStoreDataKey;
use matrix_sdk_base::sync::{JoinedRoomUpdate, Timeline};
use tokio::time::error::Elapsed;

/// The applied and not yet published response of one session. The lock is held
/// while a response is being applied.
pub(crate) type Slot = Arc<tokio::sync::Mutex<Option<SyncResponse>>>;

static SLOTS: Mutex<BTreeMap<String, Slot>> = Mutex::new(BTreeMap::new());

/// The longest a logout or a teardown waits for an apply in flight.
const SETTLE_WAIT: Duration = Duration::from_secs(10);

/// The longest the recovery of a lost delta waits for one room.
const RECOVER_WAIT: Duration = Duration::from_secs(10);

/// The name of a session in the process: its user, device and store.
pub(crate) fn session_key(client: &Client, db_path: Option<&str>) -> String {
    format!(
        "{}|{}|{}",
        client.user_id().map(|u| u.to_string()).unwrap_or_default(),
        client
            .device_id()
            .map(|d| d.to_string())
            .unwrap_or_default(),
        db_path.unwrap_or_default()
    )
}

pub(crate) fn slot(key: &str) -> Slot {
    SLOTS
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .entry(key.to_owned())
        .or_default()
        .clone()
}

// START_SYNC_APPLY_ROUND
/// purpose: One round: the response left unpublished by an earlier loop, or a
///   fetch bounded by `budget` followed by an apply in a task of its own, which
///   neither the budget nor an abort of the caller can cut.
/// input: since - the token the loop asks from; budget - ceiling of the fetch.
/// output: Elapsed when the server did not answer within `budget`; otherwise
///   the applied response or the error.
/// sideEffects: a /sync request; the response is applied to the client and kept
///   in `slot` until `published`.
pub(crate) async fn round(
    client: &Client,
    slot: &Slot,
    since: Option<&str>,
    settings: SyncSettings,
    budget: Duration,
) -> Result<matrix_sdk::Result<SyncResponse>, Elapsed> {
    if let Some(left) = slot.lock().await.clone() {
        return Ok(Ok(left));
    }
    let raw = match tokio::time::timeout(budget, client.sync_fetch(settings)).await? {
        Ok(raw) => raw,
        Err(e) => return Ok(Err(e)),
    };
    let mut held = slot.clone().lock_owned().await;
    let client = client.clone();
    let since = since.map(str::to_owned);
    let task = tokio::spawn(async move {
        let result = apply(&client, since, raw).await;
        if let Ok(response) = &result {
            *held = Some(response.clone());
        }
        result
    });
    Ok(task
        .await
        .unwrap_or_else(|e| Err(matrix_sdk::Error::UnknownError(Box::new(e)))))
}
// END_SYNC_APPLY_ROUND

/// The loop has put the response of this round into the result slot. Not async:
/// no abort can fall between the publication and this call.
pub(crate) fn published(slot: &Slot) {
    if let Ok(mut held) = slot.try_lock() {
        *held = None;
    }
}

/// Waits, for a bounded time, until no apply of the session is in flight, then
/// forgets the session. For logout and teardown.
pub(crate) async fn settle(key: &str) {
    let slot = SLOTS.lock().unwrap_or_else(|p| p.into_inner()).remove(key);
    if let Some(slot) = slot {
        if tokio::time::timeout(SETTLE_WAIT, slot.lock())
            .await
            .is_err()
        {
            tracing::warn!("sync apply still running after {SETTLE_WAIT:?}");
        }
    }
}

async fn stored_token(client: &Client) -> Option<String> {
    client
        .state_store()
        .get_kv_data(StateStoreDataKey::SyncToken)
        .await
        .ok()
        .flatten()
        .and_then(|v| v.into_sync_token())
}

// START_SYNC_APPLY_RECOVER
/// purpose: Apply a fetched response and notice a delta that the store holds
///   but the app never saw: the store is already at the response's next_batch
///   while the loop asked from an older token. The SDK answers such a repeat
///   with an empty response, so the rooms' events are read back from the server.
/// input: since - the token the loop asked from; raw - the fetched response.
/// output: the applied response, with the missed rooms filled in.
/// sideEffects: stores state and the sync token; in the recovery case one
///   /messages request per room.
async fn apply(
    client: &Client,
    since: Option<String>,
    raw: matrix_sdk::ruma::api::client::sync::sync_events::v3::Response,
) -> matrix_sdk::Result<SyncResponse> {
    let next_batch = raw.next_batch.clone();
    let told: Vec<(OwnedRoomId, usize)> = raw
        .rooms
        .join
        .iter()
        .filter(|(_, r)| !r.timeline.events.is_empty())
        .map(|(id, r)| (id.clone(), r.timeline.events.len()))
        .collect();
    let moved = since.as_deref() != Some(next_batch.as_str());
    let seen = moved && stored_token(client).await.as_deref() == Some(next_batch.as_str());
    let mut response = match client.sync_apply(raw).await {
        Ok(response) if !seen => return Ok(response),
        Ok(response) => response,
        // Failed after the token was saved: a repeat would come back empty.
        Err(e) if moved && stored_token(client).await.as_deref() == Some(next_batch.as_str()) => {
            tracing::warn!("sync apply failed after the token was saved: {e}");
            let mut response = SyncResponse::default();
            response.next_batch = next_batch.clone();
            response
        }
        Err(e) => return Err(e),
    };
    tracing::warn!(
        "sync delta applied but never published; re-reading {} rooms",
        told.len()
    );
    for (room_id, count) in told {
        let Some(room) = client.get_room(&room_id) else {
            continue;
        };
        let mut options = MessagesOptions::backward();
        options.from = Some(next_batch.clone());
        options.limit = u32::try_from(count).unwrap_or(u32::MAX).into();
        let mut timeline = Timeline::default();
        match tokio::time::timeout(RECOVER_WAIT, room.messages(options)).await {
            Ok(Ok(page)) => {
                timeline.events = page.chunk;
                timeline.events.reverse();
            }
            // Not read back: the room is told its history has a gap.
            _ => {
                timeline.limited = true;
                timeline.prev_batch = Some(next_batch.clone());
            }
        }
        let mut update = JoinedRoomUpdate::default();
        update.timeline = timeline;
        response.rooms.joined.insert(room_id, update);
    }
    Ok(response)
}
// END_SYNC_APPLY_RECOVER
