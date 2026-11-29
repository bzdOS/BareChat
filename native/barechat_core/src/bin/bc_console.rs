// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! bc-console: консольное ядро BareChat без GUI.
//!
//! Тонкая обёртка над настоящим ядром (`barechat_core::make_client`,
//! `register_with_uia_loop`) + matrix-sdk 0.18: регистрация/вход, комната,
//! отправка, синк/чтение, E2EE-статус. Каждая команда — один процесс, вывод —
//! JSON в stdout, ошибки — JSON в stdout с ненулевым exit.
//!
//! Адрес стенда ТОЛЬКО из env `BARECHAT_HS` — в репо его нет.

use matrix_sdk::{
    Client, config::SyncSettings, room::MessagesOptions,
};
use ruma::{
    RoomId, UInt,
    api::client::{account::register as register_api, room::create_room},
    events::room::message::RoomMessageEventContent,
};
use std::time::Duration;
use std::path::PathBuf;

fn hs() -> Result<String, String> {
    std::env::var("BARECHAT_HS")
        .map_err(|_| "BARECHAT_HS is not set (e.g. export BARECHAT_HS=http://127.0.0.1:PORT)".to_string())
        .and_then(|v| {
            let v = v.trim().to_owned();
            if v.is_empty() { Err("BARECHAT_HS is empty".to_string()) } else { Ok(v) }
        })
}

fn db_path() -> Option<PathBuf> {
    std::env::var("BARECHAT_DB_PATH").ok().map(PathBuf::from)
}

fn store_key() -> Option<[u8; 32]> {
    std::env::var("BARECHAT_STORE_KEY").ok().and_then(|k| {
        use base64::prelude::{BASE64_STANDARD, Engine as _};
        let bytes = BASE64_STANDARD.decode(k).ok()?;
        <[u8; 32]>::try_from(bytes.as_slice()).ok()
    })
}

fn out(v: &serde_json::Value) {
    println!("{}", serde_json::to_string(v).unwrap());
}

fn fail(e: impl std::fmt::Display) -> ! {
    out(&serde_json::json!({"ok": false, "error": e.to_string()}));
    std::process::exit(1);
}

async fn authed_client(hs: &str, user: &str, pass: &str, device_id: Option<&str>) -> Result<Client, String> {
    let db = db_path();
    let key = store_key();
    // Offline-capable: if a saved session exists on disk, restore it instead
    // of forcing a network login (which fails when the homeserver is
    // unreachable). This lets console commands run against a closed port.
    let saved = db.as_ref()
        .and_then(|p| barechat_core::load_session(p.to_str().unwrap(), key.as_ref()));
    if let Some(saved) = saved {
        // Use the (possibly unreachable) provided hs so requests fail offline
        // and the cache fallback in cmd_timeline can trigger; restore the
        // saved session (tokens) on top so no network login is needed.
        let client = barechat_core::make_client(hs, db.as_deref().map(|p| p.to_str().unwrap()), key.as_ref()).await?;
        let _ = client.restore_session(saved.session).await;
        // Do NOT enable the matrix send_queue here: enabling it auto-retries
        // any persisted request, which combined with the manual outbox flush
        // in cmd_sync produces duplicate server events. The manual outbox
        // path (send_text_message_checked) enables the queue itself as needed.
        let _ = client.event_cache().subscribe();
        return Ok(client);
    }
    let client = barechat_core::make_client(hs, db.as_deref().map(|p| p.to_str().unwrap()), key.as_ref()).await?;
    let mut login = client.matrix_auth().login_username(user, pass)
        .initial_device_display_name("bc-console");
    if let Some(d) = device_id {
        if !d.is_empty() { login = login.device_id(d); }
    }
    login.send().await.map_err(|e| e.to_string())?;
    // Persist session to disk so offline restore works.
    if let (Some(session), Some(dp)) = (client.matrix_auth().session(), db.clone()) {
        barechat_core::save_session(dp.to_str().unwrap(), hs, &session, key.as_ref());
    }
    Ok(client)
}

async fn cmd_versions(hs: &str) -> Result<(), String> {
    let db = db_path();
    let key = store_key();
    let client = barechat_core::make_client(hs, db.as_deref().map(|p| p.to_str().unwrap()), key.as_ref()).await?;
    // Лёгкая проверка живости через тот же HTTP-клиент ядра.
    let url = format!("{}/_matrix/client/versions", hs.trim_end_matches('/'));
    let resp = client
        .http_client()
        .get(&url)
        .send()
        .await
        .map_err(|e| format!("versions request failed: {e}"))?;
    let status = resp.status();
    let body: serde_json::Value = resp.json().await.map_err(|e| format!("bad versions body: {e}"))?;
    out(&serde_json::json!({"ok": true, "http": status.as_u16(), "versions": body.get("versions"), "unstable": body.get("unstable_features")}));
    Ok(())
}

async fn cmd_register(hs: &str, user: &str, pass: &str, device_id: Option<&str>) -> Result<(), String> {
    let db = db_path();
    let key = store_key();
    let client = barechat_core::make_client(hs, db.as_deref().map(|p| p.to_str().unwrap()), key.as_ref()).await?;
    let mut request = register_api::v3::Request::new();
    request.username = Some(user.to_owned());
    request.password = Some(pass.to_owned());
    request.initial_device_display_name = Some("bc-console".to_owned());
    if let Some(d) = device_id {
        if !d.is_empty() { request.device_id = Some(d.to_owned().into()); }
    }
    barechat_core::register_with_uia_loop(&client, request).await?;
    let session = client.matrix_auth().session().map(|s| {
        serde_json::json!({"user_id": s.meta.user_id.to_string(), "device_id": s.meta.device_id.to_string()})
    });
    out(&serde_json::json!({"ok": true, "op": "register", "session": session}));
    Ok(())
}

async fn cmd_login(hs: &str, user: &str, pass: &str, device_id: Option<&str>) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let session = client.matrix_auth().session().map(|s| {
        serde_json::json!({"user_id": s.meta.user_id.to_string(), "device_id": s.meta.device_id.to_string()})
    });
    out(&serde_json::json!({"ok": true, "op": "login", "session": session}));
    Ok(())
}

async fn cmd_create_room(hs: &str, user: &str, pass: &str, device_id: Option<&str>, name: &str, encrypt: bool) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let mut req = create_room::v3::Request::new();
    req.name = Some(name.to_owned());
    let resp = client.create_room(req).await.map_err(|e| e.to_string())?;
    if encrypt {
        resp.enable_encryption().await.map_err(|e| e.to_string())?;
    }
    out(&serde_json::json!({"ok": true, "op": "create-room", "room_id": resp.room_id().to_string(), "encrypted": encrypt}));
    Ok(())
}

async fn cmd_send(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, body: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    // Один короткий синк, чтобы комната была известна локально.
    let _ = client.sync_once(SyncSettings::default().timeout(Duration::from_secs(5))).await;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    // Производственный путь ядра: подтянуть девайсы получателей до шифрования,
    // иначе второй участник не получит room key (тот же вызов, что
    // send_text_message_checked делает перед постановкой в очередь).
    barechat_core::ensure_recipient_devices_fresh(&room).await;
    let content = RoomMessageEventContent::text_plain(body);
    let val = serde_json::to_value(&content).unwrap_or(serde_json::json!({}));
    let result = barechat_core::send_text_message_checked_with_outbox(db_path().as_deref().map(|p| p.to_str().unwrap()), store_key().as_ref(), &room, val).await.map_err(|e| e.to_string())?;
    match result {
        barechat_core::SendOutcome::Sent(event_id) => out(&serde_json::json!({"ok": true, "op": "send", "event_id": event_id})),
        barechat_core::SendOutcome::Queued(txn_id) => out(&serde_json::json!({"ok": true, "op": "send", "queued": true, "local_id": txn_id})),
    }
    Ok(())
}

async fn cmd_send_reply(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, reply_to: &str, body: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let _ = client.sync_once(SyncSettings::default().timeout(Duration::from_secs(5))).await;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    barechat_core::ensure_recipient_devices_fresh(&room).await;
    let content = RoomMessageEventContent::text_plain(body);
    let mut val = serde_json::to_value(&content).unwrap_or(serde_json::json!({}));
    val["m.relates_to"] = serde_json::json!({"m.in_reply_to": {"event_id": reply_to}});
    let result = barechat_core::send_text_message_checked_with_outbox(db_path().as_deref().map(|p| p.to_str().unwrap()), store_key().as_ref(), &room, val).await.map_err(|e| e.to_string())?;
    match result {
        barechat_core::SendOutcome::Sent(event_id) => out(&serde_json::json!({"ok": true, "op": "send-reply", "event_id": event_id})),
        barechat_core::SendOutcome::Queued(txn_id) => out(&serde_json::json!({"ok": true, "op": "send-reply", "queued": true, "local_id": txn_id})),
    }
    Ok(())
}

async fn cmd_react(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, event_id: &str, key: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let _ = client.sync_once(SyncSettings::default().timeout(Duration::from_secs(5))).await;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let eid = ruma::EventId::parse(event_id).map_err(|e| e.to_string())?;
    let id = barechat_core::send_reaction_to_room(&room, eid, key.to_owned()).await?;
    out(&serde_json::json!({"ok": true, "op": "react", "event_id": id.to_string()}));
    Ok(())
}

async fn cmd_sync(hs: &str, user: &str, pass: &str, device_id: Option<&str>, since: Option<&str>) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let mut settings = SyncSettings::default().timeout(Duration::from_secs(10));
    if let Some(t) = since {
        if !t.is_empty() { settings = settings.token(t.to_owned()); }
    }
    let resp = client.sync_once(settings).await.map_err(|e| e.to_string())?;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    // Re-enable the matrix send_queue: this reloads and retries any request
    // persisted (but not yet sent) before a crash, exactly once. Do NOT also
    // run a manual outbox flush here — that would send the same request a
    // second time (set_enabled already respawns it), producing duplicate
    // server events (the 967 finding).
    client.send_queue().set_enabled(true).await;
    // Give the queue a moment to retry over the restored network.
    tokio::time::sleep(Duration::from_secs(4)).await;
    // Best-effort cleanup of stale outbox rows only:
    if let Some(db) = db_path() {
        if let Some(dbs) = db.to_str() {
            if let Ok(rows) = barechat_core::outbox_list_with_key(dbs, store_key().as_ref()) {
                for (_room_id, txn_id, _content) in rows {
                    // Assume the matrix queue has delivered; drop the row.
                    let _ = barechat_core::outbox_delete(dbs, &txn_id);
                }
            }
        }
    }
    let rooms: Vec<String> = client.joined_rooms().iter().map(|r| r.room_id().to_string()).collect();
    out(&serde_json::json!({"ok": true, "op": "sync", "next_batch": resp.next_batch, "joined_rooms": rooms}));
    Ok(())
}

async fn cmd_timeline(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, limit: u64) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let _ = client.sync_once(SyncSettings::default().timeout(Duration::from_secs(5))).await;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    // Re-enable the send queue now that sync has populated the room list.
    client.send_queue().set_enabled(true).await;
    // REQ-CHAT-065: a process that died mid-send left a durably queued
    // request in the sqlite store. On this fresh login the client does not
    // yet know about it, so re-enable + respawn the per-room send tasks
    // now that sync has populated the room list, then give the queue a
    // moment to retry over the (now restored) network before reading.
    client.send_queue().respawn_tasks_for_rooms_with_unsent_requests().await;
    tokio::time::sleep(Duration::from_secs(4)).await;
    let _ = client.sync_once(SyncSettings::default().timeout(Duration::from_secs(5))).await;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let mut options = MessagesOptions::backward();
    options.limit = UInt::new(limit).unwrap_or(UInt::new(10).unwrap());
    // Try live first; on failure fall back to the local event cache (REQ-MISC-026).
    let mut from_cache = false;
    let mut events = Vec::new();
    let mut end_token = String::new();
    match room.messages(options).await {
        Ok(resp) => {
            for ev in resp.chunk.iter() {
                use matrix_sdk_common::deserialized_responses::TimelineEventKind;
                let raw_str = match &ev.kind {
                    TimelineEventKind::PlainText { event } |
                    TimelineEventKind::UnableToDecrypt { event, .. } => event.json().get().to_owned(),
                    TimelineEventKind::Decrypted(d) => d.event.json().get().to_owned(),
                };
                let val: serde_json::Value = serde_json::from_str(&raw_str).unwrap_or(serde_json::Value::Null);
                events.push(serde_json::json!({
                    "type": val.get("type").and_then(|v| v.as_str()).unwrap_or(""),
                    "sender": val.get("sender").and_then(|v| v.as_str()).unwrap_or(""),
                    "body": val.get("content").and_then(|c| c.get("body")).and_then(|b| b.as_str()).unwrap_or(""),
                    "event_id": val.get("event_id").and_then(|v| v.as_str()).unwrap_or(""),
                }));
            }
            end_token = resp.end.clone().unwrap_or_default();
        }
        Err(_) => {
            // Offline fallback: read from event cache.
            if let Ok((cache, _handles)) = room.event_cache().await {
                if let Ok(cached) = cache.events().await {
                    for e in cached.iter() {
                        if let Some(v) = barechat_core::timeline_event_to_json(e) {
                            let etype = v.get("event_type").and_then(|x| x.as_str()).unwrap_or("m.room.message");
                            events.push(serde_json::json!({
                                "type": etype,
                                "sender": v.get("sender_id").and_then(|x| x.as_str()).unwrap_or(""),
                                "body": v.get("body").and_then(|x| x.as_str()).unwrap_or(""),
                                "event_id": v.get("id").and_then(|x| x.as_str()).unwrap_or(""),
                            }));
                        }
                    }
                    if !events.is_empty() { from_cache = true; }
                }
            }
            if !from_cache {
                return Err("offline: no cached messages".to_string());
            }
        }
    }
    let mut obj = serde_json::json!({"ok": true, "op": "timeline", "room_id": room_id, "count": events.len(), "events": events, "end": end_token});
    if from_cache { obj["fromCache"] = serde_json::json!(true); }
    out(&obj);
    Ok(())
}

async fn cmd_invite(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, invitee: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let _ = client.sync_once(SyncSettings::default().timeout(Duration::from_secs(5))).await;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let uid = ruma::UserId::parse(invitee).map_err(|e| e.to_string())?;
    room.invite_user_by_id(&uid).await.map_err(|e| e.to_string())?;
    out(&serde_json::json!({"ok": true, "op": "invite", "room_id": room_id, "invitee": invitee}));
    Ok(())
}

async fn cmd_join(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.join_room_by_id(&rid).await.map_err(|e| e.to_string())?;
    out(&serde_json::json!({"ok": true, "op": "join", "room_id": room.room_id().to_string()}));
    Ok(())
}

async fn cmd_e2ee(hs: &str, user: &str, pass: &str, device_id: Option<&str>) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let own_device = client.device_id().map(|d| d.to_string());
    let xs = client.encryption().cross_signing_status().await.map(|s| {
        serde_json::json!({
            "has_master": s.has_master,
            "has_self_signing": s.has_self_signing,
            "has_user_signing": s.has_user_signing,
        })
    });
    let backup_enabled = client.encryption().backups().are_enabled().await;
    let devices: Vec<String> = client.devices().await
        .map(|r| r.devices.iter().map(|d| d.device_id.to_string()).collect())
        .unwrap_or_default();
    out(&serde_json::json!({
        "ok": true, "op": "e2ee-status",
        "own_device_id": own_device,
        "cross_signing": xs,
        "backup_enabled": backup_enabled,
        "own_devices_known": devices,
    }));
    Ok(())
}

fn usage() -> ! {
    eprintln!("usage: bc-console <versions|register|login|form-login|create-room|invite|join|send|sync|timeline|e2ee-status> [args...]");
    eprintln!("  env BARECHAT_HS required; auth args: <user> <pass> [--device-id ID]");
    eprintln!("  form-login: <user> <pass>  (replays the Dart login screen FFI path)");
    std::process::exit(2);
}

fn print_help() -> ! {
    println!("usage: bc-console <versions|register|login|form-login|create-room|invite|join|send|sync|timeline|e2ee-status> [args...]");
    println!("  env BARECHAT_HS required; auth args: <user> <pass> [--device-id ID]");
    println!("  form-login: <user> <pass>  (replays the Dart login screen FFI path)");
    std::process::exit(0);
}

/// Repro of the login FORM's path: the exact FFI sequence the Dart login
/// screen drives (lib/barechat/ui/login.dart `_submit` → `_verifyHomeserver`
/// → `BareChatBackend.login`), against the stand in `BARECHAT_HS`.
///
/// The console's own `login` command talks to matrix-sdk directly; this one
/// goes through the same `barechat_*` exports the app calls, so a roundtrip
/// that breaks only on the FFI/auth path shows up here while `login` stays
/// green. Prints one JSON line per step; with `RUST_LOG` set the core's
/// request/response trace lands on stderr.
async fn cmd_form_login(hs: &str, user: &str, pass: &str) -> Result<(), String> {
    // The barechat_* FFI exports each drive their own tokio runtime with
    // block_on, so they must run on a plain thread — not inside this
    // binary's #[tokio::main] runtime ("Cannot start a runtime from within
    // a runtime"). The app calls them from the Dart UI thread, which is
    // exactly such a plain thread; a std::thread reproduces that.
    let (hs, user, pass) = (hs.to_owned(), user.to_owned(), pass.to_owned());
    std::thread::spawn(move || form_login_sync(&hs, &user, &pass))
        .join()
        .unwrap_or_else(|_| Err("form-login thread panicked".into()))
}

fn form_login_sync(hs: &str, user: &str, pass: &str) -> Result<(), String> {
    use std::ffi::{CStr, CString};
    fn cstr(s: &str) -> Result<CString, String> {
        CString::new(s).map_err(|e| format!("CString::new: {e}"))
    }
    fn peek(ptr: *mut std::os::raw::c_char) -> serde_json::Value {
        if ptr.is_null() {
            return serde_json::json!({});
        }
        let s = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned();
        unsafe { barechat_core::barechat_free_string(ptr) };
        serde_json::from_str(&s).unwrap_or_else(|_| serde_json::json!({ "raw": s }))
    }
    fn answered(v: &serde_json::Value) -> bool {
        !v.as_object().map(|o| o.is_empty()).unwrap_or(true)
    }

    let db = std::env::var("BARECHAT_DB_PATH").unwrap_or_else(|_| {
        let d = std::env::temp_dir().join(format!("bc_form_login_{}", std::process::id()));
        let _ = std::fs::create_dir_all(&d);
        d.to_string_lossy().into_owned()
    });
    let key = std::env::var("BARECHAT_STORE_KEY").unwrap_or_default();

    let (db_c, key_c) = (cstr(&db)?, cstr(&key)?);
    let handle = unsafe { barechat_core::barechat_init(db_c.as_ptr(), key_c.as_ptr()) };
    if handle.is_null() {
        return Err("barechat_init returned NULL".into());
    }

    // Step 1 — the form's pre-flight: _verifyHomeserver → discover_homeserver.
    let hs_c = cstr(hs)?;
    let rc = unsafe { barechat_core::barechat_discover_homeserver(handle, hs_c.as_ptr()) };
    if rc != 0 {
        unsafe { barechat_core::barechat_destroy(handle) };
        return Err(format!("barechat_discover_homeserver rc={rc}"));
    }
    let mut discovered = serde_json::json!({});
    for _ in 0..600 {
        let op = cstr("discover_homeserver")?;
        discovered = peek(unsafe { barechat_core::barechat_job_poll(handle, op.as_ptr()) });
        if answered(&discovered) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }

    // Step 2 — the form's login: barechat_login → auth_poll.
    let (u_c, p_c) = (cstr(user)?, cstr(pass)?);
    let rc = unsafe {
        barechat_core::barechat_login(handle, hs_c.as_ptr(), u_c.as_ptr(), p_c.as_ptr())
    };
    if rc != 0 {
        unsafe { barechat_core::barechat_destroy(handle) };
        return Err(format!("barechat_login rc={rc}"));
    }
    let mut auth = serde_json::json!({});
    for _ in 0..300 {
        auth = peek(unsafe { barechat_core::barechat_auth_poll(handle) });
        if answered(&auth) {
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(100));
    }

    unsafe { barechat_core::barechat_destroy(handle) };
    // barechat_auth_poll's success contract is {"ok":true} (no user_id
    // in the payload — the Client itself carries the identity).
    let ok = auth.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
    out(&serde_json::json!({
        "ok": ok,
        "op": "form-login",
        "discover": discovered,
        "auth": auth,
    }));
    Ok(())
}

#[tokio::main]
async fn main() {
    barechat_core::init_logging();
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 2 { usage(); }
    let cmd = args[1].as_str();
    if cmd == "--help" || cmd == "-h" { print_help(); }

    let hs = match hs() { Ok(h) => h, Err(e) => fail(e) };

    // Разбор общих auth-аргументов: позиционные + опциональный --device-id.
    let rest = &args[2..];
    let mut device_id: Option<&str> = None;
    let mut pos: Vec<&str> = Vec::new();
    let mut i = 0;
    while i < rest.len() {
        if rest[i] == "--device-id" && i + 1 < rest.len() {
            device_id = Some(rest[i + 1].as_str());
            i += 2;
        } else if rest[i] == "--encrypt" {
            pos.push("--encrypt");
            i += 1;
        } else {
            pos.push(rest[i].as_str());
            i += 1;
        }
    }
    let get = |n: usize, what: &str| -> &str {
        *pos.get(n).unwrap_or_else(|| { eprintln!("missing {what}"); usage(); })
    };

    let r = match cmd {
        "versions" => cmd_versions(&hs).await,
        "register" => cmd_register(&hs, get(0, "user"), get(1, "pass"), device_id).await,
        "login" => cmd_login(&hs, get(0, "user"), get(1, "pass"), device_id).await,
        "form-login" => cmd_form_login(&hs, get(0, "user"), get(1, "pass")).await,
        "create-room" => {
            let encrypt = pos.contains(&"--encrypt");
            cmd_create_room(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-name"), encrypt).await
        }
        "send" => cmd_send(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "body")).await,
        "send-reply" => cmd_send_reply(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "reply-to-event-id"), get(4, "body")).await,
        "react" => cmd_react(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "event-id"), get(4, "key")).await,
        "invite" => cmd_invite(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "user-id")).await,
        "join" => cmd_join(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id")).await,
        "sync" => {
            let since = pos.get(2).copied();
            cmd_sync(&hs, get(0, "user"), get(1, "pass"), device_id, since).await
        }
        "timeline" => {
            let limit: u64 = pos.get(3).and_then(|s| s.parse().ok()).unwrap_or(10);
            cmd_timeline(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), limit).await
        }
        "e2ee-status" => cmd_e2ee(&hs, get(0, "user"), get(1, "pass"), device_id).await,
        _ => usage(),
    };
    if let Err(e) = r { fail(e); }
}
