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
    if let Ok(conn) = open(db) {
        let _ = conn.execute("DELETE FROM media_marks WHERE txn_id = ?1", rusqlite::params![txn]);
    }
}

fn marks(db: &str, key: Option<&[u8; 32]>) -> Vec<(String, String, serde_json::Value)> {
    let Ok(conn) = open(db) else { return Vec::new() };
    let Ok(mut st) = conn.prepare("SELECT txn_id, room, content FROM media_marks") else { return Vec::new() };
    let rows: Vec<(String, String, String)> = st
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
        .map(|rows| rows.filter_map(Result::ok).collect())
        .unwrap_or_default();
    rows.into_iter()
        .filter_map(|(txn, room, content)| {
            let plain = match key {
                Some(key) => outbox::decrypt_outbox_content(&content, &txn, &room, key)?,
                None => content,
            };
            Some((txn, room, serde_json::from_str(&plain).ok()?))
        })
        .collect()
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

async fn cached(client: &Client, request: &MediaRequestParameters) -> Option<Vec<u8>> {
    client.media_store().lock().await.ok()?.get_media_content(request).await.ok()?
}

/// Run before the send queue of a freshly opened store does anything.
pub(crate) async fn reconcile(db: &str, key: Option<&[u8; 32]>, client: &Client) {
    let marked = marks(db, key);
    let kept: HashSet<String> = outbox::outbox_failed_txns(db)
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
                data = cached(client, cache_key).await.or(data);
            }
        }
    }
    if data.is_none()
        && let Some((_, upload)) = &echo
    {
        let source = MediaSource::Plain(format!("mxc://send-queue.localhost/{upload}").into());
        data = cached(client, &MediaRequestParameters { source, format: MediaFormat::File }).await;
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
    let written = match data {
        Some(data) => outbox::held_media_store_as(db, key, &HeldMediaSource { data, ..src }, txn),
        None => outbox::held_entry_without_file(db, key, &src, txn),
    };
    written.map_err(|e| tracing::warn!("unfinished send not kept: {e}")).is_ok()
}
