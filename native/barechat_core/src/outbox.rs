// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

pub(crate) const OUTBOX_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS outbox (room TEXT NOT NULL, txn_id TEXT NOT NULL PRIMARY KEY, content TEXT NOT NULL, created_at INTEGER NOT NULL);";

/// A "must redact once the server confirms" marker for a send that was
/// aborted while its PUT was in flight and the answer was lost. If the
/// server stored the event later (the send eventually succeeds), the
/// confirm must be followed by a redaction: never "stored and not
/// redacted". The row is keyed by txn_id (same as outbox) and removed once
/// the redaction is sent or the send is known to never have been stored.
pub(crate) const ABORT_TOMBSTONE_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS abort_redact_tombstone (room TEXT NOT NULL, txn_id TEXT NOT NULL PRIMARY KEY, created_at INTEGER NOT NULL);";


/// The one place that opens `<db_path>/outbox.sqlite3`. Turns on
/// `secure_delete` so freed pages of deleted rows are overwritten with zeros
/// (the bundled SQLite used on Android leaves it off), and makes sure the
/// table exists.
pub(crate) fn outbox_open(db_path: &str) -> Result<rusqlite::Connection, String> {
    let path = std::path::Path::new(db_path).join("outbox.sqlite3");
    let conn = rusqlite::Connection::open(path).map_err(|e| e.to_string())?;
    conn.execute_batch("PRAGMA secure_delete=ON;").map_err(|e| e.to_string())?;
    conn.execute_batch(OUTBOX_SCHEMA).map_err(|e| e.to_string())?;
    conn.execute_batch(ABORT_TOMBSTONE_SCHEMA).map_err(|e| e.to_string())?;
    // A table made by an older build has no event_type column: add it (rows
    // already there keep NULL, which reads as an ordinary message).
    let has_type: bool = conn
        .prepare("SELECT 1 FROM pragma_table_info('outbox') WHERE name = 'event_type'")
        .and_then(|mut st| st.exists([]))
        .map_err(|e| e.to_string())?;
    if !has_type {
        conn.execute_batch("ALTER TABLE outbox ADD COLUMN event_type TEXT;").map_err(|e| e.to_string())?;
    }
    // `failed_reason`: NULL for a row whose send is in flight (or was cut off
    // by a restart: [flush_outbox] replays it), the wire word of why for a row
    // whose send failed before the queue took it (listed as pending, never
    // replayed on its own).
    let has_failed: bool = conn
        .prepare("SELECT 1 FROM pragma_table_info('outbox') WHERE name = 'failed_reason'")
        .and_then(|mut st| st.exists([]))
        .map_err(|e| e.to_string())?;
    if !has_failed {
        conn.execute_batch("ALTER TABLE outbox ADD COLUMN failed_reason TEXT;").map_err(|e| e.to_string())?;
    }
    Ok(conn)
}

/// `wedge_reason` of an outbox row whose send failed before the send queue took it.
pub(crate) const FAILED_BEFORE_QUEUE: &str = "failed_before_queue";

/// Marks the outbox row `txn_id` as a send that failed before the queue took
/// it. Errors when no such row exists (nothing is held then).
pub(crate) fn outbox_mark_failed(db_path: &str, txn_id: &str, reason: &str) -> Result<(), String> {
    let conn = outbox_open(db_path)?;
    let n = conn
        .execute("UPDATE outbox SET failed_reason = ?1 WHERE txn_id = ?2", rusqlite::params![reason, txn_id])
        .map_err(|e| e.to_string())?;
    if n == 0 { Err("no outbox row".to_string()) } else { Ok(()) }
}

/// True when the outbox row `txn_id` exists and is marked failed.
pub(crate) fn outbox_row_is_failed(db_path: &str, txn_id: &str) -> bool {
    use rusqlite::OptionalExtension;
    // empty-on-error: unreadable counts as failed, the row is kept until it can be read.
    let Ok(conn) = outbox_open(db_path) else { return true };
    conn.query_row(
        "SELECT failed_reason IS NOT NULL FROM outbox WHERE txn_id = ?1",
        rusqlite::params![txn_id],
        |r| r.get::<_, bool>(0),
    )
    .optional()
    .map_or(true, |row| row.unwrap_or(false))
}

/// Whether there is an outbox row under `txn_id`.
// empty-on-error: "no" only lets the caller's own send go on, under the same id.
pub(crate) fn outbox_has_row(db_path: &str, txn_id: &str) -> bool {
    let Ok(conn) = outbox_open(db_path) else { return false };
    conn.query_row("SELECT 1 FROM outbox WHERE txn_id = ?1", rusqlite::params![txn_id], |_| Ok(())).is_ok()
}

/// The transaction ids of the outbox rows marked failed.
pub(crate) fn outbox_failed_txns(db_path: &str) -> Result<Vec<String>, String> {
    // An error is not "no failed rows": a caller that took it so would hide
    // the user's unsent messages, or send them unasked.
    let conn = outbox_open(db_path)?;
    let mut st = conn.prepare("SELECT txn_id FROM outbox WHERE failed_reason IS NOT NULL").map_err(|e| e.to_string())?;
    let rows = st.query_map([], |r| r.get::<_, String>(0)).map_err(|e| e.to_string())?;
    rows.collect::<Result<_, _>>().map_err(|e| e.to_string())
}

/// Format tag of an encrypted outbox row. Distinct from
/// [SESSION_AT_REST_FORMAT] for the same reason that one is distinct from
/// the user-facing export tag: a reader of one shape must reject the other
/// immediately, not decode it confusingly.
pub(crate) const OUTBOX_AT_REST_FORMAT: &str = "barechat-outbox-at-rest-v1";

#[derive(serde::Serialize, serde::Deserialize)]
pub(crate) struct OutboxAtRestFile {
    pub(crate) format: String,
    pub(crate) nonce: String,
    pub(crate) ciphertext: String,
}

/// The additional data an outbox row's ciphertext is bound to. txn_id is the
/// row's primary key and room is the other identifying column, so a
/// ciphertext cannot be moved to another row or room without failing
/// decryption. `\n` cannot occur in either a transaction id or a room id.
pub(crate) fn outbox_row_aad(txn_id: &str, room: &str) -> Vec<u8> {
    format!("{txn_id}\n{room}").into_bytes()
}

/// Encrypt an outbox row body under the store key. Same scheme as
/// [encrypt_session_at_rest]: the key is already full-entropy so there is
/// nothing to stretch, and every write gets a fresh random nonce.
pub(crate) fn encrypt_outbox_content(content: &str, txn_id: &str, room: &str, key: &[u8; 32]) -> Result<String, String> {
    use chacha20poly1305::{
        aead::{Aead, AeadCore, KeyInit, OsRng, Payload},
        ChaCha20Poly1305, Key,
    };
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
    let nonce = ChaCha20Poly1305::generate_nonce(&mut OsRng);
    let ciphertext = cipher
        .encrypt(&nonce, Payload { msg: content.as_bytes(), aad: &outbox_row_aad(txn_id, room) })
        .map_err(|_| "Encryption failed".to_string())?;
    serde_json::to_string(&OutboxAtRestFile {
        format: OUTBOX_AT_REST_FORMAT.to_owned(),
        nonce: BASE64_STANDARD.encode(nonce),
        ciphertext: BASE64_STANDARD.encode(ciphertext),
    })
    .map_err(|e| e.to_string())
}

/// Reverse of [encrypt_outbox_content]. Fails closed on a wrong key — AEAD
/// authentication rejects a mismatched key outright instead of yielding
/// garbage that would then be sent to a room.
pub(crate) fn decrypt_outbox_content(text: &str, txn_id: &str, room: &str, key: &[u8; 32]) -> Option<String> {
    use chacha20poly1305::{
        aead::{Aead, KeyInit, Payload},
        ChaCha20Poly1305, Key, Nonce,
    };
    let file: OutboxAtRestFile = serde_json::from_str(text).ok()?;
    if file.format != OUTBOX_AT_REST_FORMAT {
        return None;
    }
    let nonce_bytes = BASE64_STANDARD.decode(&file.nonce).ok()?;
    if nonce_bytes.len() != 12 {
        return None;
    }
    let ciphertext = BASE64_STANDARD.decode(&file.ciphertext).ok()?;
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
    let plaintext = cipher
        .decrypt(
            Nonce::from_slice(&nonce_bytes),
            Payload { msg: ciphertext.as_ref(), aad: &outbox_row_aad(txn_id, room) },
        )
        .ok()?;
    String::from_utf8(plaintext).ok()
}

/// Synchronous outbox for durable sends (step 1).
/// Creates the outbox table in `<db_path>/outbox.sqlite3` and inserts a row
/// before the network send is attempted.
pub fn outbox_init(db_path: &str) -> Result<(), String> {
    outbox_open(db_path)?;
    Ok(())
}

pub fn outbox_insert(db_path: &str, room: &str, content: &str, txn_id: Option<&str>) -> Result<String, String> {
    outbox_insert_with_key(db_path, room, content, txn_id, None)
}

/// [outbox_insert] with the store's at-rest key: with a key the body is
/// stored encrypted (same scheme as [encrypt_session_at_rest], with
/// txn_id+room as AAD), with None the row stays plaintext — the store key
/// and the outbox file belong to the same store, so "no key" means the
/// store itself is unencrypted.
pub fn outbox_insert_with_key(
    db_path: &str,
    room: &str,
    content: &str,
    txn_id: Option<&str>,
    key: Option<&[u8; 32]>,
) -> Result<String, String> {
    outbox_insert_typed(db_path, room, content, txn_id, key, DEFAULT_OUTBOX_EVENT_TYPE)
}

/// The event type of a row that records none (rows of an older build, and
/// every ordinary chat message).
pub(crate) const DEFAULT_OUTBOX_EVENT_TYPE: &str = "m.room.message";

/// [outbox_insert_with_key] for an event of `event_type`, which the replay
/// ([flush_outbox]) sends again. An ordinary message stores no type (NULL).
pub fn outbox_insert_typed(
    db_path: &str,
    room: &str,
    content: &str,
    txn_id: Option<&str>,
    key: Option<&[u8; 32]>,
    event_type: &str,
) -> Result<String, String> {
    let conn = outbox_open(db_path)?;
    let txn_id = match txn_id {
        Some(t) => t.to_string(),
        None => format!(
            "txn-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ),
    };
    let stored = match key {
        Some(key) => encrypt_outbox_content(content, &txn_id, room, key)?,
        None => content.to_owned(),
    };
    let stored_type: Option<&str> = if event_type.is_empty() || event_type == DEFAULT_OUTBOX_EVENT_TYPE { None } else { Some(event_type) };
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64;
    conn.execute(
        "INSERT INTO outbox (room, txn_id, content, created_at, event_type) VALUES (?1, ?2, ?3, ?4, ?5)",
        rusqlite::params![room, txn_id, stored, now, stored_type],
    )
    .map_err(|e| e.to_string())?;
    Ok(txn_id)
}

pub fn outbox_list(db_path: &str) -> Result<Vec<(String, String, String)>, String> {
    outbox_list_with_key(db_path, None)
}

/// [outbox_list] with the store's at-rest key. Rows stored encrypted are
/// decrypted for the caller; rows still carrying an older plaintext body
/// are re-written encrypted in place — the same one-way migration
/// [load_session] does for `session.json`. A row the key cannot open stays
/// in the table untouched and is left out of the returned list: handing its
/// ciphertext onward would send garbage to a room, and dropping the row
/// would silently lose the message.
pub fn outbox_list_with_key(db_path: &str, key: Option<&[u8; 32]>) -> Result<Vec<(String, String, String)>, String> {
    Ok(outbox_list_typed_with_key(db_path, key)?
        .into_iter()
        .map(|(room, txn_id, content, _)| (room, txn_id, content))
        .collect())
}

/// [outbox_list_with_key] with each row's event type as the fourth field
/// (`m.room.message` for a row that recorded none).
pub fn outbox_list_typed_with_key(db_path: &str, key: Option<&[u8; 32]>) -> Result<Vec<(String, String, String, String)>, String> {
    let conn = outbox_open(db_path)?;
    let mut all: Vec<(String, String, String, String)> = Vec::new();
    {
        let mut stmt = conn
            .prepare("SELECT room, txn_id, content, COALESCE(event_type, ?1) FROM outbox ORDER BY created_at")
            .map_err(|e| e.to_string())?;
        let rows = stmt
            .query_map([DEFAULT_OUTBOX_EVENT_TYPE], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
            .map_err(|e| e.to_string())?;
        for r in rows {
            all.push(r.map_err(|e| e.to_string())?);
        }
    }
    let mut out = Vec::new();
    for (room, txn_id, content, event_type) in all {
        match key {
            Some(key) => {
                if let Some(plain) = decrypt_outbox_content(&content, &txn_id, &room, key) {
                    out.push((room, txn_id, plain, event_type));
                } else if serde_json::from_str::<OutboxAtRestFile>(&content)
                    .map(|f| f.format == OUTBOX_AT_REST_FORMAT)
                    .unwrap_or(false)
                {
                    // Encrypted row the key cannot open: leave it in place.
                } else {
                    // Plaintext row from an older build: migrate to
                    // encrypted at rest, then hand the body to the caller.
                    let enc = encrypt_outbox_content(&content, &txn_id, &room, key)?;
                    conn.execute(
                        "UPDATE outbox SET content = ?1 WHERE txn_id = ?2",
                        rusqlite::params![enc, txn_id],
                    )
                    .map_err(|e| e.to_string())?;
                    out.push((room, txn_id, content, event_type));
                }
            }
            None => out.push((room, txn_id, content, event_type)),
        }
    }
    Ok(out)
}

pub fn outbox_delete(db_path: &str, txn_id: &str) -> Result<(), String> {
    let conn = outbox_open(db_path)?;
    conn.execute("DELETE FROM outbox WHERE txn_id = ?1", rusqlite::params![txn_id])
        .map_err(|e| e.to_string())?;
    // No WAL checkpoint here: the outbox db runs in rollback-journal ("delete") mode, so no -wal file is created. Should WAL ever be enabled in outbox_open, checkpoint again after this delete.
    // A held media send keeps its bytes next to the row: they go with it.
    held_media_remove_files(db_path, txn_id);
    Ok(())
}

pub(crate) fn abort_tombstone_put(db_path: &str, room: &str, txn_id: &str) -> Result<(), String> {
    let conn = outbox_open(db_path)?;
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64;
    conn.execute(
        "INSERT OR REPLACE INTO abort_redact_tombstone (room, txn_id, created_at) VALUES (?1, ?2, ?3)",
        rusqlite::params![room, txn_id, now],
    )
    .map_err(|e| e.to_string())?;
    Ok(())
}

pub(crate) fn abort_tombstone_delete(db_path: &str, txn_id: &str) -> Result<(), String> {
    let conn = outbox_open(db_path)?;
    conn.execute("DELETE FROM abort_redact_tombstone WHERE txn_id = ?1", rusqlite::params![txn_id])
        .map_err(|e| e.to_string())?;
    Ok(())
}

pub(crate) fn abort_tombstone_has(db_path: &str, txn_id: &str) -> Result<bool, String> {
    let conn = outbox_open(db_path)?;
    conn.prepare("SELECT 1 FROM abort_redact_tombstone WHERE txn_id = ?1")
        .and_then(|mut st| st.exists(rusqlite::params![txn_id]))
        .map_err(|e| e.to_string())
}

// empty-on-error: tombstones are only dropped from this list; none read, none dropped.
pub(crate) fn abort_tombstone_list(db_path: &str) -> Vec<(String, String)> {
    let Ok(conn) = outbox_open(db_path) else { return Vec::new() };
    let Ok(mut st) = conn.prepare("SELECT room, txn_id FROM abort_redact_tombstone ORDER BY created_at") else { return Vec::new() };
    st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))
        .map(|rows| rows.filter_map(|r| r.ok()).collect())
        .unwrap_or_default()
}


pub fn outbox_count(db_path: &str) -> Result<i64, String> {
    let conn = outbox_open(db_path)?;
    let n: i64 = conn
        .query_row("SELECT COUNT(*) FROM outbox", [], |r| r.get(0))
        .map_err(|e| e.to_string())?;
    Ok(n)
}

/// Flush pending outbox rows: resend each with its original txn_id.
pub async fn flush_outbox(bc: &BareChatClient, client: &Client) {
    let db = match &bc.db_path {
        Some(d) => d.clone(),
        None => return,
    };
    let rows = match outbox_list_typed_with_key(&db, bc.store_key.as_ref()) {
        Ok(r) => r,
        Err(_) => return,
    };
    // A row marked failed is the user's to retry or discard: replaying it here
    // would send the message the user was told had failed, and a later Retry
    // would then send it a second time.
    let Ok(failed) = outbox_failed_txns(&db) else { return };
    for (room_id, txn_id, content, event_type) in rows {
        if failed.contains(&txn_id) { continue; }
        // A held media send is replayed only by its own Retry (its bytes live
        // in a file, not in the row).
        if event_type == HELD_MEDIA_EVENT_TYPE { continue; }
        if let Ok(rid) = RoomId::parse(&room_id) {
            if let Some(room) = client.get_room(&rid) {
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(&content) {
                    // The send queue already holds this transaction and
                    // delivers it itself once enabled: enqueuing it again
                    // would put a second copy on the server.
                    let Ok((echoes, _)) = room.send_queue().subscribe().await else { continue };
                    if echoes.iter().any(|e| e.transaction_id.to_string() == txn_id) {
                        continue;
                    }
                    let owned: ruma_common::OwnedTransactionId = txn_id.clone().into();
                    let res = match send_event_cancellable(&bc.account, &room, &event_type, val, Some(owned), None).await {
                        Ok(Some(o)) => Ok(o),
                        Ok(None) => Err("send cancelled".to_string()),
                        Err(e) => Err(e),
                    };
                    if matches!(res, Ok(SendOutcome::Sent(_))) {
                        let _ = outbox_delete(&db, &txn_id);
                    }
                    // Taken by the queue and wedged: the queue holds it now.
                    if matches!(res, Ok(SendOutcome::Failed(_, _))) {
                        let _ = outbox_delete(&db, &txn_id);
                    }
                }
            }
        }
    }
}

/// Result of [`abort_pending_send`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum AbortOutcome {
    /// The send was still in the matrix-sdk send queue and was cancelled; the
    /// server will not receive it (an upload in progress is cancelled too).
    Aborted,
    /// The queue still knew the transaction, but `SendHandle::abort` answered
    /// `false`: the request had already gone out (or the echo vanished between
    /// the lookup and the abort), so it could not be taken back.
    AlreadySent,
    /// The request was in flight when the abort came. matrix-sdk cannot take
    /// it back; it saved a redaction to send once the server answers with an
    /// event id (`SendHandle::abort` still says `true`). The core cannot
    /// promise that redaction (the answer may never come while the server
    /// stored the event), so the wire word is `already_sent`: the app then
    /// awaits the confirmed twin and redacts it itself. The echo is hidden
    /// from the pending list from now on (see [aborted_txns]).
    InFlight,
    /// The queue holds no local echo with this transaction id: it was never
    /// queued in this room, was already confirmed and dropped from the queue,
    /// or was cancelled before.
    NotFound,
}

/// Transaction ids of `room_id`'s queued sends that were aborted while being
/// sent: matrix-sdk keeps a redaction as a dependent request of the send and
/// applies it once the server answers. Such an echo is still in the queue (and
/// in its local echo list) until then, but the user has deleted it.
pub(crate) async fn aborted_txns(client: &Client, room_id: &RoomId) -> Result<std::collections::HashSet<String>, String> {
    use matrix_sdk_base::store::DependentQueuedRequestKind;
    let deps = client.state_store().load_dependent_queued_requests(room_id).await.map_err(|e| e.to_string())?;
    Ok(deps.into_iter()
        .filter(|d| matches!(d.kind, DependentQueuedRequestKind::RedactEventWithReason { .. }))
        .map(|d| d.parent_transaction_id.to_string())
        .collect())
}

/// Cancels an own message that is still in `room_id`'s matrix-sdk send queue,
/// looked up by its transaction id.
///
/// `SendHandle::abort` (vendored matrix-sdk 0.18.0, src/send_queue/mod.rs)
/// returns `Ok(true)` if the event was removed from the queue before being
/// sent (for an event currently being sent it saves a redaction instead and
/// also returns true), `Ok(false)` if the request no longer exists in the
/// queue, i.e. it was already sent. For a media send the handle carries the
/// upload handles and `abort` first tries to cancel the file/thumbnail upload
/// and only then falls back to cancelling the event, so a plain event and a
/// media send are handled by the same call. Media echoes are
/// `LocalEchoContent::Event` too (see `barechat_get_pending_sends`).
///
/// This only touches the send queue. The caller that owns the sqlite outbox
/// row for this transaction must delete it too, or the next outbox flush
/// would enqueue the message again.
pub(crate) async fn abort_pending_send(
    client: &Client,
    room_id: &RoomId,
    txn_id: &str,
) -> Result<AbortOutcome, String> {
    let room = client.get_room(room_id).ok_or_else(|| "room not found".to_string())?;
    let (echoes, _updates) = room.send_queue().subscribe().await.map_err(|e| e.to_string())?;
    for echo in echoes {
        if echo.transaction_id.as_str() != txn_id {
            continue;
        }
        let LocalEchoContent::Event { send_handle, .. } = echo.content else {
            // Reactions and redactions have their own handles and are not a
            // message the user can cancel through this call.
            return Ok(AbortOutcome::NotFound);
        };
        let was_aborted = aborted_txns(client, room_id).await?.contains(txn_id);
        return match send_handle.abort().await.map_err(|e| e.to_string())? {
            // A redaction saved by this very abort (none was there before):
            // the request was being sent, nothing was taken back.
            true if !was_aborted && aborted_txns(client, room_id).await?.contains(txn_id) => Ok(AbortOutcome::InFlight),
            true => Ok(AbortOutcome::Aborted),
            false => Ok(AbortOutcome::AlreadySent),
        };
    }
    Ok(AbortOutcome::NotFound)
}

impl AbortOutcome {
    /// The wire word the Dart side matches on.
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            AbortOutcome::Aborted => "aborted",
            AbortOutcome::AlreadySent | AbortOutcome::InFlight => "already_sent",
            AbortOutcome::NotFound => "not_found",
        }
    }
}

/// Retries a wedged send of `room_id`'s send queue, looked up by its
/// transaction id. Returns "retried", "not_wedged" (the echo is not wedged),
/// "not_found" (no such echo) or "bytes_gone" (a media upload whose cached
/// bytes left the media store: nothing to upload any more).
///
/// matrix-sdk disables the whole queue on every send error and its sending
/// task sleeps while disabled, so the queue is re-enabled before
/// `SendHandle::unwedge`. No outbox row has to be touched: a send that the
/// queue accepted has had its row deleted already (see
/// `send_event_with_outbox_cancellable`), and the queue itself removes the
/// request once the server confirms it, so `flush_outbox` cannot resend it.
pub(crate) async fn retry_pending_send(
    state: &AccountState,
    client: &Client,
    room_id: &str,
    txn_id: &str,
) -> Result<&'static str, String> {
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| "room not found".to_string())?;
    let (echoes, _updates) = room.send_queue().subscribe().await.map_err(|e| e.to_string())?;
    let media = crate::timeline::media_send_states(client, &rid).await?;
    for echo in echoes {
        if echo.transaction_id.as_str() != txn_id {
            continue;
        }
        let LocalEchoContent::Event { send_handle, send_error, .. } = echo.content else {
            return Ok("not_found");
        };
        let ms = media.get(txn_id);
        if send_error.is_none() && ms.is_none_or(|m| m.error.is_none()) {
            return Ok("not_wedged");
        }
        if ms.is_some_and(|m| m.bytes_present == Some(false)) {
            return Ok("bytes_gone");
        }
        crate::e2ee_guard::enable_send_queue(state, client, false).await;
        send_handle.unwedge().await.map_err(|e| e.to_string())?;
        return Ok("retried");
    }
    Ok("not_found")
}

/// Автоматический re-drive recoverable network-сбросов после plain queue resume
/// (mechanism A). Самоотключённая по сетевой ошибке recoverable очередь будится
/// глобальным `set_enabled(true)`, но прерванная media-upload/dependent отправка
/// может остаться не передёрнутой; повторяем её тем же unwedge/retry, что ручной
/// [retry_pending_send], БЕЗ повторного `enable_send_queue` (вызываемся из
/// `enable_send_queue` уже после set_enabled, иначе пошёл бы повторный enable).
/// Только recoverable: у network-сброса `send_error` (QueueWedgeError) None;
/// unrecoverable wedges (403/token/...) не трогаем — их повторяет только ручной
/// retry_pending_send, чтобы сохранить контракт ручного retry wedged-отправки.
/// Лог — только счётчики.
pub(crate) async fn re_drive_recoverable_echoes(client: &Client, room_ids: &[ruma::OwnedRoomId]) {
    for room_id in room_ids {
        let Some(room) = client.get_room(room_id) else { continue; };
        let Ok((echoes, _updates)) = room.send_queue().subscribe().await else { continue; };
        let mut re_driven = 0usize;
        for echo in echoes {
            let LocalEchoContent::Event { send_handle, send_error, .. } = echo.content else {
                continue;
            };
            // QueueWedgeError Some = unrecoverable wedge (403/token/...): автоматически не трогаем.
            if send_error.is_some() {
                continue;
            }
            // not-wedged recoverable echo: unwedge шлёт notify + RetryEvent и передёргивает
            // dependent/upload; mark_as_unwedged для него no-op.
            if send_handle.unwedge().await.is_ok() {
                re_driven += 1;
            }
        }
        if re_driven > 0 {
            tracing::info!("queue_auto_recover: re_driven={re_driven}");
        }
    }
}

/// The SDK respawns sending only for rooms with a request of their own. One
/// whose upload has gone and whose event is still a dependent request (the
/// client closed between the two) would wait for the next send in that room:
/// opening its queue sends it.
pub(crate) async fn open_queues_with_dependents(client: &Client) {
    for room_id in rooms_with_dependents(client).await {
        if let Some(room) = client.get_room(&room_id) {
            let _ = room.send_queue().subscribe().await;
        }
    }
}

/// The joined rooms holding a dependent request.
pub(crate) async fn rooms_with_dependents(client: &Client) -> Vec<ruma::OwnedRoomId> {
    let mut found = Vec::new();
    for room in client.joined_rooms() {
        let store = client.state_store();
        if store.load_dependent_queued_requests(room.room_id()).await.is_ok_and(|d| !d.is_empty()) {
            found.push(room.room_id().to_owned());
        }
    }
    found
}

/// A failed outbox row of `room_id` (see [FAILED_BEFORE_QUEUE]) by its transaction id:
/// (content JSON, event type), None when there is none, an error when the outbox cannot be read.
pub(crate) fn failed_outbox_row(db: &str, key: Option<&[u8; 32]>, room_id: &str, txn_id: &str) -> Result<Option<(String, String)>, String> {
    if !outbox_failed_txns(db)?.iter().any(|t| t == txn_id) { return Ok(None); }
    Ok(outbox_list_typed_with_key(db, key)?
        .into_iter()
        .find(|(room, txn, _, _)| room == room_id && txn == txn_id)
        .map(|(_, _, content, event_type)| (content, event_type)))
}

/// Resends a send that failed before the queue took it, by its transaction id:
/// the same guards and the same queue as the first attempt, with the SAME
/// transaction id, so the server sees one event however many times the user
/// retries. "retried" once the queue holds it (or it was confirmed),
/// "blocked" (with the error text) when it fails before the queue again (the
/// row stays failed), "not_found" when no failed row has this id.
pub(crate) async fn retry_failed_outbox_send(
    state: &AccountState,
    db: &str,
    key: Option<&[u8; 32]>,
    client: &Client,
    room_id: &str,
    txn_id: &str,
) -> Result<(&'static str, Option<String>), String> {
    let Some((content, event_type)) = failed_outbox_row(db, key, room_id, txn_id)? else { return Ok(("not_found", None)) };
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| "room not found".to_string())?;
    if event_type == HELD_MEDIA_EVENT_TYPE {
        return retry_held_media_send(state, db, key, &room, room_id, txn_id).await;
    }
    let val: serde_json::Value = serde_json::from_str(&content).map_err(|e| e.to_string())?;
    let owned: ruma_common::OwnedTransactionId = txn_id.to_owned().into();
    crate::e2ee_guard::enable_send_queue(state, client, false).await;
    let res = send_event_cancellable(state, &room, &event_type, val, Some(owned), None).await;
    // Same settling as the first attempt: a send that fails before the queue
    // again keeps its failed row; anything else leaves the row gone.
    match crate::timeline::settle_outbox_row(Some(db), txn_id, res) {
        Ok(Some(SendOutcome::Failed(_, e))) if outbox_row_is_failed(db, txn_id) => Ok(("blocked", Some(e))),
        // Sent, queued, wedged in the queue (which holds it now), or sent with
        // the room key reaching nobody (the message exists): nothing is left
        // to retry from the row.
        _ => Ok(("retried", None)),
    }
}

/// [abort_pending_send] plus the sqlite outbox row. The row must go whenever
/// the message will not be sent by the queue (aborted, or the queue no longer
/// knows it): `flush_outbox` re-enqueues any row whose txn is not in the
/// queue, so a stale row would send the deleted message after all. On
/// `AlreadySent` the row stays: the request went out and the normal
/// confirmation path owns it. An in-flight send ([AbortOutcome::InFlight])
/// loses its row too: the queue holds the request and redacts it, and a row
/// left behind would be replayed as a second copy once the echo is gone.
/// For an in-flight abort we also record a tombstone so a later confirm of
/// that same txn (lost answer / retry) is followed by a redaction: never
/// "stored and not redacted".
pub(crate) async fn abort_pending_send_and_forget(
    client: &Client,
    db_path: Option<&str>,
    room_id: &RoomId,
    txn_id: &str,
) -> Result<AbortOutcome, String> {
    let out = abort_pending_send(client, room_id, txn_id).await?;
    if out != AbortOutcome::AlreadySent {
        if let Some(db) = db_path {
            outbox_delete(db, txn_id)?;
            if out == AbortOutcome::InFlight {
                let _ = abort_tombstone_put(db, room_id.as_str(), txn_id);
                spawn_abort_redact_watcher(client.clone(), db_path.map(|s| s.to_string()), room_id.to_owned(), txn_id.to_string());
            } else {
                let _ = abort_tombstone_delete(db, txn_id);
            }
        }
    }
    Ok(out)
}

/// If `txn_id` was aborted in flight (tombstone present), redact the
/// confirmed `event_id` so the message is never left stored-and-unredacted.
/// The tombstone is removed once the redaction is sent (or attempted for a
/// tombstone we own). Returns true when a tombstone was consumed.
pub(crate) async fn maybe_redact_aborted_confirm(
    db_path: Option<&str>,
    room: &Room,
    txn_id: &str,
    event_id: &ruma_common::OwnedEventId,
) -> bool {
    let Some(db) = db_path else { return false; };
    // The only chance to learn the event id: an unreadable outbox is asked again.
    let mut asked = abort_tombstone_has(db, txn_id);
    for _ in 0..3 {
        if asked.is_ok() { break; }
        tokio::time::sleep(std::time::Duration::from_secs(2)).await;
        asked = abort_tombstone_has(db, txn_id);
    }
    if asked != Ok(true) { return false; }
    match room.redact(event_id, None, None).await {
        Ok(_) => { let _ = abort_tombstone_delete(db, txn_id); true }
        Err(_) => {
            // Keep tombstone so a later reconcile/retry can attempt again.
            false
        }
    }
}

/// Watches the room send queue for a late confirm of an in-flight-aborted txn
/// and redacts it (tombstone must-redact-on-confirm). Needed when the answer
/// was lost: the send may succeed later after retries/reconnect, and no caller
/// is waiting on the outcome.
pub(crate) fn spawn_abort_redact_watcher(
    client: Client,
    db_path: Option<String>,
    room_id: ruma_common::OwnedRoomId,
    txn_id: String,
) {
    tokio::spawn(async move {
        let Some(room) = client.get_room(room_id.as_ref()) else { return; };
        let (_initial, mut updates) = match room.send_queue().subscribe().await {
            Ok(v) => v,
            Err(_) => return,
        };
        loop {
            match updates.recv().await {
                Ok(matrix_sdk::send_queue::RoomSendQueueUpdate::SentEvent { transaction_id, event_id })
                    if transaction_id.as_str() == txn_id.as_str() =>
                {
                    let _ = maybe_redact_aborted_confirm(db_path.as_deref(), &room, &txn_id, &event_id).await;
                    break;
                }
                Ok(matrix_sdk::send_queue::RoomSendQueueUpdate::CancelledLocalEvent { transaction_id })
                    if transaction_id.as_str() == txn_id.as_str() =>
                {
                    if let Some(db) = db_path.as_deref() { let _ = abort_tombstone_delete(db, &txn_id); }
                    break;
                }
                Ok(matrix_sdk::send_queue::RoomSendQueueUpdate::SendError { transaction_id, is_recoverable, .. })
                    if transaction_id.as_str() == txn_id.as_str() && !is_recoverable =>
                {
                    // Not stored on server (unrecoverable before confirm) — tombstone no longer needed.
                    if let Some(db) = db_path.as_deref() { let _ = abort_tombstone_delete(db, &txn_id); }
                    break;
                }
                Ok(_) => {}
                // The confirm may be among the lost updates: ask the queue.
                Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                    if let Some(event_id) = room.send_queue().sent_event_id(txn_id.as_str().into()) {
                        let _ = maybe_redact_aborted_confirm(db_path.as_deref(), &room, &txn_id, &event_id).await;
                        break;
                    }
                }
                Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
            }
        }
    });
}

/// Best-effort reconcile of in-flight-abort tombstones: if a tombstoned txn is
/// no longer in the send queue and has no dependent redact pending, it means
/// the send never landed (lost/cancelled) and the tombstone can be dropped.
/// (A landed+redacted case is cleared by [maybe_redact_aborted_confirm].)
pub(crate) async fn reconcile_abort_tombstones(db_path: Option<&str>, client: &Client) {
    let Some(db) = db_path else { return; };
    for (room_s, txn_id) in abort_tombstone_list(db) {
        let Ok(rid) = RoomId::parse(&room_s) else { let _ = abort_tombstone_delete(db, &txn_id); continue; };
        let Some(room) = client.get_room(&rid) else { continue; };
        let in_queue = room.send_queue().subscribe().await
            .map(|(echoes, _)| echoes.iter().any(|e| e.transaction_id.as_str() == txn_id))
            .unwrap_or(true);
        if in_queue { continue; }
        let has_dep_redact = aborted_txns(client, &rid).await.map(|s| s.contains(&txn_id)).unwrap_or(true);
        if !has_dep_redact {
            let _ = abort_tombstone_delete(db, &txn_id);
        }
    }
}

/// Cancels an own message still in the send queue, by transaction id (the
/// `local_id` a queued send reported, i.e. the `queued-<txn>` bubble's
/// suffix). Returns `{"outcome": "aborted" | "already_sent" | "not_found"}`
/// or `{"error": ...}`. Waits on the send queue's lock inside the call, so
/// the Dart side runs it off the UI isolate.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_abort_pending_send(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    txn_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room_str = ffi_core::cstr_arg!(bc, room_id);
    let txn = ffi_core::cstr_arg!(bc, txn_id);
    let Ok(rid) = RoomId::parse(room_str) else { return err_json("invalid room_id") };
    let Some(client) = bc.client.clone() else { return err_json("not logged in") };
    let db = bc.db_path.clone();
    let res = bc.rt.block_on(abort_pending_send_and_forget(&client, db.as_deref(), &rid, txn));
    match res {
        Ok(o) => to_c_string(&serde_json::json!({"outcome": o.as_str()}).to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

/// Sends a wedged own message again, by transaction id (the `transaction_id`
/// of a `barechat_get_pending_sends` entry whose `can_retry` is true). Returns
/// `{"result": "retried" | "not_wedged" | "not_found" | "bytes_gone"}` or
/// `{"error": ...}`. Waits on the send queue inside the call, so the Dart
/// side runs it off the UI isolate.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_retry_pending_send(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    txn_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room_str = ffi_core::cstr_arg!(bc, room_id);
    let txn = ffi_core::cstr_arg!(bc, txn_id);
    let Some(client) = bc.client.clone() else { return err_json("not logged in") };
    let db = bc.db_path.clone();
    let key = bc.store_key;
    let account = bc.account.clone();
    let res = bc.rt.block_on(async {
        match retry_pending_send(&account, &client, room_str, txn).await? {
            // Not in the queue: a send that failed before the queue took it is
            // a failed outbox row.
            "not_found" => match db.as_deref() {
                Some(db) => retry_failed_outbox_send(&account, db, key.as_ref(), &client, room_str, txn).await,
                None => Ok(("not_found", None)),
            },
            r => Ok((r, None)),
        }
    });
    match res {
        Ok((r, None)) => to_c_string(&serde_json::json!({"result": r}).to_string()),
        // "blocked": the send fails before the queue again; the text says why.
        Ok((r, Some(e))) => to_c_string(&serde_json::json!({"result": r, "reason": e}).to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}


// ---------------------------------------------------------------------------
// Media sends that failed before the send queue took them.
//
// The queue persists a media send's bytes itself, but only once it holds the
// request. A failure before that (the e2ee guard, the queue subscription, a
// video-note upload, a queue or store error, an unreadable argument) used to
// leave the bytes in the caller's memory alone. The core keeps them instead:
// an outbox row of event type [HELD_MEDIA_EVENT_TYPE], marked failed like a
// text send's, whose body is the send's parameters, and the bytes (and the
// thumbnail) in `<db_path>/held_media/<txn>.bin` / `.thumb`, encrypted under
// the store key exactly when the outbox rows are.
// ---------------------------------------------------------------------------

/// Event type of an outbox row that holds a media send (never sent as an event).
pub(crate) const HELD_MEDIA_EVENT_TYPE: &str = "org.barechat.held_media";

/// Everything a media send needs to be made again.
pub(crate) struct HeldMediaSource {
    pub(crate) room_id: String,
    pub(crate) fname: String,
    pub(crate) mime: String,
    pub(crate) caption: String,
    pub(crate) reply_event_id: String,
    pub(crate) info_json: String,
    pub(crate) thumb_mime: String,
    pub(crate) data: Vec<u8>,
    pub(crate) thumb: Option<Vec<u8>>,
}

fn held_media_path(db_path: &str, txn_id: &str, ext: &str) -> Option<std::path::PathBuf> {
    // The txn comes from the caller: never let it name a path outside the folder.
    if txn_id.is_empty() || !txn_id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_') { return None; }
    Some(std::path::Path::new(db_path).join("held_media").join(format!("{txn_id}.{ext}")))
}

/// Removes the byte files of the held media send `txn_id` (no-op when there are none).
pub(crate) fn held_media_remove_files(db_path: &str, txn_id: &str) {
    for ext in ["bin", "thumb"] {
        if let Some(p) = held_media_path(db_path, txn_id, ext) { let _ = std::fs::remove_file(p); }
    }
}

/// True when the byte file of the held media send `txn_id` exists.
pub(crate) fn held_media_file_exists(db_path: &str, txn_id: &str) -> bool {
    // A file that cannot be asked about is not a missing one.
    held_media_path(db_path, txn_id, "bin").is_some_and(|p| p.try_exists().unwrap_or(true))
}

fn write_held_file(db: &str, txn_id: &str, room: &str, ext: &str, bytes: &[u8], key: Option<&[u8; 32]>) -> Result<(), String> {
    let path = held_media_path(db, txn_id, ext).ok_or_else(|| "bad transaction id".to_string())?;
    std::fs::create_dir_all(path.parent().expect("has a parent")).map_err(|e| e.to_string())?;
    let aad_room = format!("{room}#{ext}");
    match key {
        Some(key) => {
            let text = encrypt_outbox_content(&BASE64_STANDARD.encode(bytes), txn_id, &aad_room, key)?;
            std::fs::write(path, text).map_err(|e| e.to_string())
        }
        None => std::fs::write(path, bytes).map_err(|e| e.to_string()),
    }
}

/// Ok(None) only when there is no such file; anything else unreadable is an error.
fn read_held_file(db: &str, txn_id: &str, room: &str, ext: &str, key: Option<&[u8; 32]>) -> Result<Option<Vec<u8>>, String> {
    let path = held_media_path(db, txn_id, ext).ok_or_else(|| "bad transaction id".to_string())?;
    let raw = match std::fs::read(path) {
        Ok(raw) => raw,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(format!("held file not read: {e}")),
    };
    let Some(key) = key else { return Ok(Some(raw)) };
    let unreadable = || "held file not decrypted".to_string();
    let text = String::from_utf8(raw).map_err(|_| unreadable())?;
    let plain = decrypt_outbox_content(&text, txn_id, &format!("{room}#{ext}"), key).ok_or_else(unreadable)?;
    BASE64_STANDARD.decode(plain).map(Some).map_err(|_| unreadable())
}

fn held_msgtype(mime: &str) -> &'static str {
    match mime.split('/').next().unwrap_or("") {
        "image" => "m.image",
        "video" => "m.video",
        "audio" => "m.audio",
        _ => "m.file",
    }
}

/// Keeps a media send that failed before the queue took it, under a fresh
/// transaction id: the byte files first, then the outbox row marked failed
/// (so a row never exists without its bytes). Returns the transaction id; on
/// any error nothing is left behind.
pub(crate) fn held_media_store(db: &str, key: Option<&[u8; 32]>, src: &HeldMediaSource) -> Result<String, String> {
    held_media_store_as(db, key, src, ruma_common::TransactionId::new().as_str())
}

/// The unsent entry of a file whose bytes are gone: named in its chat, with
/// nothing to retry.
pub(crate) fn held_entry_without_file(db: &str, key: Option<&[u8; 32]>, src: &HeldMediaSource, txn: &str) -> Result<String, String> {
    let body = if src.caption.is_empty() { src.fname.clone() } else { src.caption.clone() };
    let content = serde_json::json!({"body": body, "msgtype": held_msgtype(&src.mime), "filename": src.fname});
    outbox_insert_typed(db, &src.room_id, &content.to_string(), Some(txn), key, HELD_MEDIA_EVENT_TYPE)?;
    outbox_mark_failed(db, txn, FAILED_BEFORE_QUEUE)?;
    Ok(txn.to_owned())
}

/// [held_media_store] under a transaction id already chosen for the send.
pub(crate) fn held_media_store_as(db: &str, key: Option<&[u8; 32]>, src: &HeldMediaSource, txn: &str) -> Result<String, String> {
    let txn = txn.to_owned();
    let result = (|| {
        write_held_file(db, &txn, &src.room_id, "bin", &src.data, key)?;
        if let Some(t) = &src.thumb { write_held_file(db, &txn, &src.room_id, "thumb", t, key)?; }
        // The caller's cancel token belongs to the attempt that failed.
        let mut info: serde_json::Value = serde_json::from_str(&src.info_json).unwrap_or_else(|_| serde_json::json!({}));
        if let Some(o) = info.as_object_mut() { o.remove("send_token"); } else { info = serde_json::json!({}); }
        let body = if src.caption.is_empty() { src.fname.clone() } else { src.caption.clone() };
        let content = serde_json::json!({
            "body": body,
            "msgtype": held_msgtype(&src.mime),
            "mime": src.mime,
            "filename": src.fname,
            "caption": src.caption,
            "reply_event_id": src.reply_event_id,
            "info": info,
            "thumb_mime": src.thumb_mime,
            "has_thumb": src.thumb.is_some(),
        });
        outbox_insert_typed(db, &src.room_id, &content.to_string(), Some(&txn), key, HELD_MEDIA_EVENT_TYPE)?;
        outbox_mark_failed(db, &txn, FAILED_BEFORE_QUEUE)
    })();
    match result {
        Ok(()) => Ok(txn),
        Err(e) => {
            let _ = outbox_delete(db, &txn);
            Err(e)
        }
    }
}

/// Reads a held media send back: the parameters from its failed row, the bytes from its files.
/// Ok(None): nothing to send again. Err: the outbox or the file could not be
/// read, nothing is known and nothing may be dropped.
pub(crate) fn held_media_load(db: &str, key: Option<&[u8; 32]>, room_id: &str, txn_id: &str) -> Result<Option<HeldMediaSource>, String> {
    let Some((content, event_type)) = failed_outbox_row(db, key, room_id, txn_id)? else { return Ok(None) };
    held_media_source(db, key, room_id, txn_id, &content, &event_type)
}

fn held_media_source(db: &str, key: Option<&[u8; 32]>, room_id: &str, txn_id: &str, content: &str, event_type: &str) -> Result<Option<HeldMediaSource>, String> {
    if event_type != HELD_MEDIA_EVENT_TYPE { return Ok(None); }
    let v: serde_json::Value = serde_json::from_str(content).map_err(|e| format!("held row not read: {e}"))?;
    let s = |k: &str| v.get(k).and_then(|x| x.as_str()).unwrap_or("").to_string();
    let Some(data) = read_held_file(db, txn_id, room_id, "bin", key)? else { return Ok(None) };
    // A lost thumbnail does not lose the file: it goes without one.
    let thumb = if v.get("has_thumb").and_then(|b| b.as_bool()).unwrap_or(false) {
        read_held_file(db, txn_id, room_id, "thumb", key)?
    } else { None };
    Ok(Some(HeldMediaSource {
        room_id: room_id.to_string(),
        fname: s("filename"),
        mime: s("mime"),
        caption: s("caption"),
        reply_event_id: s("reply_event_id"),
        info_json: v.get("info").map(|i| i.to_string()).unwrap_or_else(|| "{}".to_string()),
        thumb_mime: s("thumb_mime"),
        data,
        thumb,
    }))
}

/// [retry_failed_outbox_send] for a held media send: the same media send path
/// as the first attempt (same guards, the SDK's upload queue), made from the
/// stored bytes under the SAME transaction id. "retried" once the queue holds
/// it (or it was confirmed); "blocked" (with the error text) when it fails
/// before the queue again, the row and the bytes staying; "bytes_gone" when
/// the stored bytes can no longer be read (the row is dropped then: there is
/// nothing left to send).
async fn retry_held_media_send(
    state: &AccountState,
    db: &str,
    key: Option<&[u8; 32]>,
    room: &Room,
    room_id: &str,
    txn_id: &str,
) -> Result<(&'static str, Option<String>), String> {
    let Some(src) = held_media_load(db, key, room_id, txn_id)? else {
        let _ = outbox_delete(db, txn_id);
        return Ok(("bytes_gone", None));
    };
    let args = match crate::media_send::prepare_media_send(
        src.fname, src.mime, src.caption, src.reply_event_id, src.info_json, src.thumb_mime, src.data, src.thumb,
    ) {
        Ok(a) => a,
        // Unusable parameters stay unusable: the row stays for Discard.
        Err(e) => return Ok(("blocked", Some(e))),
    };
    let hold = crate::media_send::MediaHold::existing(db, key, txn_id);
    crate::e2ee_guard::enable_send_queue(state, &room.client(), false).await;
    let out = crate::media_send::run_media_send_held(
        state, room.clone(), args, crate::media_send::MEDIA_SEND_WAIT, Duration::ZERO, Some(&hold),
    ).await;
    match out {
        // Back before the queue: the row is still there, failed.
        Ok(crate::media_send::MediaSendOutcome::Failed(_, e)) if outbox_row_is_failed(db, txn_id) => Ok(("blocked", Some(e))),
        // The send ended after the queue took it (the room key reached nobody):
        // the event exists, nothing is left to retry.
        Err(_) => Ok(("retried", None)),
        // Queued, sent, wedged in the queue (which holds it now) or cancelled.
        Ok(_) => Ok(("retried", None)),
    }
}

#[cfg(test)]
mod unreadable_outbox_tests {
    use super::*;

    fn held(db: &str, thumb: bool) -> String {
        held_media_store(db, None, &HeldMediaSource {
            room_id: "!r:localhost".into(), fname: "a.png".into(), mime: "image/png".into(),
            caption: String::new(), reply_event_id: String::new(), info_json: "{}".into(),
            thumb_mime: "image/png".into(), data: vec![1; 8], thumb: thumb.then(|| vec![2; 4]),
        }).expect("held")
    }

    fn folder(name: &str) -> String {
        let d = std::env::temp_dir().join(format!("bc-outbox-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d.to_str().unwrap().to_owned()
    }

    /// A writer holding the file past the wait: an error, not an empty list.
    #[test]
    fn a_locked_outbox_does_not_empty_the_failed_list() {
        let db = folder("long");
        let txn = held(&db, false);
        let writer = outbox_open(&db).unwrap();
        writer.execute_batch("BEGIN EXCLUSIVE; UPDATE outbox SET created_at = 1;").unwrap();
        assert!(outbox_failed_txns(&db).is_err());
        writer.execute_batch("ROLLBACK").unwrap();
        assert_eq!(outbox_failed_txns(&db), Ok(vec![txn]));
        let _ = std::fs::remove_dir_all(db);
    }

    /// An outbox that cannot be read is an error, never "nothing there".
    #[test]
    fn an_unreadable_outbox_is_an_error_not_an_empty_one() {
        let db = folder("broken");
        let txn = held(&db, false);
        std::fs::write(format!("{db}/outbox.sqlite3"), [7u8; 4096]).unwrap();
        assert!(outbox_failed_txns(&db).is_err());
        assert!(held_media_load(&db, None, "!r:localhost", &txn).is_err());
        assert!(abort_tombstone_has(&db, &txn).is_err());
        assert!(outbox_row_is_failed(&db, &txn), "kept until it can be read");
        let _ = std::fs::remove_dir_all(db);
    }

    /// Only a file proven absent is "gone"; a lost thumbnail does not take it.
    #[test]
    fn held_bytes_are_gone_only_when_the_file_is() {
        let db = folder("bytes");
        let txn = held(&db, true);
        let file = |ext: &str| format!("{db}/held_media/{txn}.{ext}");
        let load = || held_media_load(&db, None, "!r:localhost", &txn);
        std::fs::remove_file(file("thumb")).unwrap();
        assert!(load().unwrap().is_some_and(|s| s.thumb.is_none() && s.data.len() == 8));
        std::fs::remove_file(file("bin")).unwrap();
        std::fs::create_dir(file("bin")).unwrap();
        assert!(load().is_err(), "unreadable, not gone");
        std::fs::remove_dir(file("bin")).unwrap();
        assert!(load().unwrap().is_none());
        let _ = std::fs::remove_dir_all(db);
    }
}
