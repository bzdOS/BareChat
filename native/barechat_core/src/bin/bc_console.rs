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

/// First non-empty line of the token file; the token is never printed.
fn read_token_file(path: &str) -> Result<String, String> {
    let text = std::fs::read_to_string(path).map_err(|_| "cannot read token file".to_string())?;
    let t = text.lines().next().unwrap_or("").trim().to_string();
    if t.is_empty() { Err("token file is empty".to_string()) } else { Ok(t) }
}

/// Sign in with an access token (BC_TOKEN_FILE): whoami supplies user and
/// device, then the session is restored through the real core client.
async fn token_client(hs: &str, token: &str) -> Result<Client, String> {
    use matrix_sdk::authentication::{matrix::MatrixSession, SessionTokens};
    use matrix_sdk::SessionMeta;
    let url = format!("{}/_matrix/client/v3/account/whoami", hs.trim_end_matches('/'));
    let resp = reqwest::Client::new().get(url).bearer_auth(token).send().await
        .map_err(|e| format!("whoami request failed: {}", scrub(&e.without_url().to_string(), token)))?;
    let status = resp.status();
    let v: serde_json::Value = resp.json().await.unwrap_or(serde_json::Value::Null);
    if !status.is_success() {
        return Err(format!("whoami refused: http {} {}", status.as_u16(), v.get("errcode").and_then(|x| x.as_str()).unwrap_or("")));
    }
    let uid = v.get("user_id").and_then(|x| x.as_str()).ok_or("whoami has no user_id")?;
    let dev = v.get("device_id").and_then(|x| x.as_str()).ok_or("whoami has no device_id")?;
    let client = barechat_core::make_client(hs, None, None).await?;
    let session = MatrixSession {
        meta: SessionMeta { user_id: uid.try_into().map_err(|_| "bad user_id".to_string())?, device_id: dev.into() },
        tokens: SessionTokens { access_token: token.to_string(), refresh_token: None },
    };
    client.restore_session(session).await.map_err(|e| scrub(&e.to_string(), token))?;
    if let Some(ec)=client.event_cache(){ let _=ec.subscribe_to_room_generic_updates(); }
    Ok(client)
}

/// The sync a command's answer depends on. A rejected /sync (revoked token,
/// 401 M_UNKNOWN_TOKEN) must be the command's failure, not an ok answer built
/// from an empty local state.
async fn first_sync(client: &Client) -> Result<(), String> {
    first_sync_within(client, FIRST_SYNC_BOUND).await
}

/// The SDK retries a 5xx /sync without a limit, so a server answering 500
/// would hang the command (and the probe that runs it) instead of failing it.
const FIRST_SYNC_BOUND: Duration = Duration::from_secs(60);

async fn first_sync_within(client: &Client, bound: Duration) -> Result<(), String> {
    match tokio::time::timeout(bound, client.sync_once(SyncSettings::default().timeout(Duration::from_secs(5)))).await {
        Ok(r) => r.map(|_| ()).map_err(|e| format!("first sync failed: {}", error_chain(&e))),
        Err(_) => Err(format!("first sync failed: no answer within {} s (server errors are being retried)", bound.as_secs())),
    }
}

/// An error and every `source()` under it, joined by ": ", so a transport
/// failure says why (refused, TLS, DNS) and not only "error sending request".
fn error_chain(e: &dyn std::error::Error) -> String {
    let mut out = e.to_string();
    let mut cur = e.source();
    let mut hops = 0;
    while let Some(s) = cur {
        let t = s.to_string();
        if !out.contains(&t) {
            out.push_str(": ");
            out.push_str(&t);
        }
        cur = s.source();
        hops += 1;
        if hops >= 8 {
            break;
        }
    }
    out
}

async fn authed_client(hs: &str, user: &str, pass: &str, device_id: Option<&str>) -> Result<Client, String> {
    if let Ok(path) = std::env::var("BC_TOKEN_FILE") {
        if !path.is_empty() { return token_client(hs, &read_token_file(&path)?).await; }
    }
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
        if let Some(ec)=client.event_cache(){ let _=ec.subscribe_to_room_generic_updates(); }
        return Ok(client);
    }
    let client = barechat_core::make_client(hs, db.as_deref().map(|p| p.to_str().unwrap()), key.as_ref()).await?;
    let mut login = client.matrix_auth().login_username(user, pass)
        .initial_device_display_name("bc-console");
    // Every NEW session must carry a client-chosen, unique device_id
    // (login.rs new_device_id, tests/login_device_id.rs): some homeservers
    // answer a deviceless login with one shared id, so a second login of any
    // user re-keys a device peers already know; matrix-sdk-crypto refuses the
    // changed keys and nothing decrypts. A restored session keeps its old id.
    match device_id {
        Some(d) if !d.is_empty() => { login = login.device_id(d); }
        _ => { login = login.device_id(ruma::DeviceId::new().as_str()); }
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
    let resp = reqwest::Client::new()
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
    // Same rule as the login path above: a deviceless registration must not
    // leave the id to the server (tests/login_device_id.rs).
    request.device_id = Some(match device_id {
        Some(d) if !d.is_empty() => d.to_owned().into(),
        _ => ruma::DeviceId::new(),
    });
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

// START_CMD_IGNORE
// purpose: `ignore`/`unignore` for the console client: change the signed-in account's
//   ignored-user list through the same social.rs account-data source as the app.
// input: the stand, the acting user's credentials, the target user id, and the direction.
// output: one JSON line {ok, op, user_id, ignored:[...]}.
// sideEffects: one account-data write on the homeserver.
async fn cmd_ignore(hs: &str, user: &str, pass: &str, device_id: Option<&str>, target: &str, ignore: bool) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let ignored = barechat_core::social::console_set_ignored(&client, target, ignore).await?;
    out(&serde_json::json!({
        "ok": true,
        "op": if ignore { "ignore" } else { "unignore" },
        "user_id": target,
        "ignored": ignored,
    }));
    Ok(())
}
// END_CMD_IGNORE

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
    first_sync(&client).await?;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    // Производственный путь ядра: подтянуть девайсы получателей до шифрования,
    // иначе второй участник не получит room key (тот же вызов, что
    // send_text_message_checked делает перед постановкой в очередь).
    let acct = barechat_core::AccountState::shared();
    barechat_core::ensure_recipient_devices_fresh(&acct, &room).await;
    let content = RoomMessageEventContent::text_plain(body);
    let val = serde_json::to_value(&content).unwrap_or(serde_json::json!({}));
    let result = barechat_core::send_text_message_checked_with_outbox(&acct, db_path().as_deref().map(|p| p.to_str().unwrap()), store_key().as_ref(), &room, val).await.map_err(|e| e.to_string())?;
    match result {
        barechat_core::SendOutcome::Sent(event_id) => out(&serde_json::json!({"ok": true, "op": "send", "event_id": event_id})),
        barechat_core::SendOutcome::Queued(txn_id) => out(&serde_json::json!({"ok": true, "op": "send", "queued": true, "local_id": txn_id})),
        barechat_core::SendOutcome::Failed(txn_id, e) => out(&serde_json::json!({"ok": false, "op": "send", "failed": true, "local_id": txn_id, "error": e})),
    }
    Ok(())
}

// START_CMD_BURST
// purpose: a stream of messages from one peer, for the chat list load check: one signed-in
//   session sends into the given rooms in turn at a fixed rate (a `send` per message would sign
//   in anew each time and never reach hundreds a minute).
// input: the stand, the sender's credentials, messages per minute over all rooms, how long, rooms.
// output: one JSON line {ok, op, sent, failed, seconds, per_minute, rooms:{<room id>: sent},
//   last:{<room id>: last body sent}, stamps:{<room id>: origin_server_ts of that message}};
//   ok is false when any send failed.
// invariant: the rooms are sent into at once, so the server may receive the messages in another
//   order than they are numbered; only its stamps say which room is the newer.
// sideEffects: rate x seconds / 60 messages on the homeserver.
async fn cmd_burst(hs: &str, user: &str, pass: &str, device_id: Option<&str>, per_minute: u64, seconds: u64, room_ids: &[&str]) -> Result<(), String> {
    if per_minute == 0 || seconds == 0 || room_ids.is_empty() {
        return Err("burst needs a rate, a duration and at least one room".to_string());
    }
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    let mut rooms = Vec::new();
    for id in room_ids {
        let rid = RoomId::parse(*id).map_err(|e| e.to_string())?;
        rooms.push(client.get_room(&rid).ok_or_else(|| format!("room not found locally: {id}"))?);
    }
    let total = per_minute * seconds / 60;
    let gap = Duration::from_secs_f64(60.0 / per_minute as f64);
    let start = tokio::time::Instant::now();
    let count = rooms.len() as u64;
    // One lane per room, so a slow send delays its own room and not the rate of the others.
    let lanes = rooms.iter().enumerate().map(|(i, room)| async move {
        let (mut sent, mut failed, mut last) = (0u64, 0u64, String::new());
        let mut last_id = None;
        let mut n = i as u64;
        while n < total {
            tokio::time::sleep_until(start + gap.mul_f64(n as f64)).await;
            let body = format!("burst message {n}");
            match room.send(RoomMessageEventContent::text_plain(&body)).await {
                Ok(done) => {
                    sent += 1;
                    last = body;
                    last_id = Some(done.response.event_id);
                }
                Err(_) => failed += 1,
            }
            n += count;
        }
        // read back through /messages: mrgd serves no single event by id
        let page = room.messages(matrix_sdk::room::MessagesOptions::backward()).await.ok();
        let stamp = page.and_then(|page| {
            page.chunk
                .iter()
                .find(|e| e.event_id() == last_id.as_deref())
                .and_then(|e| e.raw().get_field::<u64>("origin_server_ts").ok().flatten())
        });
        (room.room_id().to_string(), sent, failed, last, stamp)
    });
    let done = futures_util::future::join_all(lanes).await;
    let took = start.elapsed().as_secs_f64().max(seconds as f64);
    let sent: u64 = done.iter().map(|d| d.1).sum();
    let failed: u64 = done.iter().map(|d| d.2).sum();
    let per_room: serde_json::Map<String, serde_json::Value> = done.iter().map(|d| (d.0.clone(), d.1.into())).collect();
    let last: serde_json::Map<String, serde_json::Value> = done.iter().map(|d| (d.0.clone(), d.3.clone().into())).collect();
    let stamps: serde_json::Map<String, serde_json::Value> = done.iter().map(|d| (d.0.clone(), d.4.into())).collect();
    out(&serde_json::json!({"ok": failed == 0, "op": "burst", "sent": sent, "failed": failed, "seconds": took,
        "per_minute": sent as f64 * 60.0 / took, "rooms": per_room, "last": last, "stamps": stamps}));
    Ok(())
}
// END_CMD_BURST

async fn cmd_send_reply(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, reply_to: &str, body: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let acct = barechat_core::AccountState::shared();
    barechat_core::ensure_recipient_devices_fresh(&acct, &room).await;
    let content = RoomMessageEventContent::text_plain(body);
    let mut val = serde_json::to_value(&content).unwrap_or(serde_json::json!({}));
    val["m.relates_to"] = serde_json::json!({"m.in_reply_to": {"event_id": reply_to}});
    let result = barechat_core::send_text_message_checked_with_outbox(&acct, db_path().as_deref().map(|p| p.to_str().unwrap()), store_key().as_ref(), &room, val).await.map_err(|e| e.to_string())?;
    match result {
        barechat_core::SendOutcome::Sent(event_id) => out(&serde_json::json!({"ok": true, "op": "send-reply", "event_id": event_id})),
        barechat_core::SendOutcome::Queued(txn_id) => out(&serde_json::json!({"ok": true, "op": "send-reply", "queued": true, "local_id": txn_id})),
        barechat_core::SendOutcome::Failed(txn_id, e) => out(&serde_json::json!({"ok": false, "op": "send-reply", "failed": true, "local_id": txn_id, "error": e})),
    }
    Ok(())
}

async fn cmd_edit(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, event_id: &str, body: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let acct = barechat_core::AccountState::shared();
    barechat_core::ensure_recipient_devices_fresh(&acct, &room).await;
    let content = RoomMessageEventContent::text_plain(body);
    let new_content = serde_json::to_value(&content).unwrap_or(serde_json::json!({}));
    let mut val = new_content.clone();
    val["m.relates_to"] = serde_json::json!({"rel_type": "m.replace", "event_id": event_id});
    val["m.new_content"] = new_content;
    let result = barechat_core::send_text_message_checked_with_outbox(&acct, db_path().as_deref().map(|p| p.to_str().unwrap()), store_key().as_ref(), &room, val).await.map_err(|e| e.to_string())?;
    match result {
        barechat_core::SendOutcome::Sent(eid) => out(&serde_json::json!({"ok": true, "op": "edit", "event_id": eid})),
        barechat_core::SendOutcome::Queued(txn_id) => out(&serde_json::json!({"ok": true, "op": "edit", "queued": true, "local_id": txn_id})),
        barechat_core::SendOutcome::Failed(txn_id, e) => out(&serde_json::json!({"ok": false, "op": "edit", "failed": true, "local_id": txn_id, "error": e})),
    }
    Ok(())
}

async fn cmd_thread(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, root_event_id: &str, body: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let acct = barechat_core::AccountState::shared();
    barechat_core::ensure_recipient_devices_fresh(&acct, &room).await;
    let content = RoomMessageEventContent::text_plain(body);
    let mut val = serde_json::to_value(&content).unwrap_or(serde_json::json!({}));
    val["m.relates_to"] = serde_json::json!({"rel_type": "m.thread", "event_id": root_event_id});
    let result = barechat_core::send_text_message_checked_with_outbox(&acct, db_path().as_deref().map(|p| p.to_str().unwrap()), store_key().as_ref(), &room, val).await.map_err(|e| e.to_string())?;
    match result {
        barechat_core::SendOutcome::Sent(eid) => out(&serde_json::json!({"ok": true, "op": "thread", "event_id": eid})),
        barechat_core::SendOutcome::Queued(txn_id) => out(&serde_json::json!({"ok": true, "op": "thread", "queued": true, "local_id": txn_id})),
        barechat_core::SendOutcome::Failed(txn_id, e) => out(&serde_json::json!({"ok": false, "op": "thread", "failed": true, "local_id": txn_id, "error": e})),
    }
    Ok(())
}

async fn cmd_react(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, event_id: &str, key: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let eid = ruma::EventId::parse(event_id).map_err(|e| e.to_string())?;
    let acct = barechat_core::AccountState::shared();
    let id = barechat_core::send_reaction_to_room(&acct, &room, eid, key.to_owned()).await?;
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
    barechat_core::enable_send_queue(&barechat_core::AccountState::shared(), &client, true).await;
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
    first_sync(&client).await?;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    // Re-enable the send queue now that sync has populated the room list.
    barechat_core::enable_send_queue(&barechat_core::AccountState::shared(), &client, true).await;
    // REQ-CHAT-065: a process that died mid-send left a durably queued
    // request in the sqlite store. On this fresh login the client does not
    // yet know about it, so re-enable + respawn the per-room send tasks
    // now that sync has populated the room list, then give the queue a
    // moment to retry over the (now restored) network before reading.
    tokio::time::sleep(Duration::from_secs(4)).await;
    // A refresh after the first sync already succeeded: the cache read below
    // answers either way, so a failed refresh does not fail the command.
    let _ = first_sync(&client).await;
    // REQ-E2EE-003: refill this device's one-time-key pool against servers
    // that never volunteer the count (see barechat_core::refill_own_one_time_keys).
    barechat_core::refill_own_one_time_keys(&client).await;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let mut options = MessagesOptions::backward();
    options.limit = UInt::new(limit).unwrap_or(UInt::new(10).unwrap());
    // Try live first; on failure fall back to the local event cache (REQ-MISC-026).
    // The cache holds only what this process happened to sync, so why the live
    // read failed travels with the page: a short page is not "no such events".
    let mut live_error: Option<String> = None;
    let mut events = Vec::new();
    let mut end_token = String::new();
    match room.messages(options).await {
        Ok(resp) => {
            for ev in resp.chunk.iter() {
                use matrix_sdk_common::deserialized_responses::TimelineEventKind;
                let mut utd: Option<String> = None;
                let raw_str = match &ev.kind {
                    TimelineEventKind::UnableToDecrypt { event, utd_info } => {
                        utd = Some(utd_reason_text(&utd_info.reason));
                        event.json().get().to_owned()
                    }
                    TimelineEventKind::PlainText { event } => event.json().get().to_owned(),
                    TimelineEventKind::Decrypted(d) => d.event.json().get().to_owned(),
                };
                let val: serde_json::Value = serde_json::from_str(&raw_str).unwrap_or(serde_json::Value::Null);
                let mut cev = console_event_json(&val);
                if let Some(reason) = utd { set_utd_reason(&mut cev, &reason); }
                events.push(cev);
            }
            attach_reactions(&mut events);
            end_token = resp.end.clone().unwrap_or_default();
        }
        Err(e) => {
            // Offline fallback: read from event cache.
            if let Some(ec) = client.event_cache() {
                if let Ok((cache, _handles)) = ec.room(room.room_id()).await {
                    if let Ok(cached) = cache.events().await {
                        for e in cached.iter() {
                            if let Some(v) = barechat_core::timeline_event_to_json(e) {
                                let etype = v.get("event_type").and_then(|x| x.as_str()).unwrap_or("m.room.message");
                                let mut cev = serde_json::json!({
                                    "type": etype,
                                    "sender": v.get("sender_id").and_then(|x| x.as_str()).unwrap_or(""),
                                    "body": v.get("body").and_then(|x| x.as_str()).unwrap_or(""),
                                    "event_id": v.get("id").and_then(|x| x.as_str()).unwrap_or(""),
                                    "redacted": v.get("redacted").and_then(|x| x.as_bool()).unwrap_or(false),
                                });
                                // The cached event keeps its content, so the media facts
                                // (name/size) a live page carries are read from it too: a
                                // fallback read must not look like a file-less event.
                                let raw_like = serde_json::json!({
                                    "type": etype,
                                    "content": v.get("content").cloned().unwrap_or(serde_json::Value::Null),
                                });
                                barechat_core::console_media::add_media_fields(&mut cev, &raw_like);
                                if let Some(reason) = v.get("utd_reason").and_then(|x| x.as_str()) {
                                    set_utd_reason(&mut cev, reason);
                                }
                                events.push(cev);
                            }
                        }
                    }
                }
            }
            if events.is_empty() {
                return Err(format!("offline: no cached messages (live read failed: {e})"));
            }
            live_error = Some(e.to_string());
        }
    }
    // The feed hides ignored senders by the same single core source the app's timeline
    // view uses, so a console read sees exactly what the client would draw.
    let ignored = barechat_core::social::console_ignored_ids(&client).await;
    events.retain(|e| {
        e.get("sender").and_then(|v| v.as_str())
            .map_or(true, |s| !ignored.iter().any(|u| u == s))
    });
    let mut obj = serde_json::json!({"ok": true, "op": "timeline", "room_id": room_id, "count": events.len(), "events": events, "end": end_token, "device_id": client.device_id().map(|d| d.to_string()).unwrap_or_default()});
    if let Some(reason) = live_error { mark_from_cache(&mut obj, &reason); }
    out(&obj);
    Ok(())
}

/// Marks a timeline page served from the event cache, with why the live read failed.
fn mark_from_cache(page: &mut serde_json::Value, live_error: &str) {
    page["fromCache"] = serde_json::json!(true);
    page["liveError"] = serde_json::json!(live_error);
}

/// Why an event could not be decrypted, as short diagnostic text (never key material).
fn utd_reason_text(r: &matrix_sdk_common::deserialized_responses::UnableToDecryptReason) -> String {
    use matrix_sdk_common::deserialized_responses::UnableToDecryptReason as R;
    #[allow(unreachable_patterns)]
    match r {
        R::MissingMegolmSession { withheld_code: None } => "missing_session".to_string(),
        R::MissingMegolmSession { withheld_code: Some(code) } => format!("missing_session withheld={}", code.as_str()),
        R::UnknownMegolmMessageIndex => "unknown_index".to_string(),
        R::MegolmDecryptionFailure => "decryption_failure".to_string(),
        R::MalformedEncryptedEvent => "malformed".to_string(),
        R::PayloadDeserializationFailure => "payload_deserialization".to_string(),
        R::MismatchedIdentityKeys => "mismatched_identity_keys".to_string(),
        R::SenderIdentityNotTrusted(level) => format!("sender_not_trusted {level}"),
        R::Unknown => "unknown".to_string(),
        // StateKeyVerificationFailed exists only with an SDK feature this build may not enable.
        _ => format!("{r:?}"),
    }
}

/// Sets `encrypted.utd_reason` on an event dict, creating `encrypted` when missing.
fn set_utd_reason(ev: &mut serde_json::Value, reason: &str) {
    if !ev.get("encrypted").map(|e| e.is_object()).unwrap_or(false) { ev["encrypted"] = serde_json::json!({}); }
    ev["encrypted"]["utd_reason"] = serde_json::json!(reason);
}

/// One `timeline` event dict from a raw event JSON. `redacted` is true when the
/// event carries `unsigned.redacted_because` (or a top-level `redacted_because`):
/// a redacted encrypted event keeps type `m.room.encrypted` with emptied content
/// and can never be decrypted, so readers must not count it as a decryption failure.
fn console_event_json(val: &serde_json::Value) -> serde_json::Value {
    let redacted = val.get("unsigned").and_then(|u| u.get("redacted_because")).is_some()
        || val.get("redacted_because").is_some();
    let mut ev = serde_json::json!({
        "type": val.get("type").and_then(|v| v.as_str()).unwrap_or(""),
        "sender": val.get("sender").and_then(|v| v.as_str()).unwrap_or(""),
        "body": val.get("content").and_then(|c| c.get("body")).and_then(|b| b.as_str()).unwrap_or(""),
        "event_id": val.get("event_id").and_then(|v| v.as_str()).unwrap_or(""),
        "origin_server_ts": val.get("origin_server_ts").and_then(|v| v.as_u64()).unwrap_or(0),
        "redacted": redacted,
    });
    // Media events also carry url/file_url, mimetype, size, name, video_note, voice (new fields only).
    if !redacted { barechat_core::console_media::add_media_fields(&mut ev, val); }
    // A reaction event names the event it annotates and the key (new fields only).
    if !redacted && val.get("type").and_then(|v| v.as_str()) == Some("m.reaction") {
        if let Some(rel) = val.get("content").and_then(|c| c.get("m.relates_to")) {
            if rel.get("rel_type").and_then(|v| v.as_str()) == Some("m.annotation") {
                ev["relates_to"] = serde_json::json!({
                    "event_id": rel.get("event_id").and_then(|v| v.as_str()).unwrap_or(""),
                    "key": rel.get("key").and_then(|v| v.as_str()).unwrap_or(""),
                });
            }
        }
    }
    // An encrypted event also names how it was encrypted (algorithm, sending
    // device, megolm session id) so a reader that cannot decrypt it can say
    // why. Never the ciphertext or the sender key.
    if !redacted && val.get("type").and_then(|v| v.as_str()) == Some("m.room.encrypted") {
        let c = val.get("content");
        let field = |k: &str| c.and_then(|c| c.get(k)).and_then(|v| v.as_str()).unwrap_or("").to_owned();
        ev["encrypted"] = serde_json::json!({
            "algorithm": field("algorithm"),
            "device_id": field("device_id"),
            "session_id": field("session_id"),
        });
    }
    ev
}

/// Adds `reactions` (a list of `{"key", "count"}`, in order of first appearance)
/// to every event: the live, not redacted `m.reaction` events of the same list
/// that annotate it. A redacted reaction loses its relation, so it no longer counts.
fn attach_reactions(events: &mut [serde_json::Value]) {
    let mut by_target: std::collections::HashMap<String, Vec<(String, u64)>> = Default::default();
    for e in events.iter() {
        if let Some(rel) = e.get("relates_to") {
            let (Some(t), Some(k)) = (rel.get("event_id").and_then(|v| v.as_str()), rel.get("key").and_then(|v| v.as_str())) else { continue };
            let list = by_target.entry(t.to_owned()).or_default();
            match list.iter_mut().find(|(key, _)| key == k) {
                Some(slot) => slot.1 += 1,
                None => list.push((k.to_owned(), 1)),
            }
        }
    }
    for e in events.iter_mut() {
        let id = e.get("event_id").and_then(|v| v.as_str()).unwrap_or("").to_owned();
        let list = by_target.get(&id).map(|l| l.as_slice()).unwrap_or(&[]);
        e["reactions"] = serde_json::Value::Array(list.iter()
            .map(|(k, n)| serde_json::json!({"key": k, "count": n})).collect());
    }
}

/// READ-ONLY commands (`rooms`, `view`): run with a read-only account (the
/// server answers 403 to every write) and must never attempt a write or mark
/// anything read. So, unlike `cmd_timeline`, they do NOT enable the send queue,
/// do NOT respawn send tasks, do NOT call `refill_own_one_time_keys`, send no
/// receipt / read marker / typing notice and never join. Exactly one
/// `sync_once` plus GET /messages (and GET /state for `rooms`).
async fn cmd_rooms(hs: &str, user: &str, pass: &str, device_id: Option<&str>) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    out(&barechat_core::console_rooms_json(&client, 50).await?);
    Ok(())
}

async fn cmd_chat_list(hs: &str, user: &str, pass: &str, device_id: Option<&str>, cfg_json: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    out(&barechat_core::console_chat_list_json(&client, cfg_json).await?);
    Ok(())
}

// START_CMD_HUB_VIEW
// purpose: READ-ONLY view of the hub catalog folder at BC_HUB_DIR: the space, the project
//   rooms and the agent contacts as the client shows them (semantics ids generated from the
//   schema). Offline by design: no BARECHAT_HS, no token, no login, no network.
// input: env BC_HUB_DIR (the catalog folder), BC_HUB_CONFIG (echoed when set).
// output: one JSON line {ok, op, space, rows:[[semantics id, value]...], config?}.
// sideEffects: reads the catalog directory only.
fn cmd_hub_view() -> Result<(), String> {
    let dir = std::env::var("BC_HUB_DIR")
        .map_err(|_| "BC_HUB_DIR is not set (the hub catalog folder)".to_string())?;
    let catalog = barechat_core::hub_catalog::read_hub_catalog(std::path::Path::new(&dir))?;
    let rows: Vec<serde_json::Value> = catalog
        .rows()
        .into_iter()
        .map(|(id, value)| serde_json::json!([id, value]))
        .collect();
    let mut answer = serde_json::json!({
        "ok": true,
        "op": "hub-view",
        "space": catalog.space,
        "rows": rows,
    });
    if let Ok(config) = std::env::var("BC_HUB_CONFIG") {
        answer["config"] = serde_json::Value::String(config);
    }
    out(&answer);
    Ok(())
}
// END_CMD_HUB_VIEW

// START_CMD_HUB_LOCAL
// purpose: the hub inside the app, driven from the console through the same core the
//   app calls: rooms, view, call, join, sync, status over a hub in BC_HUB_DIR (made when
//   empty). Offline by design: no BARECHAT_HS, no login, no external program.
// input: env BC_HUB_DIR; args <rooms|view <room-id>|call <tool> <args-json>|join <-|@FILE>|sync|status|serve>; serve reads
//   one of the other commands per stdin line and answers each on one open hub. The join record is
//   {"url","node"} or {"url","host_key","node","key"}.
// output: one JSON line {ok:true, op:"hub-local-<verb>", result}.
// sideEffects: reads and writes the hub directory; join and sync talk to the hub's repository.
fn cmd_hub_local(args: &[String]) -> Result<(), String> {
    use barechat_core::hub_node;
    let dir = std::env::var("BC_HUB_DIR")
        .map_err(|_| "BC_HUB_DIR is not set (the hub folder)".to_string())?;
    let arg = |n: usize, what: &str| args.get(n).map(String::as_str).ok_or(format!("missing {what}"));
    let verb = arg(0, "hub-local verb")?;
    // The console has no secure storage.
    hub_node::open(std::path::Path::new(&dir), None)?;
    if verb != "serve" {
        return hub_local_step(args);
    }
    // One open hub for many commands, as the application holds it.
    for line in std::io::stdin().lines() {
        let line = line.map_err(|e| format!("hub-local serve: {e}"))?;
        // The arguments of `call` are JSON and may hold spaces.
        let parts = if line.starts_with("call ") { 3 } else { usize::MAX };
        let step: Vec<String> = line.splitn(parts, ' ').map(str::to_string).collect();
        if let Err(error) = hub_local_step(&step) {
            out(&serde_json::json!({"ok": false, "error": error}));
        }
    }
    Ok(())
}

fn hub_local_step(args: &[String]) -> Result<(), String> {
    use barechat_core::hub_node;
    let arg = |n: usize, what: &str| args.get(n).map(String::as_str).ok_or(format!("missing {what}"));
    let verb = arg(0, "hub-local verb")?;
    let answer = match verb {
        "rooms" => hub_node::rooms(),
        "view" => hub_node::view(arg(1, "room-id")?),
        "call" => hub_node::call(arg(1, "tool")?, arg(2, "args-json")?),
        "join" => {
            // The record carries the device key: stdin or a file, never the command line.
            let source = arg(1, "connection record (- or @FILE)")?;
            if source != "-" && !source.starts_with('@') {
                return Err("the connection record is read from - (stdin) or @FILE".to_string());
            }
            hub_node::join(&resolve_secret(source, &mut std::io::stdin().lock())?)
        }
        "sync" => hub_node::sync(),
        "status" => hub_node::status(),
        _ => Err(format!("unknown hub-local verb {verb}").into()),
    };
    let mut line = hub_node::envelope(answer);
    if let Some(error) = line.get("error").and_then(|e| e.as_str()) {
        return Err(error.to_string());
    }
    out(&serde_json::json!({"ok": true, "op": format!("hub-local-{verb}"), "result": line["ok"].take()}));
    Ok(())
}
// END_CMD_HUB_LOCAL

async fn cmd_view(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, limit: u64) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    out(&barechat_core::console_view_json(&client, room_id, limit).await?);
    Ok(())
}

/// `send-file <room-id> <path> [--kind K] [--caption T] [--mime M] [--duration-ms N] [--dims WxH] [--thumb PATH] [--wait SECS]`
fn parse_send_file_opts(args: &[&str]) -> Result<barechat_core::console_media::SendFileOpts, String> {
    use barechat_core::console_media::{ConsoleMediaKind, SendFileOpts};
    let mut o = SendFileOpts::default();
    let mut i = 0;
    while i < args.len() {
        let v = args.get(i + 1).copied().ok_or_else(|| format!("{} needs a value", args[i]))?;
        match args[i] {
            "--kind" => o.kind = Some(ConsoleMediaKind::parse(v).ok_or_else(|| format!("unknown kind: {v}"))?),
            "--caption" => o.caption = v.to_owned(),
            "--mime" => o.mime = Some(v.to_owned()),
            "--duration-ms" => o.duration_ms = Some(v.parse().map_err(|_| "bad --duration-ms".to_string())?),
            "--dims" => {
                let (w, h) = v.split_once('x').ok_or("--dims is WxH")?;
                o.dims = Some((w.parse().map_err(|_| "bad --dims")?, h.parse().map_err(|_| "bad --dims")?));
            }
            "--thumb" => o.thumb = Some(PathBuf::from(v)),
            "--wait" => o.wait_secs = Some(v.parse().map_err(|_| "bad --wait".to_string())?),
            other => return Err(format!("unknown option: {other}")),
        }
        i += 2;
    }
    Ok(o)
}

async fn cmd_send_file(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, path: &str, opts: &barechat_core::console_media::SendFileOpts) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    barechat_core::refill_own_one_time_keys(&client).await;
    let (line, confirmed) = barechat_core::console_media::console_send_file(&client, room_id, path, opts).await?;
    out(&line);
    if !confirmed { std::process::exit(1); }
    Ok(())
}

/// `prune-devices <user> <pass> [--older-than-hours N] [--dry-run] [--logout-self]`: deletes the account's other
/// devices not seen for more than N hours (default 24), never the session running it. Prints one
/// JSON line (counts and the deleted ids; never the password).
async fn cmd_prune_devices(hs: &str, user: &str, pass: &str, device_id: Option<&str>, args: &[&str]) -> Result<(), String> {
    let mut hours = 24u64;
    let mut dry = false;
    let mut logout_self = false;
    let mut i = 0;
    while i < args.len() {
        match args[i] {
            "--dry-run" => { dry = true; i += 1; }
            "--logout-self" => { logout_self = true; i += 1; }
            "--older-than-hours" => {
                hours = args.get(i + 1).and_then(|v| v.parse().ok()).ok_or("--older-than-hours needs a number")?;
                i += 2;
            }
            other => return Err(format!("unknown option: {other}")),
        }
    }
    let client = authed_client(hs, user, pass, device_id).await?;
    let (listed, stale, deleted) = barechat_core::device_prune::prune_devices(&client, pass, hours, dry).await
        .map_err(|e| e.replace(pass, "<password>"))?;
    // The cleanup's own login is one more device: a one-shot cleanup removes it again.
    let self_out = if logout_self { client.matrix_auth().logout().await.is_ok() } else { false };
    out(&serde_json::json!({"ok": true, "op": "prune-devices", "dry_run": dry, "logged_out_self": self_out, "older_than_hours": hours,
        "listed": listed, "stale": stale.len(), "deleted": deleted, "stale_ids": stale}));
    Ok(())
}

/// Log out all OTHER devices for the account, keeping this console session alive.
/// This invalidates sessions on other devices (e.g. the app) so they get 401.
async fn cmd_logout_devices(hs: &str, user: &str, pass: &str, device_id: Option<&str>) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    let uid = client.user_id().ok_or("not logged in")?.to_string();
    let current = client.device_id().map(|d| d.to_string()).unwrap_or_default();
    let listed = client.devices().await.map_err(|e| e.to_string())?.devices;
    let others: Vec<ruma::OwnedDeviceId> = listed
        .iter()
        .map(|d| d.device_id.clone())
        .filter(|d| d.as_str() != current)
        .collect();
    let mut deleted = 0usize;
    if !others.is_empty() {
        for chunk in others.chunks(50) {
            let ids: Vec<ruma::OwnedDeviceId> = chunk.to_vec();
            match client.delete_devices(&ids, None).await {
                Ok(_) => {}
                Err(e) => {
                    let Some(info) = e.as_uiaa_response() else {
                        return Err(e.to_string().replace(pass, "<password>"));
                    };
                    let mut auth = ruma::api::client::uiaa::Password::new(
                        ruma::api::client::uiaa::UserIdentifier::Matrix(
                            ruma::api::client::uiaa::MatrixUserIdentifier::new(uid.clone()),
                        ),
                        pass.to_owned(),
                    );
                    auth.session = info.session.clone();
                    client
                        .delete_devices(&ids, Some(ruma::api::client::uiaa::AuthData::Password(auth)))
                        .await
                        .map_err(|e| e.to_string().replace(pass, "<password>"))?;
                }
            }
            deleted += chunk.len();
        }
    }
    out(&serde_json::json!({"ok": true, "op": "logout-devices", "listed": listed.len(), "deleted": deleted, "kept": current}));
    Ok(())
}

/// `prune-rooms <user> <pass> [--older-than-hours N] [--peer <user>]... [--dry-run] [--logout-self]`: leaves and forgets every
/// joined or invited room created by the account or by a named peer whose last activity is older than N hours
/// (default 24). Rooms of anyone else are never touched. Prints one JSON line of counts (no ids, no names).
async fn cmd_prune_rooms(hs: &str, user: &str, pass: &str, device_id: Option<&str>, args: &[&str]) -> Result<(), String> {
    let mut hours = 24u64;
    let mut dry = false;
    let mut peers: Vec<String> = Vec::new();
    let mut logout_self = false;
    let mut i = 0;
    while i < args.len() {
        match args[i] {
            "--dry-run" => { dry = true; i += 1; }
            "--logout-self" => { logout_self = true; i += 1; }
            "--older-than-hours" => {
                hours = args.get(i + 1).and_then(|v| v.parse().ok()).ok_or("--older-than-hours needs a number")?;
                i += 2;
            }
            "--peer" => {
                let p = args.get(i + 1).ok_or("--peer needs a user")?;
                peers.push(p.to_string());
                i += 2;
            }
            other => return Err(format!("unknown option: {other}")),
        }
    }
    let client = authed_client(hs, user, pass, device_id).await?;
    // A peer given as a bare name is the same server's user: complete it with the account's own server name.
    let own = client.user_id().ok_or("not logged in")?.to_string();
    let server = own.split_once(':').map(|x| x.1).unwrap_or("").to_string();
    let peers: Vec<String> = peers.into_iter().map(|p| {
        if p.starts_with('@') { p } else { format!("@{p}:{server}") }
    }).collect();
    first_sync(&client).await?;
    let c = barechat_core::room_prune::prune_rooms(&client, &peers, hours, dry).await
        .map_err(|e| e.replace(pass, "<password>"))?;
    // The cleanup's own login is one more device: a one-shot cleanup removes it again.
    let self_out = if logout_self { client.matrix_auth().logout().await.is_ok() } else { false };
    out(&serde_json::json!({"ok": true, "op": "prune-rooms", "dry_run": dry, "logged_out_self": self_out, "older_than_hours": hours,
        "joined": c.joined, "invited": c.invited, "matched": c.matched, "left": c.left, "forgotten": c.forgotten, "failed": c.failed}));
    Ok(())
}

async fn cmd_fetch_media(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, event_id: &str, out_dir: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    match barechat_core::console_media::console_fetch_media(&client, room_id, event_id, out_dir).await {
        Ok(line) => out(&line),
        Err((line, code)) => { out(&line); std::process::exit(code); }
    }
    Ok(())
}

/// `offline-send <user> <pass> <room-id> <path> [--kind file|image|video|audio|voice|video-note|sticker] [--caption TEXT] [--wait SECS]`
/// prints {"ok":true,"event_id","kind","name","size","sha256"}, exit 0 even without confirmed-delivery
async fn cmd_offline_send(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, path: &str, opts: &barechat_core::console_media::SendFileOpts) -> Result<serde_json::Value, String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    barechat_core::refill_own_one_time_keys(&client).await;
    let line = barechat_core::console_media::console_offline_send(&client, room_id, path, opts).await?;
    out(&line);
    Ok(line)
}

async fn cmd_saved_file_sha(_hs: &str, _user: &str, _pass: &str, _device_id: Option<&str>, path: &str) -> Result<serde_json::Value, String> {
    let data = std::fs::read(path).map_err(|e| format!("cannot read file: {e}"))?;
    let sha256 = barechat_core::console_media::sha256_hex(&data);
    let result = barechat_core::console_media::saved_file_sha_result_json(std::path::Path::new(path), &sha256);
    out(&result);
    Ok(result)
}

async fn cmd_invite(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, invitee: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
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

/// Empty reason means "no reason" (same rule as barechat_redact in the core).
fn redact_reason(arg: Option<&str>) -> Option<&str> {
    arg.filter(|r| !r.is_empty())
}

fn membership_str(state: matrix_sdk::RoomState) -> &'static str {
    use matrix_sdk::RoomState;
    match state {
        RoomState::Joined => "join",
        RoomState::Invited => "invite",
        RoomState::Left => "leave",
        RoomState::Knocked => "knock",
        RoomState::Banned => "ban",
    }
}

/// `encrypted` is null when the server's answer is still unknown.
fn room_info_json(room_id: &str, encrypted: Option<bool>, joined: u64, invited: u64, name: Option<&str>, membership: &str) -> serde_json::Value {
    serde_json::json!({
        "ok": true, "op": "room-info", "room_id": room_id,
        "encrypted": encrypted, "joined_members": joined, "invited_members": invited,
        "name": name, "membership": membership,
    })
}

async fn synced_room(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str) -> Result<matrix_sdk::Room, String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))
}

async fn cmd_redact(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str, event_id: &str, reason: Option<&str>) -> Result<(), String> {
    let room = synced_room(hs, user, pass, device_id, room_id).await?;
    let eid = ruma::EventId::parse(event_id).map_err(|e| e.to_string())?;
    let resp = room.redact(&eid, redact_reason(reason), None).await.map_err(|e| e.to_string())?;
    out(&serde_json::json!({"ok": true, "op": "redact", "event_id": resp.event_id.to_string()}));
    Ok(())
}

async fn cmd_leave(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str) -> Result<(), String> {
    let room = synced_room(hs, user, pass, device_id, room_id).await?;
    room.leave().await.map_err(|e| e.to_string())?;
    out(&serde_json::json!({"ok": true, "op": "leave", "room_id": room_id}));
    Ok(())
}

async fn cmd_forget(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str) -> Result<(), String> {
    let room = synced_room(hs, user, pass, device_id, room_id).await?;
    room.forget().await.map_err(|e| e.to_string())?;
    out(&serde_json::json!({"ok": true, "op": "forget", "room_id": room_id}));
    Ok(())
}

async fn cmd_room_info(hs: &str, user: &str, pass: &str, device_id: Option<&str>, room_id: &str) -> Result<(), String> {
    use matrix_sdk::EncryptionState;
    let room = synced_room(hs, user, pass, device_id, room_id).await?;
    let encrypted = match room.latest_encryption_state().await {
        Ok(EncryptionState::Encrypted) => Some(true),
        Ok(EncryptionState::NotEncrypted) => Some(false),
        _ => None,
    };
    let name = room.name();
    out(&room_info_json(room_id, encrypted, room.joined_members_count(), room.invited_members_count(), name.as_deref(), membership_str(room.state())));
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

/// Writes a secret to `path` with mode 600 (owner only), replacing any file.
/// The value never goes to stdout or stderr.
#[cfg(unix)]
fn write_secret_file(path: &str, value: &str) -> Result<(), String> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;
    let mut f = std::fs::OpenOptions::new()
        .write(true).create(true).truncate(true).mode(0o600)
        .open(path).map_err(|_| "cannot write key file".to_string())?;
    // A pre-existing file keeps its old mode with OpenOptions::mode; force 600.
    {
        use std::os::unix::fs::PermissionsExt;
        f.set_permissions(std::fs::Permissions::from_mode(0o600)).map_err(|_| "cannot chmod key file".to_string())?;
    }
    f.write_all(value.as_bytes()).map_err(|_| "cannot write key file".to_string())
}

/// Without Unix modes the file is just created or truncated.
#[cfg(not(unix))]
fn write_secret_file(path: &str, value: &str) -> Result<(), String> {
    use std::io::Write;
    let mut f = std::fs::OpenOptions::new()
        .write(true).create(true).truncate(true)
        .open(path).map_err(|_| "cannot write key file".to_string())?;
    f.write_all(value.as_bytes()).map_err(|_| "cannot write key file".to_string())
}

/// What `ensure-backup` prints: the state, never the key. The key goes to a
/// file only when this call created the storage.
fn ensure_backup_report(core_json: &str, key_file: &str) -> Result<serde_json::Value, String> {
    backup_report("ensure-backup", core_json, key_file)
}

/// What `reset-backup` prints: same shape as [`ensure_backup_report`] plus the
/// core's `error_kind`; the new key goes to the file only.
fn reset_backup_report(core_json: &str, key_file: &str) -> Result<serde_json::Value, String> {
    backup_report("reset-backup", core_json, key_file)
}

fn backup_report(op: &str, core_json: &str, key_file: &str) -> Result<serde_json::Value, String> {
    let v: serde_json::Value = serde_json::from_str(core_json).map_err(|_| "bad core json".to_string())?;
    let state = v.get("state").and_then(|s| s.as_str()).unwrap_or("error").to_string();
    let mut key_written = false;
    if let Some(key) = v.get("recovery_key").and_then(|k| k.as_str()) {
        write_secret_file(key_file, key)?;
        key_written = true;
    }
    let ok = state == "created" || state == "enabled";
    let mut o = serde_json::json!({"ok": ok, "op": op, "state": state, "key_written": key_written});
    if let Some(e) = v.get("error").and_then(|e| e.as_str()) { o["error"] = serde_json::json!(scrub(e, "")); }
    if let Some(k) = v.get("error_kind").and_then(|e| e.as_str()) { o["error_kind"] = serde_json::json!(k); }
    Ok(o)
}

/// Same logic as `barechat_ensure_history_backup`, on the console's Client.
async fn cmd_ensure_backup(hs: &str, user: &str, pass: &str, device_id: Option<&str>, key_file: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    let json = barechat_core::ensure_history_backup_for_client(&client).await;
    out(&ensure_backup_report(&json, key_file)?);
    Ok(())
}

/// Recovery key lost: deletes the account's old server backup and creates a new
/// one (history only the old backup held is lost). The NEW key goes to the file.
async fn cmd_reset_backup(hs: &str, user: &str, pass: &str, device_id: Option<&str>, key_file: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    let json = barechat_core::reset_history_backup_for_client(&client).await;
    out(&reset_backup_report(&json, key_file)?);
    Ok(())
}

/// Same logic as `barechat_check_recovery_key`: says whether the key opens the
/// secret storage; changes nothing. The key is never printed.
async fn cmd_check_key(hs: &str, user: &str, pass: &str, device_id: Option<&str>, key_arg: &str) -> Result<(), String> {
    let key = resolve_secret(key_arg, &mut std::io::stdin().lock()).map_err(|e| e.replace("password", "recovery key"))?;
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    let json = barechat_core::check_recovery_key_for_client(&client, &key).await;
    let v: serde_json::Value = serde_json::from_str(&json).map_err(|_| "bad core json".to_string())?;
    let state = v.get("state").and_then(|s| s.as_str()).unwrap_or("error");
    let mut o = serde_json::json!({"ok": state == "valid", "op": "check-key", "state": state});
    if let Some(e) = v.get("error").and_then(|e| e.as_str()) { o["error"] = serde_json::json!(scrub(e, &key)); }
    out(&o);
    Ok(())
}

/// Same logic as `barechat_new_recovery_key`: a new key on request, the old one
/// stops working. The NEW key goes to the file.
async fn cmd_new_key(hs: &str, user: &str, pass: &str, device_id: Option<&str>, key_file: &str) -> Result<(), String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    let json = barechat_core::new_recovery_key_for_client(&client).await;
    out(&backup_report("new-key", &json, key_file)?);
    Ok(())
}

/// Restore room keys from the server-side backup with the recovery key held in
/// `key_arg` (`@FILE`, `-` for stdin, literal kept only for symmetry with the
/// password slot).
async fn cmd_recover_backup(hs: &str, user: &str, pass: &str, device_id: Option<&str>, key_arg: &str) -> Result<(), String> {
    let key = resolve_secret(key_arg, &mut std::io::stdin().lock()).map_err(|e| e.replace("password", "recovery key"))?;
    let client = authed_client(hs, user, pass, device_id).await?;
    first_sync(&client).await?;
    client.encryption().wait_for_e2ee_initialization_tasks().await;
    match client.encryption().recovery().recover_and_fix_backup(&key).await {
        Ok(()) => out(&serde_json::json!({"ok": true, "op": "recover-backup"})),
        Err(e) => {
            out(&serde_json::json!({"ok": false, "op": "recover-backup", "error": scrub(&e.to_string(), &key)}));
            std::process::exit(1);
        }
    }
    Ok(())
}

fn usage() -> ! {
    eprintln!("usage: bc-console <versions|register|login|ignore|unignore|form-login|create-room|invite|join|send|burst|send-file|fetch-media|react|redact|sync|timeline|rooms|hub-view|hub-local|chat-list|view|e2ee-status|ensure-backup|reset-backup|recover-backup|check-key|new-key|first-sync|open-room|roundtrip|revoke-check|prune-devices|prune-rooms|logout-devices> [args...]");
    eprintln!("  env BARECHAT_HS required; auth args: <user> <pass> [--device-id ID]; <pass> may be - (stdin) or @FILE");
    eprintln!("  hub-view: READ-ONLY, the hub catalog at BC_HUB_DIR (space, project rooms, agent contacts) as JSON; no BARECHAT_HS, no login");
    eprintln!("  ensure-backup <user> <pass> <key-file>: creates the key backup when absent, key goes to the file (mode 600), never stdout");
    eprintln!("  reset-backup <user> <pass> <key-file>: recovery key lost: deletes the old server backup, creates a new one; the NEW key goes to the file (mode 600), never stdout");
    eprintln!("  recover-backup <user> <pass> @KEYFILE: restore room keys from the backup");
    eprintln!("  check-key <user> <pass> @KEYFILE: says whether the recovery key opens the secret storage; changes nothing");
    eprintln!("  new-key <user> <pass> <key-file>: a new recovery key on a device that holds the secrets; the old key stops working, the NEW key goes to the file");
    eprintln!("  prune-devices <user> <pass> [--older-than-hours N] [--dry-run] [--logout-self]: deletes the account's other devices not seen for N hours (default 24; UIA password answer), never the running session; prints counts and ids");
    eprintln!("  prune-rooms <user> <pass> [--older-than-hours N] [--peer <user>]... [--dry-run] [--logout-self]: leaves and forgets joined or invited rooms created by the account or a named peer with no activity for N hours (default 24); other people's rooms are never touched; prints counts only");
    eprintln!("  send-file <user> <pass> <room-id> <path> [--kind file|image|video|audio|voice|video-note|sticker] [--caption TEXT] [--mime TYPE] [--duration-ms N] [--dims WxH] [--thumb PATH] [--wait SECS]: sends a file through the app's media path; prints one JSON line with event_id, kind, name, size, sha256 (exit 1 with queued:true when not confirmed in time)");
    eprintln!("  offline-send <user> <pass> <room-id> <path> [--kind file|image|video|audio|voice|video-note|sticker] [--caption TEXT] [--wait SECS]: saves a file and prints event_id, kind, name, size, sha256; exit 0 even without confirmed-delivery (default wait 0)");
    eprintln!("  saved-file-sha <user> <pass> <path>: reads a file and prints its sha256 hash; exit 0");
    eprintln!("  fetch-media <user> <pass> <room-id> <event-id> <out-dir>: downloads (decrypts) the attachment into <out-dir>/<name>; prints msgtype, name, size, sha256, video_note, voice, has_thumbnail (exit 2 with error redacted|not_found)");
    eprintln!("  burst <user> <pass> <per-minute> <seconds> <room-id>...: a paced stream of messages into the rooms in turn from one session; prints sent, failed and the last body per room");
    eprintln!("  react <user> <pass> <room-id> <event-id> <key>: annotate an event; prints the reaction event id");
    eprintln!("  timeline <user> <pass> <room-id> [limit]: events carry redacted and reactions [{{key,count}}]");
    eprintln!("  ignore | unignore <user> <pass> <user-id>: change the account's ignored-user list; prints the resulting ids");
    eprintln!("  form-login: <user> <pass>  (replays the Dart login screen FFI path)");
    eprintln!("  chat-list [--config JSON]: READ-ONLY, the core's chat list (sections, previews, counts) as barechat_chat_list_state returns it");
    eprintln!("  rooms | view <room-id> [limit=50]: READ-ONLY, see tool/console/READONLY-VIEW.md (with BC_TOKEN_FILE no user/pass)");
    std::process::exit(2);
}

fn print_help() -> ! {
    println!("usage: bc-console <versions|register|login|ignore|unignore|form-login|create-room|invite|join|send|burst|send-file|fetch-media|react|redact|sync|timeline|rooms|hub-view|hub-local|chat-list|view|e2ee-status|ensure-backup|reset-backup|recover-backup|check-key|new-key|first-sync|open-room|roundtrip|revoke-check|prune-devices|prune-rooms|logout-devices> [args...]");
    println!("  env BARECHAT_HS required; auth args: <user> <pass> [--device-id ID]; <pass> may be - (stdin) or @FILE");
    println!("  hub-view: READ-ONLY, the hub catalog at BC_HUB_DIR (space, project rooms, agent contacts) as JSON; no BARECHAT_HS, no login");
    println!("  hub-local: the hub inside the app in BC_HUB_DIR (made when empty): rooms | view <room> | call <tool> <args-json> | join <-|@FILE> | sync | status | serve (these, one per stdin line, on one open hub); no BARECHAT_HS, no login");
    println!("  ensure-backup <user> <pass> <key-file>: creates the key backup when absent, key goes to the file (mode 600), never stdout");
    println!("  reset-backup <user> <pass> <key-file>: recovery key lost: deletes the old server backup, creates a new one; the NEW key goes to the file (mode 600), never stdout");
    println!("  recover-backup <user> <pass> @KEYFILE: restore room keys from the backup");
    println!("  prune-devices <user> <pass> [--older-than-hours N] [--dry-run] [--logout-self]: deletes the account's other devices not seen for N hours (default 24; UIA password answer), never the running session; prints counts and ids");
    println!("  prune-rooms <user> <pass> [--older-than-hours N] [--peer <user>]... [--dry-run] [--logout-self]: leaves and forgets joined or invited rooms created by the account or a named peer with no activity for N hours (default 24); other people's rooms are never touched; prints counts only");
    println!("  send-file <user> <pass> <room-id> <path> [--kind file|image|video|audio|voice|video-note|sticker] [--caption TEXT] [--mime TYPE] [--duration-ms N] [--dims WxH] [--thumb PATH] [--wait SECS]: sends a file through the app's media path; prints one JSON line with event_id, kind, name, size, sha256 (exit 1 with queued:true when not confirmed in time)");
    println!("  offline-send <user> <pass> <room-id> <path> [--kind file|image|video|audio|voice|video-note|sticker] [--caption TEXT] [--wait SECS]: saves a file and prints event_id, kind, name, size, sha256; exit 0 even without confirmed-delivery (default wait 0)");
    println!("  saved-file-sha <user> <pass> <path>: reads a file and prints its sha256 hash; exit 0");
    println!("  fetch-media <user> <pass> <room-id> <event-id> <out-dir>: downloads (decrypts) the attachment into <out-dir>/<name>; prints msgtype, name, size, sha256, video_note, voice, has_thumbnail (exit 2 with error redacted|not_found)");
    println!("  react <user> <pass> <room-id> <event-id> <key>: annotate an event; prints the reaction event id");
    println!("  timeline <user> <pass> <room-id> [limit]: events carry redacted and reactions [{{key,count}}]");
    println!("  ignore | unignore <user> <pass> <user-id>: change the account's ignored-user list; prints the resulting ids");
    println!("  form-login: <user> <pass>  (replays the Dart login screen FFI path)");
    println!("  rooms | view <room-id> [limit=50]: READ-ONLY, see tool/console/READONLY-VIEW.md (with BC_TOKEN_FILE no user/pass)");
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
    // REQ-ROOM-045: the caller names the job slot (a ':' makes it per-call).
    let disc_op = cstr("discover_homeserver:console")?;
    let rc = unsafe { barechat_core::barechat_discover_homeserver(handle, hs_c.as_ptr(), disc_op.as_ptr()) };
    if rc != 0 {
        unsafe { barechat_core::barechat_destroy(handle) };
        return Err(format!("barechat_discover_homeserver rc={rc}"));
    }
    let mut discovered = serde_json::json!({});
    for _ in 0..600 {
        discovered = peek(unsafe { barechat_core::barechat_job_poll(handle, disc_op.as_ptr()) });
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
        // {"phase":"request"} is progress, not the outcome.
        if auth.get("ok").is_some() || auth.get("error").is_some() {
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

// ---------------------------------------------------------------------------
// Secret input and probe verbs
// ---------------------------------------------------------------------------

/// Resolve the password argument. `-` reads one line from `stdin`,
/// `@PATH` reads the first line of the file at PATH, anything else is the
/// literal value (kept for the existing scenarios). Trailing CR/LF stripped.
fn resolve_secret(arg: &str, stdin: &mut dyn std::io::BufRead) -> Result<String, String> {
    let mut line = String::new();
    if arg == "-" {
        stdin.read_line(&mut line).map_err(|_| "cannot read password from stdin".to_string())?;
    } else if let Some(path) = arg.strip_prefix('@') {
        let text = std::fs::read_to_string(path).map_err(|_| "cannot read password file".to_string())?;
        line = text.lines().next().unwrap_or("").to_string();
    } else {
        return Ok(arg.to_string());
    }
    let line = line.trim_end_matches(['\r', '\n']).to_string();
    if line.is_empty() { return Err("password is empty".to_string()); }
    Ok(line)
}

/// Classify an error for a step line without leaking secrets: the text is
/// cut to 300 chars and any occurrence of the password is masked.
fn scrub(msg: &str, secret: &str) -> String {
    let m = if secret.len() >= 3 { msg.replace(secret, "***") } else { msg.to_string() };
    m.chars().take(300).collect()
}

fn step(name: &str, ok: bool, ms: u128, detail: serde_json::Value) {
    out(&serde_json::json!({"step": name, "ok": ok, "ms": ms as u64, "detail": detail}));
}

fn step_exit(name: &str, started: std::time::Instant, r: Result<serde_json::Value, String>, secret: &str) -> Result<(), String> {
    let ms = started.elapsed().as_millis();
    match r {
        Ok(d) => { let ok = d.get("ok").and_then(|v| v.as_bool()).unwrap_or(true); step(name, ok, ms, d); if !ok { std::process::exit(1); } }
        Err(e) => { step(name, false, ms, serde_json::json!({"error": scrub(&e, secret)})); std::process::exit(1); }
    }
    Ok(())
}

/// Login, then the first /sync, then the time until every joined room has a
/// display name (what the room list needs to be usable).
async fn probe_first_sync(hs: &str, user: &str, pass: &str, device_id: Option<&str>) -> Result<serde_json::Value, String> {
    let t0 = std::time::Instant::now();
    let client = authed_client(hs, user, pass, device_id).await?;
    let login_ms = t0.elapsed().as_millis() as u64;
    let t1 = std::time::Instant::now();
    client.sync_once(SyncSettings::default().timeout(Duration::from_secs(0))).await.map_err(|e| e.to_string())?;
    let first_sync_ms = t1.elapsed().as_millis() as u64;
    let rooms = client.joined_rooms();
    for r in rooms.iter() { let _ = r.display_name().await; }
    let usable_ms = t1.elapsed().as_millis() as u64;
    let ids: Vec<String> = rooms.iter().map(|r| r.room_id().to_string()).collect();
    Ok(serde_json::json!({"login_ms": login_ms, "first_sync_ms": first_sync_ms, "rooms_usable_ms": usable_ms, "rooms": ids.len(), "room_ids": ids}))
}

/// Open each room like the UI: members, then the last `limit` events.
async fn probe_open_rooms(hs: &str, user: &str, pass: &str, device_id: Option<&str>, limit: u64, room_ids: &[&str]) -> Result<serde_json::Value, String> {
    let client = authed_client(hs, user, pass, device_id).await?;
    client.sync_once(SyncSettings::default().timeout(Duration::from_secs(0))).await.map_err(|e| e.to_string())?;
    let mut per = Vec::new();
    let mut all_ok = true;
    for id in room_ids {
        let t = std::time::Instant::now();
        let res: Result<(usize, usize, u64, u64), String> = async {
            let rid = RoomId::parse(*id).map_err(|e| e.to_string())?;
            let room = client.get_room(&rid).ok_or_else(|| "room not found locally".to_string())?;
            let tm = std::time::Instant::now();
            let members = room.members(matrix_sdk::RoomMemberships::JOIN).await.map_err(|e| e.to_string())?;
            let members_ms = tm.elapsed().as_millis() as u64;
            let th = std::time::Instant::now();
            let mut o = MessagesOptions::backward();
            o.limit = UInt::new(limit).unwrap_or(UInt::new(20).unwrap());
            let msgs = room.messages(o).await.map_err(|e| e.to_string())?;
            Ok((members.len(), msgs.chunk.len(), members_ms, th.elapsed().as_millis() as u64))
        }.await;
        let ms = t.elapsed().as_millis() as u64;
        match res {
            Ok((m, h, mm, hm)) => per.push(serde_json::json!({"room_id": id, "ok": true, "ms": ms, "timeline_ms": hm, "members": m, "events": h, "members_ms": mm})),
            Err(e) => { all_ok = false; per.push(serde_json::json!({"room_id": id, "ok": false, "ms": ms, "error": scrub(&e, pass)})); }
        }
    }
    Ok(serde_json::json!({"ok": all_ok, "rooms": per}))
}

/// Send from one session and see the event arrive through a second session of
/// the same account via /sync.
async fn probe_roundtrip(hs: &str, user: &str, pass: &str, room_id: &str, body: &str) -> Result<serde_json::Value, String> {
    let a = authed_client(hs, user, pass, None).await?;
    let b = authed_client(hs, user, pass, None).await?;
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let mut token = b.sync_once(SyncSettings::default().timeout(Duration::from_secs(0))).await.map_err(|e| e.to_string())?.next_batch;
    a.sync_once(SyncSettings::default().timeout(Duration::from_secs(0))).await.map_err(|e| e.to_string())?;
    let room = a.get_room(&rid).ok_or_else(|| "room not found locally".to_string())?;
    let acct = barechat_core::AccountState::shared();
    barechat_core::ensure_recipient_devices_fresh(&acct, &room).await;
    let t = std::time::Instant::now();
    let val = serde_json::to_value(RoomMessageEventContent::text_plain(body)).unwrap_or(serde_json::json!({}));
    let eid = match barechat_core::send_text_message_checked_with_outbox(&acct, None, None, &room, val).await.map_err(|e| e.to_string())? {
        barechat_core::SendOutcome::Sent(e) => e.to_string(),
        barechat_core::SendOutcome::Queued(_) => return Err("send was queued, not sent".to_string()),
        barechat_core::SendOutcome::Failed(_, e) => return Err(e),
    };
    let sent_ms = t.elapsed().as_millis() as u64;
    let deadline = std::time::Instant::now() + Duration::from_secs(30);
    while std::time::Instant::now() < deadline {
        let resp = b.sync_once(SyncSettings::default().token(token.clone()).timeout(Duration::from_secs(5))).await.map_err(|e| e.to_string())?;
        token = resp.next_batch.clone();
        if let Some(j) = resp.rooms.joined.get(&rid) {
            if j.timeline.events.iter().any(|e| e.raw().get_field::<String>("event_id").ok().flatten().as_deref() == Some(eid.as_str())) {
                return Ok(serde_json::json!({"sent_ms": sent_ms, "received_ms": t.elapsed().as_millis() as u64}));
            }
        }
    }
    Ok(serde_json::json!({"ok": false, "error": "message not received by second session within 30 s", "sent_ms": sent_ms}))
}

// START_REVOKE_PROBE_DRAIN
/// purpose: Read a broadcast channel until the predicate hits or the
/// window ends. The session-change channel has capacity 1 and every
/// concurrent 401 response broadcasts, so a receiver that slept
/// through them first reports `Lagged(n)` (overwritten entries)
/// while the newest change stays buffered for the next recv; a
/// `try_recv` loop that exits on the first error loses that change
/// (the old probe reported a healthy core as not session-ended).
/// Count lagged entries and keep reading until the deadline.
/// input: receiver, window length, match predicate.
/// output: (matched, lagged entries skipped).
/// sideEffects: none beyond consuming the receiver.
async fn drain_broadcast_match<T: Clone>(
    rx: &mut tokio::sync::broadcast::Receiver<T>,
    window: Duration,
    is_match: impl Fn(&T) -> bool,
) -> (bool, u64) {
    let deadline = std::time::Instant::now() + window;
    let mut lagged: u64 = 0;
    loop {
        let remaining = deadline.saturating_duration_since(std::time::Instant::now());
        if remaining.is_zero() { break; }
        match tokio::time::timeout(remaining, rx.recv()).await {
            Ok(Ok(value)) => if is_match(&value) { return (true, lagged); },
            Ok(Err(tokio::sync::broadcast::error::RecvError::Lagged(n))) => lagged += n as u64,
            Ok(Err(tokio::sync::broadcast::error::RecvError::Closed)) => break,
            Err(_) => break,
        }
    }
    (false, lagged)
}
// END_REVOKE_PROBE_DRAIN

fn revoke_window() -> Duration {
    match std::env::var("BC_REVOKE_WINDOW_MS") {
        Ok(v) => match v.trim().parse::<u64>() {
            Ok(ms) if ms > 0 => Duration::from_millis(ms),
            _ => Duration::from_millis(2000),
        },
        Err(_) => Duration::from_millis(2000),
    }
}

/// Revoke this session's token with a real logout, then call the server with
/// the dead token: expect M_UNKNOWN_TOKEN with soft_logout=false, and the core
/// to publish the session-ended change.
async fn probe_revoke(hs: &str, user: &str, pass: &str) -> Result<serde_json::Value, String> {
    use ruma::api::{error::ErrorKind, client::{session::logout, account::whoami}};
    let client = authed_client(hs, user, pass, None).await?;
    let mut changes = client.subscribe_to_session_changes();
    client.send(logout::v3::Request::new()).await.map_err(|e| e.to_string())?;
    let (refused, soft) = match client.send(whoami::v3::Request::new()).await {
        Ok(_) => (false, None),
        Err(e) => match e.client_api_error_kind() {
            Some(ErrorKind::UnknownToken(d)) => (true, Some(d.soft_logout)),
            _ => (false, None),
        },
    };
    let window = revoke_window();
    let (core_reported, lagged) = drain_broadcast_match(&mut changes, window, |c| {
        matches!(c, matrix_sdk::SessionChange::UnknownToken { .. })
    }).await;
    let ok = refused && soft == Some(false) && core_reported;
    Ok(serde_json::json!({"ok": ok, "refused_unknown_token": refused, "soft_logout": soft, "core_reported_session_ended": core_reported, "lagged": lagged, "window_ms": window.as_millis() as u64}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use matrix_sdk_common::deserialized_responses::{UnableToDecryptReason as R, VerificationLevel, WithheldCode};
    #[test]
    fn utd_reason_text_maps_every_variant() {
        assert_eq!(utd_reason_text(&R::MissingMegolmSession { withheld_code: None }), "missing_session");
        assert_eq!(utd_reason_text(&R::MissingMegolmSession { withheld_code: Some(WithheldCode::Unverified) }), "missing_session withheld=m.unverified");
        assert_eq!(utd_reason_text(&R::MissingMegolmSession { withheld_code: Some(WithheldCode::Blacklisted) }), "missing_session withheld=m.blacklisted");
        assert_eq!(utd_reason_text(&R::MissingMegolmSession { withheld_code: Some(WithheldCode::NoOlm) }), "missing_session withheld=m.no_olm");
        assert_eq!(utd_reason_text(&R::MissingMegolmSession { withheld_code: Some(WithheldCode::Unauthorised) }), "missing_session withheld=m.unauthorised");
        assert_eq!(utd_reason_text(&R::UnknownMegolmMessageIndex), "unknown_index");
        assert_eq!(utd_reason_text(&R::MegolmDecryptionFailure), "decryption_failure");
        assert_eq!(utd_reason_text(&R::MalformedEncryptedEvent), "malformed");
        assert_eq!(utd_reason_text(&R::PayloadDeserializationFailure), "payload_deserialization");
        assert_eq!(utd_reason_text(&R::MismatchedIdentityKeys), "mismatched_identity_keys");
        assert_eq!(utd_reason_text(&R::SenderIdentityNotTrusted(VerificationLevel::UnsignedDevice)), format!("sender_not_trusted {}", VerificationLevel::UnsignedDevice));
        assert_eq!(utd_reason_text(&R::Unknown), "unknown");
    }
    #[test]
    fn cached_page_says_why_it_is_not_live() {
        let mut page = serde_json::json!({"ok": true, "events": []});
        mark_from_cache(&mut page, "M_UNKNOWN injected");
        assert_eq!(page["fromCache"], true);
        assert_eq!(page["liveError"], "M_UNKNOWN injected");
    }

    #[test]
    fn set_utd_reason_creates_or_extends_encrypted() {
        let mut ev = serde_json::json!({"type": "m.room.encrypted"});
        set_utd_reason(&mut ev, "unknown_index");
        assert_eq!(ev["encrypted"]["utd_reason"], "unknown_index");
        let mut ev2 = console_event_json(&serde_json::json!({"type": "m.room.encrypted", "content": {"session_id": "S"}}));
        set_utd_reason(&mut ev2, "missing_session");
        assert_eq!(ev2["encrypted"]["session_id"], "S");
        assert_eq!(ev2["encrypted"]["utd_reason"], "missing_session");
    }
    #[test]
    fn room_info_json_has_expected_keys() {
        let v = room_info_json("!r:s", Some(true), 2, 1, Some("N"), "join");
        assert_eq!(v["ok"], true);
        assert_eq!(v["op"], "room-info");
        assert_eq!(v["room_id"], "!r:s");
        assert_eq!(v["encrypted"], true);
        assert_eq!(v["joined_members"], 2);
        assert_eq!(v["invited_members"], 1);
        assert_eq!(v["name"], "N");
        assert_eq!(v["membership"], "join");
        let u = room_info_json("!r:s", None, 0, 0, None, "leave");
        assert!(u["encrypted"].is_null() && u["name"].is_null());
        assert_eq!(room_info_json("!r:s", Some(false), 0, 0, None, "join")["encrypted"], false);
    }
    #[tokio::test]
    async fn drain_broadcast_match_skips_lagged_and_finds_buffered() {
        // Capacity-1 channel overflowed before any recv: the receiver
        // must report Lagged(2) first and still deliver the buffered
        // newest value on the next recv (the old try_recv drain
        // exited on that first Lagged error and lost it).
        let (tx, mut rx) = tokio::sync::broadcast::channel::<i32>(1);
        for v in [1, 2, 3] { tx.send(v).unwrap(); }
        let (found, lagged) = drain_broadcast_match(&mut rx, Duration::from_millis(200), |v| *v == 3).await;
        assert!(found);
        assert_eq!(lagged, 2);
    }
    #[tokio::test]
    async fn drain_broadcast_match_times_out_without_match() {
        let (tx, mut rx) = tokio::sync::broadcast::channel::<i32>(1);
        tx.send(9).unwrap();
        let (found, lagged) = drain_broadcast_match(&mut rx, Duration::from_millis(50), |v| *v == 3).await;
        assert!(!found);
        assert_eq!(lagged, 0);
    }
    #[test]
    fn membership_names_are_matrix_membership_values() {
        use matrix_sdk::RoomState;
        assert_eq!(membership_str(RoomState::Joined), "join");
        assert_eq!(membership_str(RoomState::Invited), "invite");
        assert_eq!(membership_str(RoomState::Left), "leave");
        assert_eq!(membership_str(RoomState::Knocked), "knock");
        assert_eq!(membership_str(RoomState::Banned), "ban");
    }
    #[test]
    fn redact_reason_empty_is_none() {
        assert_eq!(redact_reason(None), None);
        assert_eq!(redact_reason(Some("")), None);
        assert_eq!(redact_reason(Some("spam")), Some("spam"));
    }
    #[test]
    fn console_event_json_marks_redacted_encrypted() {
        let redacted = serde_json::json!({
            "type": "m.room.encrypted", "sender": "@a:s", "event_id": "$r", "content": {},
            "unsigned": {"redacted_because": {"type": "m.room.redaction"}}
        });
        let v = console_event_json(&redacted);
        assert_eq!(v["type"], "m.room.encrypted");
        assert_eq!(v["event_id"], "$r");
        assert_eq!(v["redacted"], true);
        let top = serde_json::json!({"type": "m.room.encrypted", "redacted_because": {}});
        assert_eq!(console_event_json(&top)["redacted"], true);
        let normal = serde_json::json!({
            "type": "m.room.encrypted", "sender": "@a:s", "event_id": "$n",
            "content": {"algorithm": "m.megolm.v1.aes-sha2"}, "unsigned": {}
        });
        assert_eq!(console_event_json(&normal)["redacted"], false);
        assert_eq!(console_event_json(&serde_json::Value::Null)["redacted"], false);
    }
    #[test]
    fn console_event_json_passes_encrypted_detail_but_no_ciphertext() {
        let enc = serde_json::json!({
            "type": "m.room.encrypted", "sender": "@a:s", "event_id": "$u", "origin_server_ts": 1234,
            "content": {"algorithm": "m.megolm.v1.aes-sha2", "device_id": "DEV1",
                        "session_id": "sess0123456789", "sender_key": "SK", "ciphertext": "SECRETCT"}
        });
        let v = console_event_json(&enc);
        assert_eq!(v["origin_server_ts"], 1234);
        assert_eq!(v["encrypted"]["algorithm"], "m.megolm.v1.aes-sha2");
        assert_eq!(v["encrypted"]["device_id"], "DEV1");
        assert_eq!(v["encrypted"]["session_id"], "sess0123456789");
        let text = v.to_string();
        assert!(!text.contains("SECRETCT") && !text.contains("SK\""));
        let msg = serde_json::json!({"type": "m.room.message", "content": {"body": "x"}});
        assert!(console_event_json(&msg).get("encrypted").is_none());
        let red = serde_json::json!({"type": "m.room.encrypted", "unsigned": {"redacted_because": {}},
            "content": {"session_id": "s"}});
        assert!(console_event_json(&red).get("encrypted").is_none());
    }
    #[test]
    fn timeline_events_carry_reaction_counts_and_redaction() {
        let react = |id: &str, target: &str, key: &str, redacted: bool| {
            let mut v = serde_json::json!({"type": "m.reaction", "event_id": id, "content": {
                "m.relates_to": {"rel_type": "m.annotation", "event_id": target, "key": key}}});
            if redacted {
                v = serde_json::json!({"type": "m.reaction", "event_id": id, "content": {},
                    "unsigned": {"redacted_because": {}}});
            }
            console_event_json(&v)
        };
        let msg = |id: &str| console_event_json(&serde_json::json!({
            "type": "m.room.message", "event_id": id, "content": {"body": "b"}}));
        let mut evs = vec![
            react("$r1", "$m", "\u{1f44d}", false), react("$r2", "$m", "\u{1f44d}", false),
            react("$r3", "$m", "x", false), react("$r4", "$m", "gone", true),
            react("$r5", "$other", "y", false), msg("$m"), msg("$plain"),
        ];
        assert_eq!(evs[0]["relates_to"]["event_id"], "$m");
        assert!(evs[3].get("relates_to").is_none() && evs[3]["redacted"] == true);
        attach_reactions(&mut evs);
        assert_eq!(evs[5]["reactions"], serde_json::json!([{"key": "\u{1f44d}", "count": 2}, {"key": "x", "count": 1}]));
        assert_eq!(evs[6]["reactions"], serde_json::json!([]));
        assert_eq!(evs[5]["redacted"], false);
        // the redacted reaction does not count, a reaction on another event stays there
        assert!(!evs[5]["reactions"].to_string().contains("gone"));
        assert_eq!(evs[0]["reactions"], serde_json::json!([]));
    }
    /// Offline homeserver for `react`: logs in, syncs one joined room and records
    /// every PUT whose path is an event send (path and body).
    async fn mock_hs(listener: tokio::net::TcpListener, sent: std::sync::Arc<std::sync::Mutex<Vec<(String, String)>>>) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let sent = sent.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16384];
                let mut pending: Vec<u8> = Vec::new();
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                    };
                    let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let len: usize = head.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + len {
                        match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                    }
                    let body = String::from_utf8_lossy(&pending[header_end..header_end + len]).to_string();
                    pending.drain(..header_end + len);
                    let mut it = head.lines().next().unwrap_or("").split_whitespace();
                    let method = it.next().unwrap_or("").to_string();
                    let path = it.next().unwrap_or("").to_string();
                    let reply = if path.contains("/login") {
                        "{\"user_id\":\"@u:mock\",\"access_token\":\"tok\",\"device_id\":\"DEV\"}".to_string()
                    } else if path.contains("/sync") {
                        "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{\"!r:mock\":{}}}}".to_string()
                    } else if method == "PUT" && path.contains("/send/") {
                        sent.lock().unwrap().push((path.split('?').next().unwrap_or("").to_owned(), body));
                        "{\"event_id\":\"$react1\"}".to_string()
                    } else if path.contains("/keys/upload") {
                        "{\"one_time_key_counts\":{\"signed_curve25519\":50}}".to_string()
                    } else if path.contains("/keys/query") {
                        "{\"device_keys\":{},\"failures\":{}}".to_string()
                    } else if path.contains("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    } else if path.contains("/members") || path.contains("/messages") {
                        "{\"chunk\":[]}".to_string()
                    } else {
                        "{}".to_string()
                    };
                    let status = if path.contains("/state/m.room.encryption") { "404 Not Found" } else { "200 OK" };
                    let reply = if status == "200 OK" { reply } else { "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"plain room\"}".to_string() };
                    let out = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{reply}", reply.len());
                    if socket.write_all(out.as_bytes()).await.is_err() { return; }
                    let _ = socket.flush().await;
                }
            });
        }
    }
    #[tokio::test(flavor = "multi_thread")]
    async fn react_sends_one_annotation_event_with_the_key() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let url = format!("http://{}", listener.local_addr().unwrap());
        let sent = std::sync::Arc::new(std::sync::Mutex::new(Vec::new()));
        let server = tokio::spawn(mock_hs(listener, sent.clone()));
        // a real store (as every console run has) gives the client its crypto machine
        let dir = std::env::temp_dir().join("bc_console_react_mock");
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        unsafe { std::env::set_var("BARECHAT_DB_PATH", dir.join("bc.db")); }
        let r = cmd_react(&url, "u", "pw", None, "!r:mock", "$target:mock", "\u{1f44d}").await;
        server.abort();
        assert_eq!(r, Ok(()));
        let sent = sent.lock().unwrap();
        assert_eq!(sent.len(), 1, "one send request: {sent:?}");
        assert!(sent[0].0.contains("/send/m.reaction/"), "{}", sent[0].0);
        let body: serde_json::Value = serde_json::from_str(&sent[0].1).unwrap();
        assert_eq!(body["m.relates_to"]["rel_type"], "m.annotation");
        assert_eq!(body["m.relates_to"]["event_id"], "$target:mock");
        assert_eq!(body["m.relates_to"]["key"], "\u{1f44d}");
    }
    /// Homeserver whose /sync is answered by `sync_status`/`sync_body`.
    async fn sync_hs(listener: tokio::net::TcpListener, sync_status: &'static str, sync_body: &'static str) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16384];
                let mut pending: Vec<u8> = Vec::new();
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                    };
                    let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let len: usize = head.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + len {
                        match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                    }
                    pending.drain(..header_end + len);
                    let path = head.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
                    let (status, reply) = if path.contains("/login") {
                        ("200 OK", "{\"user_id\":\"@u:mock\",\"access_token\":\"tok\",\"device_id\":\"DEV\"}")
                    } else if path.contains("/sync") {
                        (sync_status, sync_body)
                    } else if path.contains("/versions") {
                        ("200 OK", "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}")
                    } else if path.contains("/whoami") {
                        ("200 OK", "{\"user_id\":\"@u:mock\",\"device_id\":\"DEV\"}")
                    } else if path.contains("/keys/upload") {
                        ("200 OK", "{\"one_time_key_counts\":{\"signed_curve25519\":50}}")
                    } else if path.contains("/keys/query") {
                        ("200 OK", "{\"device_keys\":{},\"failures\":{}}")
                    } else if path.contains("/members") || path.contains("/messages") {
                        ("200 OK", "{\"chunk\":[]}")
                    } else {
                        ("200 OK", "{}")
                    };
                    let out = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{reply}", reply.len());
                    if socket.write_all(out.as_bytes()).await.is_err() { return; }
                    let _ = socket.flush().await;
                }
            });
        }
    }
    const REVOKED: &str = "{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"fake revoked\",\"soft_logout\":false}";
    async fn with_sync_hs<F, Fut, T>(status: &'static str, body: &'static str, tag: &str, f: F) -> T
    where F: FnOnce(String) -> Fut, Fut: std::future::Future<Output = T> {
        // BARECHAT_DB_PATH is process-wide: one mock-homeserver test at a time.
        static ENV_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
        let _guard = ENV_LOCK.lock().await;
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(sync_hs(listener, status, body));
        let dir = std::env::temp_dir().join(format!("bc_console_first_sync_{tag}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        unsafe { std::env::set_var("BARECHAT_DB_PATH", dir.join("bc.db")); }
        let r = f(url).await;
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
        r
    }
    #[tokio::test(flavor = "multi_thread")]
    async fn rooms_fails_when_the_first_sync_is_rejected_with_401() {
        let r = with_sync_hs("401 Unauthorized", REVOKED, "rooms401", |u| async move { cmd_rooms(&u, "u", "pw", None).await }).await;
        let e = r.expect_err("a rejected /sync must fail rooms, not answer ok with 0 rooms");
        assert!(e.starts_with("first sync failed: "), "{e}");
        assert!(e.contains("M_UNKNOWN_TOKEN"), "{e}");
    }
    #[tokio::test(flavor = "multi_thread")]
    async fn view_fails_when_the_first_sync_is_rejected_with_401() {
        let r = with_sync_hs("401 Unauthorized", REVOKED, "view401", |u| async move { cmd_view(&u, "u", "pw", None, "!r:mock", 5).await }).await;
        let e = r.expect_err("a rejected /sync must fail view");
        assert!(e.starts_with("first sync failed: "), "{e}");
        assert!(e.contains("M_UNKNOWN_TOKEN"), "{e}");
    }
    #[tokio::test(flavor = "multi_thread")]
    async fn rooms_is_still_ok_when_the_first_sync_succeeds_with_an_empty_body() {
        let r = with_sync_hs("200 OK", "{\"next_batch\":\"s1\"}", "rooms200", |u| async move { cmd_rooms(&u, "u", "pw", None).await }).await;
        assert_eq!(r, Ok(()));
    }
    #[tokio::test(flavor = "multi_thread")]
    async fn first_sync_fails_within_its_bound_when_the_server_keeps_answering_500() {
        let r = with_sync_hs("500 Internal Server Error", "{\"errcode\":\"M_UNKNOWN\",\"error\":\"fake 500\"}", "sync500", |u| async move {
            let c = authed_client(&u, "u", "pw", None).await?;
            let t = std::time::Instant::now();
            // outer guard: without the bound the SDK retries for ever and this test would hang
            let r = tokio::time::timeout(Duration::from_secs(30), first_sync_within(&c, Duration::from_secs(3))).await
                .map_err(|_| "first_sync_within did not return within 30 s".to_string())?;
            Ok::<_, String>((r, t.elapsed()))
        }).await;
        let (r, took) = r.expect("client and bounded sync");
        let e = r.expect_err("a /sync that keeps answering 500 must fail the command");
        assert!(e.starts_with("first sync failed: no answer within 3 s"), "{e}");
        assert!(took < Duration::from_secs(10), "{took:?}");
    }
    #[derive(Debug)]
    struct E(&'static str, Option<Box<E>>);
    impl std::fmt::Display for E {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result { f.write_str(self.0) }
    }
    impl std::error::Error for E {
        fn source(&self) -> Option<&(dyn std::error::Error + 'static)> { self.1.as_deref().map(|e| e as _) }
    }
    #[test]
    fn error_chain_names_every_cause_once() {
        let e = E("error sending request", Some(Box::new(E("client error (Connect)", Some(Box::new(E("Connection refused (os error 111)", None)))))));
        assert_eq!(error_chain(&e), "error sending request: client error (Connect): Connection refused (os error 111)");
        let dup = E("http error: timed out", Some(Box::new(E("timed out", None))));
        assert_eq!(error_chain(&dup), "http error: timed out");
    }
    #[test]
    fn secret_from_stdin() {
        let mut r = std::io::Cursor::new(b"hunter2\r\nrest".to_vec());
        assert_eq!(resolve_secret("-", &mut r).unwrap(), "hunter2");
    }
    #[test]
    fn secret_from_file_first_line() {
        let p = std::env::temp_dir().join(format!("bcc-secret-{}", std::process::id()));
        std::fs::write(&p, "pw one\nsecond\n").unwrap();
        let arg = format!("@{}", p.display());
        let mut r = std::io::Cursor::new(Vec::new());
        assert_eq!(resolve_secret(&arg, &mut r).unwrap(), "pw one");
        std::fs::remove_file(&p).unwrap();
    }
    #[test]
    fn secret_literal_and_errors() {
        let mut r = std::io::Cursor::new(Vec::new());
        assert_eq!(resolve_secret("plain", &mut r).unwrap(), "plain");
        assert!(resolve_secret("-", &mut r).is_err());
        assert!(resolve_secret("@/nonexistent-dir-x/none", &mut r).is_err());
    }
    #[test]
    fn token_file_first_line() {
        let p = std::env::temp_dir().join(format!("bcc-token-{}", std::process::id()));
        std::fs::write(&p, "tok123\nignored\n").unwrap();
        assert_eq!(read_token_file(p.to_str().unwrap()).unwrap(), "tok123");
        std::fs::write(&p, "\n").unwrap();
        assert!(read_token_file(p.to_str().unwrap()).is_err());
        std::fs::remove_file(&p).unwrap();
        assert!(read_token_file("/nonexistent-dir-x/none").is_err());
    }
    #[test]
    fn ensure_report_writes_key_to_file_and_never_prints_it() {
        #[cfg(unix)]
        use std::os::unix::fs::PermissionsExt;
        let p = std::env::temp_dir().join(format!("bcc-key-{}", std::process::id()));
        let _ = std::fs::remove_file(&p);
        let j = serde_json::json!({"state": "created", "recovery_key": "EsTc KEY1"}).to_string();
        let r = ensure_backup_report(&j, p.to_str().unwrap()).unwrap();
        assert_eq!(r["state"], "created");
        assert_eq!(r["key_written"], true);
        assert!(!r.to_string().contains("KEY1"), "key must not be in the printed report");
        assert_eq!(std::fs::read_to_string(&p).unwrap(), "EsTc KEY1");
        #[cfg(unix)]
        assert_eq!(std::fs::metadata(&p).unwrap().permissions().mode() & 0o777, 0o600);
        std::fs::remove_file(&p).unwrap();
    }
    #[test]
    fn ensure_report_existing_file_is_tightened_and_other_states_write_nothing() {
        #[cfg(unix)]
        use std::os::unix::fs::PermissionsExt;
        let p = std::env::temp_dir().join(format!("bcc-key2-{}", std::process::id()));
        std::fs::write(&p, "old").unwrap();
        #[cfg(unix)]
        std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o644)).unwrap();
        write_secret_file(p.to_str().unwrap(), "new").unwrap();
        #[cfg(unix)]
        assert_eq!(std::fs::metadata(&p).unwrap().permissions().mode() & 0o777, 0o600);
        std::fs::remove_file(&p).unwrap();
        for (st, ok) in [("enabled", true), ("needs_recovery_key", false), ("unknown", false), ("error", false)] {
            let j = serde_json::json!({"state": st}).to_string();
            let r = ensure_backup_report(&j, "/nonexistent-dir-x/never").unwrap();
            assert_eq!(r["ok"], ok, "{st}");
            assert_eq!(r["key_written"], false);
        }
    }
    #[test]
    fn reset_report_writes_the_new_key_to_a_600_file_and_reports_errors_without_one() {
        #[cfg(unix)]
        use std::os::unix::fs::PermissionsExt;
        let p = std::env::temp_dir().join(format!("bcc-reset-{}", std::process::id()));
        let _ = std::fs::remove_file(&p);
        let j = serde_json::json!({"state": "created", "recovery_key": "EsTc NEWKEY9"}).to_string();
        let r = reset_backup_report(&j, p.to_str().unwrap()).unwrap();
        assert_eq!(r["op"], "reset-backup");
        assert_eq!(r["ok"], true);
        assert_eq!(r["key_written"], true);
        assert!(!r.to_string().contains("NEWKEY9"), "key must not be in the printed report");
        assert_eq!(std::fs::read_to_string(&p).unwrap(), "EsTc NEWKEY9");
        #[cfg(unix)]
        assert_eq!(std::fs::metadata(&p).unwrap().permissions().mode() & 0o777, 0o600);
        std::fs::remove_file(&p).unwrap();
        let e = serde_json::json!({"state": "error", "error_kind": "delete_old_backup", "error": "boom"}).to_string();
        let r = reset_backup_report(&e, "/nonexistent-dir-x/never").unwrap();
        assert_eq!(r["ok"], false);
        assert_eq!(r["error_kind"], "delete_old_backup");
        assert_eq!(r["key_written"], false);
    }
    #[test]
    fn recovery_key_from_file_first_line() {
        let p = std::env::temp_dir().join(format!("bcc-rk-{}", std::process::id()));
        std::fs::write(&p, "EsTc KEY2\n").unwrap();
        let mut r = std::io::Cursor::new(Vec::new());
        assert_eq!(resolve_secret(&format!("@{}", p.display()), &mut r).unwrap(), "EsTc KEY2");
        std::fs::remove_file(&p).unwrap();
    }
    #[test]
    fn scrub_masks_and_truncates() {
        assert_eq!(scrub("bad hunter2 here", "hunter2"), "bad *** here");
        assert_eq!(scrub(&"x".repeat(500), "pw").len(), 300);
    }
}

/// Entry point. The hidden test/diagnostic subcommands (`repro-send`,
/// `repro-send-media`, `racefix ...`) are dispatched BEFORE any runtime exists:
/// `barechat_init` builds its own tokio runtime and panics inside another one,
/// and `racefix log-filter-check` must be the first to install the logger.
fn main() {
    let args: Vec<String> = std::env::args().collect();
    match args.get(1).map(String::as_str) {
        Some("repro-send") => std::process::exit(barechat_core::console_repro::repro_send(&args[1..])),
        Some("repro-send-media") => std::process::exit(barechat_core::console_repro::repro_send_media(&args[1..])),
        Some("racefix") => std::process::exit(barechat_core::console_racefix::dispatch(&args[2..])),
        _ => {}
    }
    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .expect("tokio runtime")
        .block_on(real_main());
}

async fn real_main() {
    barechat_core::init_logging();
    let args: Vec<String> = std::env::args().collect();
    if args.len() < 2 { usage(); }
    let cmd = args[1].as_str();
    if cmd == "--help" || cmd == "-h" { print_help(); }

    // Offline commands come before the homeserver: they talk to a local hub catalog, never
    // to a server, so they must run with BARECHAT_HS unset.
    if cmd == "hub-local" {
        if let Err(e) = cmd_hub_local(&args[2..]) { fail(e); }
        return;
    }
    if cmd == "hub-view" {
        if let Err(e) = cmd_hub_view() { fail(e); }
        return;
    }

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
    // BC_TOKEN_FILE: user/pass are not given on the command line; keep the
    // positional layout by inserting placeholders that are never used.
    let token_mode = std::env::var("BC_TOKEN_FILE").map_or(false, |p| !p.is_empty());
    if token_mode && cmd != "versions" { pos.insert(0, "-"); pos.insert(1, "-"); }
    // Password slot (index 1) may be "-" (stdin) or "@file".
    let mut secret_store: Option<String> = None;
    if pos.get(1).map_or(false, |p| *p == "-" || p.starts_with('@')) && cmd != "versions" && !token_mode {
        match resolve_secret(pos[1], &mut std::io::stdin().lock()) {
            Ok(v) => secret_store = Some(v),
            Err(e) => fail(e),
        }
    }
    if let Some(v) = secret_store.as_deref() { pos[1] = v; }
    let get = |n: usize, what: &str| -> &str {
        *pos.get(n).unwrap_or_else(|| { eprintln!("missing {what}"); usage(); })
    };

    let r = match cmd {
        "versions" => cmd_versions(&hs).await,
        "register" => cmd_register(&hs, get(0, "user"), get(1, "pass"), device_id).await,
        "login" => cmd_login(&hs, get(0, "user"), get(1, "pass"), device_id).await,
        "ignore" => cmd_ignore(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "user-id"), true).await,
        "unignore" => cmd_ignore(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "user-id"), false).await,
        "form-login" => cmd_form_login(&hs, get(0, "user"), get(1, "pass")).await,
        "create-room" => {
            let encrypt = pos.contains(&"--encrypt");
            cmd_create_room(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-name"), encrypt).await
        }
        "send" => cmd_send(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "body")).await,
        "burst" => {
            let per_minute: u64 = get(2, "per-minute").parse().unwrap_or(0);
            let seconds: u64 = get(3, "seconds").parse().unwrap_or(0);
            let ids: Vec<&str> = pos.get(4..).unwrap_or_default().to_vec();
            cmd_burst(&hs, get(0, "user"), get(1, "pass"), device_id, per_minute, seconds, &ids).await
        }
        "send-reply" => cmd_send_reply(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "reply-to-event-id"), get(4, "body")).await,
        "react" => cmd_react(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "event-id"), get(4, "key")).await,
        "send-file" => {
            let opts = match parse_send_file_opts(&pos[pos.len().min(4)..]) { Ok(o) => o, Err(e) => fail(e) };
            cmd_send_file(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "path"), &opts).await
        }
        "fetch-media" => cmd_fetch_media(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "event-id"), get(4, "out-dir")).await,
        "invite" => cmd_invite(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "user-id")).await,
        "join" => cmd_join(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id")).await,
        "redact" => cmd_redact(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "event-id"), pos.get(4).copied()).await,
        "edit" => cmd_edit(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "event-id"), get(4, "body")).await,
        "thread" => cmd_thread(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "root-event-id"), get(4, "body")).await,
        "leave" => cmd_leave(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id")).await,
        "forget" => cmd_forget(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id")).await,
        "room-info" => cmd_room_info(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id")).await,
        "sync" => {
            let since = pos.get(2).copied();
            cmd_sync(&hs, get(0, "user"), get(1, "pass"), device_id, since).await
        }
        "timeline" => {
            let limit: u64 = pos.get(3).and_then(|s| s.parse().ok()).unwrap_or(10);
            cmd_timeline(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), limit).await
        }
        "rooms" => cmd_rooms(&hs, get(0, "user"), get(1, "pass"), device_id).await,
        "chat-list" => {
            let cfg = match pos.iter().position(|p| *p == "--config") {
                Some(i) => *pos.get(i + 1).unwrap_or_else(|| { eprintln!("--config needs a JSON value"); usage(); }),
                None => "",
            };
            cmd_chat_list(&hs, get(0, "user"), get(1, "pass"), device_id, cfg).await
        }
        "view" => {
            let limit: u64 = pos.get(3).and_then(|s| s.parse().ok()).unwrap_or(50);
            cmd_view(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), limit).await
        }
        "first-sync" => {
            let t = std::time::Instant::now();
            let r = probe_first_sync(&hs, get(0, "user"), get(1, "pass"), device_id).await;
            step_exit("first_sync", t, r, get(1, "pass"))
        }
        "open-room" => {
            let limit: u64 = get(2, "limit").parse().unwrap_or(20);
            let ids: Vec<&str> = pos[3..].to_vec();
            if ids.is_empty() { eprintln!("missing room-id"); usage(); }
            let t = std::time::Instant::now();
            let r = probe_open_rooms(&hs, get(0, "user"), get(1, "pass"), device_id, limit, &ids).await;
            step_exit("open_rooms", t, r, get(1, "pass"))
        }
        "roundtrip" => {
            let t = std::time::Instant::now();
            let r = probe_roundtrip(&hs, get(0, "user"), get(1, "pass"), get(2, "room-id"), get(3, "body")).await;
            step_exit("roundtrip", t, r, get(1, "pass"))
        }
        "offline-send" => {
            let opts = match parse_send_file_opts(&pos[pos.len().min(4)..]) { Ok(o) => o, Err(e) => fail(e) };
            let t = std::time::Instant::now();
            let r = cmd_offline_send(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "room-id"), get(3, "path"), &opts).await;
            step_exit("offline-send", t, r, get(1, "pass"))
        }
        "saved-file-sha" => {
            let t = std::time::Instant::now();
            let r = cmd_saved_file_sha(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "path")).await;
            step_exit("saved-file-sha", t, r, get(1, "pass"))
        }
        "revoke-check" => {
            let t = std::time::Instant::now();
            let r = probe_revoke(&hs, get(0, "user"), get(1, "pass")).await;
            step_exit("revoke", t, r, get(1, "pass"))
        }
        "prune-rooms" => cmd_prune_rooms(&hs, get(0, "user"), get(1, "pass"), device_id, &pos[pos.len().min(2)..]).await,
        "prune-devices" => cmd_prune_devices(&hs, get(0, "user"), get(1, "pass"), device_id, &pos[pos.len().min(2)..]).await,
        "logout-devices" => cmd_logout_devices(&hs, get(0, "user"), get(1, "pass"), device_id).await,
        "ensure-backup" => cmd_ensure_backup(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "key-file")).await,
        "reset-backup" => cmd_reset_backup(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "key-file")).await,
        "check-key" => cmd_check_key(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "key")).await,
        "new-key" => cmd_new_key(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "key-file")).await,
        "recover-backup" => cmd_recover_backup(&hs, get(0, "user"), get(1, "pass"), device_id, get(2, "key")).await,
        "e2ee-status" => cmd_e2ee(&hs, get(0, "user"), get(1, "pass"), device_id).await,
        _ => usage(),
    };
    if let Err(e) = r { fail(e); }
}
