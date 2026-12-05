// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

pub(crate) const OUTBOX_SCHEMA: &str = "CREATE TABLE IF NOT EXISTS outbox (room TEXT NOT NULL, txn_id TEXT NOT NULL PRIMARY KEY, content TEXT NOT NULL, created_at INTEGER NOT NULL);";

/// The one place that opens `<db_path>/outbox.sqlite3`. Turns on
/// `secure_delete` so freed pages of deleted rows are overwritten with zeros
/// (the bundled SQLite used on Android leaves it off), and makes sure the
/// table exists.
pub(crate) fn outbox_open(db_path: &str) -> Result<rusqlite::Connection, String> {
    let path = std::path::Path::new(db_path).join("outbox.sqlite3");
    let conn = rusqlite::Connection::open(path).map_err(|e| e.to_string())?;
    conn.execute_batch("PRAGMA secure_delete=ON;").map_err(|e| e.to_string())?;
    conn.execute_batch(OUTBOX_SCHEMA).map_err(|e| e.to_string())?;
    // A table made by an older build has no event_type column: add it (rows
    // already there keep NULL, which reads as an ordinary message).
    let has_type: bool = conn
        .prepare("SELECT 1 FROM pragma_table_info('outbox') WHERE name = 'event_type'")
        .and_then(|mut st| st.exists([]))
        .map_err(|e| e.to_string())?;
    if !has_type {
        conn.execute_batch("ALTER TABLE outbox ADD COLUMN event_type TEXT;").map_err(|e| e.to_string())?;
    }
    Ok(conn)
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
    Ok(())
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
    for (room_id, txn_id, content, event_type) in rows {
        if let Ok(rid) = RoomId::parse(&room_id) {
            if let Some(room) = client.get_room(&rid) {
                if let Ok(val) = serde_json::from_str::<serde_json::Value>(&content) {
                    // The send queue already holds this transaction and
                    // delivers it itself once enabled: enqueuing it again
                    // would put a second copy on the server.
                    if let Ok((echoes, _)) = room.send_queue().subscribe().await {
                        if echoes.iter().any(|e| e.transaction_id.to_string() == txn_id) {
                            continue;
                        }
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
    /// The queue holds no local echo with this transaction id: it was never
    /// queued in this room, was already confirmed and dropped from the queue,
    /// or was cancelled before.
    NotFound,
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
        return match send_handle.abort().await.map_err(|e| e.to_string())? {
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
            AbortOutcome::AlreadySent => "already_sent",
            AbortOutcome::NotFound => "not_found",
        }
    }
}

/// [abort_pending_send] plus the sqlite outbox row. The row must go whenever
/// the message will not be sent by the queue (aborted, or the queue no longer
/// knows it): `flush_outbox` re-enqueues any row whose txn is not in the
/// queue, so a stale row would send the deleted message after all. On
/// `AlreadySent` the row stays: the request went out and the normal
/// confirmation path owns it.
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
        }
    }
    Ok(out)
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
