// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// MODULE: media_reconcile.rs
// PURPOSE: One rule, applied when a store is opened and before its send queue
//   runs: whatever a chat shows as being sent has a live request in the queue.
//   A file whose send the queue holds only in part (the client closed between
//   two writes, its own or the SDK's) becomes an unsent entry with Retry.
// INTERFACE: mark, unmark, reconcile
// DEPENDENCIES: outbox (held sends), matrix-sdk state and media stores
// END_AI_HEADER

use crate::outbox::{self, HeldMediaSource};
use matrix_sdk::Client;
use matrix_sdk::media::{MediaFormat, MediaRequestParameters};
use matrix_sdk_base::store::{DependentQueuedRequest, DependentQueuedRequestKind, QueuedRequest, QueuedRequestKind};
use ruma::events::room::MediaSource;
use std::collections::HashSet;

const SCHEMA: &str = "CREATE TABLE IF NOT EXISTS media_marks (txn_id TEXT PRIMARY KEY, room TEXT NOT NULL, content TEXT NOT NULL)";

fn open(db: &str) -> Result<rusqlite::Connection, String> {
    let conn = outbox::outbox_open(db)?;
    conn.execute_batch(SCHEMA).map_err(|e| e.to_string())?;
    Ok(conn)
}

/// Notes that a file is on its way to the queue: what it is, not its bytes.
pub(crate) fn mark(db: &str, key: Option<&[u8; 32]>, txn: &str, src: &HeldMediaSource) {
    let content = serde_json::json!({
        "fname": src.fname, "mime": src.mime, "caption": src.caption,
        "reply_event_id": src.reply_event_id,
    })
    .to_string();
    let written = (|| {
        let stored = match key {
            Some(key) => outbox::encrypt_outbox_content(&content, txn, &src.room_id, key)?,
            None => content.clone(),
        };
        open(db)?
            .execute(
                "INSERT OR REPLACE INTO media_marks (txn_id, room, content) VALUES (?1, ?2, ?3)",
                rusqlite::params![txn, src.room_id, stored],
            )
            .map_err(|e| e.to_string())
    })();
    if let Err(e) = written {
        tracing::warn!("media send not noted: {e}");
    }
}

/// The send ended, however it ended: nothing to look for at the next opening.
pub(crate) fn unmark(db: &str, txn: &str) {
    // empty-on-error: a write; a mark left behind is looked at again at the next opening.
    if let Ok(conn) = open(db) {
        let _ = conn.execute("DELETE FROM media_marks WHERE txn_id = ?1", rusqlite::params![txn]);
    }
}

fn marks(db: &str, key: Option<&[u8; 32]>) -> Result<Vec<(String, String, serde_json::Value)>, String> {
    let conn = open(db)?;
    let mut st = conn.prepare("SELECT txn_id, room, content FROM media_marks").map_err(|e| e.to_string())?;
    let rows: Vec<(String, String, String)> = st
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .map_err(|e| e.to_string())?
        .collect::<Result<_, _>>()
        .map_err(|e| e.to_string())?;
    Ok(rows.into_iter()
        .filter_map(|(txn, room, content)| {
            let plain = match key {
                Some(key) => outbox::decrypt_outbox_content(&content, &txn, &room, key)?,
                None => content,
            };
            Some((txn, room, serde_json::from_str(&plain).ok()?))
        })
        .collect())
}

fn own_id(d: &DependentQueuedRequest) -> String {
    ruma_common::OwnedTransactionId::from(d.own_transaction_id.clone()).to_string()
}

/// The dependent of `id` can still happen: what it waits for is queued or done.
fn alive(id: &str, requests: &[QueuedRequest], dependents: &[DependentQueuedRequest], depth: u8) -> bool {
    dependents.iter().filter(|d| own_id(d) == id).any(|d| {
        let parent = d.parent_transaction_id.to_string();
        d.parent_key.is_some()
            || requests.iter().any(|r| r.transaction_id.as_str() == parent)
            || (depth > 0 && alive(&parent, requests, dependents, depth - 1))
    })
}

/// The ids of everything the queue holds for the send `txn`.
fn records_of(txn: &str, requests: &[QueuedRequest], dependents: &[DependentQueuedRequest]) -> HashSet<String> {
    let mut ids: HashSet<String> = [txn.to_owned()].into();
    for r in requests {
        if let QueuedRequestKind::MediaUpload { related_to, .. } = &r.kind
            && related_to.as_str() == txn
        {
            ids.insert(r.transaction_id.to_string());
        }
    }
    loop {
        let before = ids.len();
        for d in dependents {
            if ids.contains(&own_id(d)) {
                ids.insert(d.parent_transaction_id.to_string());
            }
        }
        if ids.len() == before {
            return ids;
        }
    }
}

/// Ok(None): the media store does not have it. Err: it could not be asked.
async fn cached(client: &Client, request: &MediaRequestParameters) -> Result<Option<Vec<u8>>, String> {
    let store = client.media_store().lock().await.map_err(|e| e.to_string())?;
    store.get_media_content(request).await.map_err(|e| e.to_string())
}

const READ_TRIES: u32 = 5;
const BETWEEN_TRIES: std::time::Duration = std::time::Duration::from_secs(1);

/// Run before the send queue of a freshly opened store does anything.
pub(crate) async fn reconcile(db: &str, key: Option<&[u8; 32]>, client: &Client) {
    // This pass runs once an opening, so a busy outbox is asked again. Still
    // unreadable: touch nothing, the next opening looks again.
    let mut left = READ_TRIES;
    let (marked, failed) = loop {
        match (marks(db, key), outbox::outbox_failed_txns(db)) {
            (Ok(m), Ok(f)) => break (m, f),
            (Err(e), _) | (_, Err(e)) => {
                left -= 1;
                if left == 0 {
                    tracing::warn!("unfinished sends not looked at: {e}");
                    return;
                }
                tokio::time::sleep(BETWEEN_TRIES).await;
            }
        }
    };
    let kept: HashSet<String> = failed
        .into_iter()
        .filter(|txn| outbox::held_media_file_exists(db, txn))
        .collect();
    let store = client.state_store();
    for room in client.joined_rooms() {
        let id = room.room_id();
        let Ok(requests) = store.load_send_queue_requests(id).await else { continue };
        let Ok(dependents) = store.load_dependent_queued_requests(id).await else { continue };
        let mut sends: HashSet<String> = marked.iter().filter(|m| m.1 == id.as_str()).map(|m| m.0.clone()).collect();
        for d in &dependents {
            if matches!(d.kind, DependentQueuedRequestKind::FinishUpload { .. }) {
                sends.insert(own_id(d));
            }
        }
        sends.extend(requests.iter().map(|r| r.transaction_id.to_string()).filter(|t| kept.contains(t)));
        sends.extend(dependents.iter().map(own_id).filter(|t| kept.contains(t)));
        for txn in sends {
            // A send of this process still on its way to the queue is not a
            // leftover.
            if crate::media_send::is_unqueued(&txn) {
                continue;
            }
            let queued = requests.iter().any(|r| r.transaction_id.as_str() == txn)
                || alive(&txn, &requests, &dependents, 2);
            let is_kept = kept.contains(&txn);
            if queued && !is_kept {
                unmark(db, &txn);
                continue;
            }
            let ids = records_of(&txn, &requests, &dependents);
            if !is_kept && !keep_unsent(db, key, client, id.as_str(), &txn, &marked, &ids, &requests, &dependents).await {
                continue;
            }
            for d in dependents.iter().filter(|d| ids.contains(&own_id(d))) {
                let _ = store.remove_dependent_queued_request(id, &d.own_transaction_id).await;
            }
            for r in requests.iter().filter(|r| ids.contains(r.transaction_id.as_str())) {
                let _ = store.remove_send_queue_request(id, &r.transaction_id).await;
            }
            unmark(db, &txn);
        }
        remove_uploads_for_nothing(client, id).await;
    }
}

/// An upload that no message waits for any more: the message was sent from a
/// store whose client was closed before the upload left the queue. It cannot be
/// made again (its bytes were let go), and it held up every later message of
/// the room without being shown. Stores of 0.7.0 and earlier may hold one.
async fn remove_uploads_for_nothing(client: &Client, room: &ruma::RoomId) {
    let store = client.state_store();
    // Read again: the pass above may have removed records.
    let Ok(requests) = store.load_send_queue_requests(room).await else { return };
    let Ok(dependents) = store.load_dependent_queued_requests(room).await else { return };
    for r in &requests {
        if let QueuedRequestKind::MediaUpload { related_to, .. } = &r.kind
            && !dependents.iter().any(|d| own_id(d) == related_to.as_str())
            && !crate::media_send::is_unqueued(related_to.as_str())
        {
            let _ = store.remove_send_queue_request(room, &r.transaction_id).await;
        }
    }
}

/// Writes the unsent entry of a send the queue holds only in part, with the
/// bytes when the media store still has them. False when it could not.
#[allow(clippy::too_many_arguments)]
async fn keep_unsent(
    db: &str,
    key: Option<&[u8; 32]>,
    client: &Client,
    room: &str,
    txn: &str,
    marked: &[(String, String, serde_json::Value)],
    ids: &HashSet<String>,
    requests: &[QueuedRequest],
    dependents: &[DependentQueuedRequest],
) -> bool {
    let noted = marked.iter().find(|m| m.0 == txn).map(|m| &m.2);
    let echo = dependents.iter().find(|d| own_id(d) == txn).and_then(|d| match &d.kind {
        DependentQueuedRequestKind::FinishUpload { local_echo, file_upload, .. } => {
            serde_json::to_value(local_echo.as_ref()).ok().map(|v| (v, file_upload.clone()))
        }
        _ => None,
    });
    let field = |name: &str, echo_name: &str| {
        noted
            .and_then(|n| n.get(name))
            .or_else(|| echo.as_ref().and_then(|e| e.0.get(echo_name)))
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_owned()
    };
    let mut data = None;
    for r in requests.iter().filter(|r| ids.contains(r.transaction_id.as_str())) {
        if let QueuedRequestKind::MediaUpload { cache_key, thumbnail_source, .. } = &r.kind {
            // The file itself, not its thumbnail: the upload that follows one.
            if data.is_none() || thumbnail_source.is_some() {
                // Not read: leave the queue's records alone.
                let Ok(found) = cached(client, cache_key).await else { return false };
                data = found.or(data);
            }
        }
    }
    if data.is_none()
        && let Some((_, upload)) = &echo
    {
        let source = MediaSource::Plain(format!("mxc://send-queue.localhost/{upload}").into());
        let Ok(found) = cached(client, &MediaRequestParameters { source, format: MediaFormat::File }).await else { return false };
        data = found;
    }
    let mime = noted
        .and_then(|n| n.get("mime"))
        .or_else(|| echo.as_ref().and_then(|e| e.0.pointer("/info/mimetype")))
        .and_then(|v| v.as_str())
        .unwrap_or("application/octet-stream")
        .to_owned();
    let mut fname = field("fname", "filename");
    if fname.is_empty() {
        fname = field("fname", "body");
    }
    let src = HeldMediaSource {
        room_id: room.to_owned(),
        fname,
        mime,
        caption: field("caption", "caption"),
        reply_event_id: field("reply_event_id", "reply_event_id"),
        info_json: "{}".to_string(),
        thumb_mime: String::new(),
        data: Vec::new(),
        thumb: None,
    };
    let with_file = data.is_some();
    let src = HeldMediaSource { data: data.unwrap_or_default(), ..src };
    for left in (0..READ_TRIES).rev() {
        let written = if with_file {
            outbox::held_media_store_as(db, key, &src, txn)
        } else {
            outbox::held_entry_without_file(db, key, &src, txn)
        };
        let Err(e) = written else { return true };
        if left == 0 {
            tracing::warn!("unfinished send not kept: {e}");
        } else {
            tokio::time::sleep(BETWEEN_TRIES).await;
        }
    }
    false
}
