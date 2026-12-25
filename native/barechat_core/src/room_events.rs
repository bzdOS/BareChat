// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── get single event (pinned) ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_event(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => { let _ = e; return std::ptr::null_mut(); } };
    let eid = match ruma::EventId::parse(ffi_core::cstr_arg!(bc, event_id)) { Ok(e) => e, Err(_) => return std::ptr::null_mut() };
    let json = bc.rt.block_on(async {
        match room.event(&eid, None).await {
            Ok(ev) => {
                let raw: serde_json::Value = match ev.kind {
                    matrix_sdk_common::deserialized_responses::TimelineEventKind::PlainText { event } |
                    matrix_sdk_common::deserialized_responses::TimelineEventKind::UnableToDecrypt { event, .. } =>
                        serde_json::from_str(event.json().get()).unwrap_or_default(),
                    matrix_sdk_common::deserialized_responses::TimelineEventKind::Decrypted(d) =>
                        serde_json::from_str(d.event.json().get()).unwrap_or_default(),
                };
                let body = raw.get("content").and_then(|c| c.get("body"))
                    .and_then(|b| b.as_str()).unwrap_or("").to_owned();
                let sender = raw.get("sender").and_then(|s| s.as_str()).unwrap_or("").to_owned();
                serde_json::to_string(&serde_json::json!({
                    "event_id": eid.as_str(),
                    "body": body,
                    "sender": sender,
                })).unwrap_or_default()
            }
            Err(_) => "{\"error\":\"not found\"}".to_owned(),
        }
    });
    CString::new(json).unwrap_or_default().into_raw()
}

/// REQ-CHAT-013: who has read up to [event_id], and when — the data source
/// for a "Message Info" sent/read breakdown. Matrix has no separate
/// server-ack "delivered" state distinct from the event simply being
/// accepted by the homeserver (that moment IS `origin_server_ts`, already
/// known client-side), so this only adds the piece Matrix actually models
/// beyond that: per-recipient public read receipts (`m.read`), loaded from
/// the local sync-populated store (no extra network round trip). Returns a
/// JSON array of `{"user_id":"@x:y","ts":<millis, 0 if unknown>}`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_receipts(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(_) => return to_c_string("[]") };
    let eid = match EventId::parse(ffi_core::cstr_arg!(bc, event_id)) { Ok(e) => e, Err(_) => return to_c_string("[]") };
    let json = bc.rt.block_on(async {
        match room.load_event_receipts(ruma::events::receipt::ReceiptType::Read, &ReceiptThread::Unthreaded, &eid).await {
            Ok(receipts) => {
                let arr: Vec<serde_json::Value> = receipts.into_iter().map(|(user_id, receipt)| {
                    serde_json::json!({
                        "user_id": user_id.to_string(),
                        "ts": receipt.ts.map(|t| u64::from(t.get())).unwrap_or(0),
                    })
                }).collect();
                serde_json::to_string(&arr).unwrap_or_else(|_| "[]".to_owned())
            }
            Err(_) => "[]".to_owned(),
        }
    });
    CString::new(json).unwrap_or_default().into_raw()
}

// ──────────────── threads, receipts per thread, space hierarchy ────────────────

/// purpose: The bundled thread summary of an event (`unsigned.m.relations.m.thread`,
///   Matrix client-server API "Threading"), as the JSON the core returns.
/// input: val - the raw event JSON.
/// output: `{"count": n, "latest_event": <event json>|null,
///   "current_user_participated": bool}`; `None` when the event carries no
///   summary (it is not a thread root, or the server bundles none).
/// sideEffects: none
pub(crate) fn thread_summary_json(val: &serde_json::Value) -> Option<serde_json::Value> {
    let t = val.pointer("/unsigned/m.relations/m.thread")?.as_object()?;
    let latest = t.get("latest_event").filter(|l| l.is_object()).map(|l| {
        let id = l.get("event_id").and_then(|v| v.as_str()).unwrap_or_default();
        let sender = l.get("sender").and_then(|v| v.as_str()).unwrap_or_default();
        raw_timeline_to_json(&l.to_string(), id, sender)
    });
    Some(serde_json::json!({
        "count": t.get("count").and_then(|v| v.as_u64()).unwrap_or(0),
        "latest_event": latest,
        "current_user_participated": t.get("current_user_participated").and_then(|v| v.as_bool()).unwrap_or(false),
    }))
}

/// purpose: The thread root an event belongs to (`content.m.relates_to` with
///   `rel_type` `m.thread`), `None` for an event outside any thread.
pub(crate) fn thread_root_id(val: &serde_json::Value) -> Option<String> {
    let rel = val.pointer("/content/m.relates_to")?;
    if rel.get("rel_type")?.as_str()? != "m.thread" { return None; }
    rel.get("event_id")?.as_str().map(str::to_owned)
}

/// purpose: One read receipt as JSON, with the thread it applies to
///   (`thread_id`: `"main"`, a thread root event id, or `null` for an
///   unthreaded receipt).
pub(crate) fn receipt_to_json(user_id: &str, receipt: &ruma::events::receipt::Receipt) -> serde_json::Value {
    serde_json::json!({
        "user_id": user_id,
        "ts": receipt.ts.map(|t| u64::from(t.get())).unwrap_or(0),
        "thread_id": receipt.thread.as_str(),
    })
}

/// purpose: The answer of `GET /_matrix/client/v1/rooms/{roomId}/relations/{eventId}/m.thread`
///   as the JSON the core returns: `{"events": [...], "next_batch": str|null,
///   "prev_batch": str|null}`, every event in the shape of
///   [`raw_timeline_to_json`].
pub(crate) fn relations_to_json(
    chunk: &[ruma::serde::Raw<ruma::events::AnyMessageLikeEvent>],
    next_batch: Option<&str>,
    prev_batch: Option<&str>,
) -> serde_json::Value {
    let events: Vec<serde_json::Value> = chunk.iter().map(|raw| {
        timeline_event_json(raw.json().get())
    }).collect();
    serde_json::json!({ "events": events, "next_batch": next_batch, "prev_batch": prev_batch })
}

/// purpose: Replace every `m.room.encrypted` event of a `/relations` page by
///   its decrypted form. The relations endpoint returns the events as the
///   server stores them (unlike `/messages` through `Room::messages`, which
///   decrypts), so in an encrypted room every thread reply arrives as
///   ciphertext and the thread screen would show nothing readable.
/// input: chunk - the page as the server sent it. decrypt - takes one raw
///   `m.room.encrypted` event JSON and returns the decrypted event JSON, or
///   `None` when it cannot be decrypted (no key yet): such an event stays as
///   the server sent it, so the client shows its own "waiting for key" text
///   instead of the event vanishing.
/// output: the page in the same order. The envelope's `event_id`, `sender`
///   and `origin_server_ts` are copied into a decrypted event that lacks them.
pub(crate) async fn decrypt_relations_chunk<F, Fut>(
    chunk: &[ruma::serde::Raw<ruma::events::AnyMessageLikeEvent>],
    decrypt: F,
) -> Vec<ruma::serde::Raw<ruma::events::AnyMessageLikeEvent>>
where
    F: Fn(String) -> Fut,
    Fut: std::future::Future<Output = Option<String>>,
{
    let mut out = Vec::with_capacity(chunk.len());
    for raw in chunk {
        let outer_str = raw.json().get().to_owned();
        let outer: serde_json::Value = serde_json::from_str(&outer_str).unwrap_or(serde_json::Value::Null);
        if outer.get("type").and_then(|t| t.as_str()) == Some("m.room.encrypted") {
            if let Some(plain) = decrypt(outer_str).await {
                if let Ok(mut inner) = serde_json::from_str::<serde_json::Value>(&plain) {
                    if let Some(obj) = inner.as_object_mut() {
                        for k in ["event_id", "sender", "origin_server_ts"] {
                            if !obj.contains_key(k) {
                                if let Some(v) = outer.get(k) { obj.insert(k.to_owned(), v.clone()); }
                            }
                        }
                    }
                    if let Ok(rv) = serde_json::value::RawValue::from_string(inner.to_string()) {
                        out.push(ruma::serde::Raw::from_json(rv));
                        continue;
                    }
                }
            }
        }
        out.push(raw.clone());
    }
    out
}

/// purpose: `was_encrypted` on a relations page: an event of the answer that
///   was sent as `m.room.encrypted` and no longer is, has been decrypted.
pub(crate) fn mark_relations_arrival(
    page: &mut serde_json::Value,
    sent: &[ruma::serde::Raw<ruma::events::AnyMessageLikeEvent>],
    read: &[ruma::serde::Raw<ruma::events::AnyMessageLikeEvent>],
) {
    let encrypted = |raw: &ruma::serde::Raw<ruma::events::AnyMessageLikeEvent>| {
        raw.get_field::<String>("type").ok().flatten().as_deref() == Some("m.room.encrypted")
    };
    let Some(events) = page.get_mut("events").and_then(|e| e.as_array_mut()) else { return };
    for ((event, sent), read) in events.iter_mut().zip(sent).zip(read) {
        crate::room_json::mark_arrival(event, encrypted(sent) && !encrypted(read));
    }
}

/// purpose: The thread replies of a thread root, from
///   `GET /_matrix/client/v1/rooms/{roomId}/relations/{eventId}/m.thread`
///   through the same matrix-sdk client as everything else. Blocks until the
///   server answers (bounded by `JOB_NETWORK_TIMEOUT`), so Dart calls it on a
///   background isolate. `from` is a pagination token, empty for the first page.
/// output: `relations_to_json`'s JSON, or `{"error": ...}`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_thread_relations(
    handle: *const BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
    from: *const c_char,
) -> *mut c_char {
    use ruma::api::client::relations::get_relating_events_with_rel_type as rel_api;
    let bc = handle_ref!(handle, err_json("null client handle"));
    let rid = match RoomId::parse(ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(_) => return err_json("invalid room_id") };
    let eid = match EventId::parse(ffi_core::cstr_arg!(bc, event_id)) { Ok(e) => e, Err(_) => return err_json("invalid event_id") };
    let from_str = if from.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, from).to_owned() };
    let client = match &bc.client { Some(c) => c.clone(), None => return err_json("not logged in") };
    let room = client.get_room(&rid);
    let result = bc.rt.block_on(async move {
        let mut req = rel_api::v1::Request::new(rid, eid, ruma::events::relation::RelationType::Thread);
        req.limit = UInt::new(50);
        if !from_str.is_empty() { req.from = Some(from_str); }
        match tokio::time::timeout(JOB_NETWORK_TIMEOUT, client.send(req)).await {
            Ok(Ok(resp)) => {
                // Decrypt through the same SDK call the story and timeline paths use.
                let decrypt = |s: String| {
                    let room = room.clone();
                    async move {
                        let room = room?;
                        let rv = serde_json::value::RawValue::from_string(s).ok()?;
                        let enc: ruma::serde::Raw<ruma::events::room::encrypted::OriginalSyncRoomEncryptedEvent> =
                            ruma::serde::Raw::from_json(rv);
                        let ev = room.decrypt_event(&enc, None).await.ok()?;
                        match ev.kind {
                            matrix_sdk_common::deserialized_responses::TimelineEventKind::Decrypted(d) =>
                                Some(d.event.json().get().to_owned()),
                            _ => None,
                        }
                    }
                };
                let chunk = decrypt_relations_chunk(&resp.chunk, decrypt).await;
                let mut page = relations_to_json(&chunk, resp.next_batch.as_deref(), resp.prev_batch.as_deref());
                mark_relations_arrival(&mut page, &resp.chunk, &chunk);
                Ok(page)
            }
            Ok(Err(e)) => Err(e.to_string()),
            Err(_) => Err("thread relations request timed out".to_owned()),
        }
    });
    match result {
        Ok(v) => to_c_string(&v.to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

/// purpose: Read receipts for one event within one thread, from the local
///   sync-populated store (no network). `thread_id` is `"main"` or a thread
///   root event id. Returns a JSON array of `receipt_to_json` objects. Data
///   only: nothing is sent.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_thread_receipts(
    handle: *const BareChatClient,
    room_id: *const c_char,
    thread_id: *const c_char,
    event_id: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(_) => return to_c_string("[]") };
    let eid = match EventId::parse(ffi_core::cstr_arg!(bc, event_id)) { Ok(e) => e, Err(_) => return to_c_string("[]") };
    let tid = ffi_core::cstr_arg!(bc, thread_id).to_owned();
    let thread = if tid == "main" {
        ReceiptThread::Main
    } else {
        match EventId::parse(&tid) { Ok(t) => ReceiptThread::Thread(t), Err(_) => return to_c_string("[]") }
    };
    let json = bc.rt.block_on(async {
        match room.load_event_receipts(ruma::events::receipt::ReceiptType::Read, &thread, &eid).await {
            Ok(receipts) => {
                let arr: Vec<serde_json::Value> = receipts.iter()
                    .map(|(u, r)| receipt_to_json(u.as_str(), r)).collect();
                serde_json::to_string(&arr).unwrap_or_else(|_| "[]".to_owned())
            }
            Err(_) => "[]".to_owned(),
        }
    });
    to_c_string(&json)
}

/// purpose: The answer of `GET /_matrix/client/v1/rooms/{roomId}/hierarchy`
///   as the JSON the core returns: `{"rooms": [...], "next_batch": str|null}`.
///   Each room: room_id, name, topic, canonical_alias, avatar_url (mxc),
///   room_type, num_joined_members, join_rule, world_readable,
///   guest_can_join, `children` (room ids of its `m.space.child` entries),
///   `via` (the server names on the parent's `m.space.child` event for this
///   room, `[]` when none; pass them to `barechat_join_room_via`) and
///   `joined` (the local user is in it, by `is_joined`). Optional fields the
///   server omits come out as null / false / 0, never missing.
pub(crate) fn hierarchy_to_json(
    rooms: &[ruma::api::client::space::SpaceHierarchyRoomsChunk],
    next_batch: Option<&str>,
    is_joined: impl Fn(&str) -> bool,
) -> serde_json::Value {
    // A child's `via` is on its PARENT's `m.space.child` event (state_key =
    // the child's id), i.e. in the parent's chunk, so collect them over all
    // chunks first. Several parents: the first listing wins.
    let mut via_of: std::collections::HashMap<String, Vec<String>> = std::collections::HashMap::new();
    for c in rooms {
        for e in &c.children_state {
            let Some(child) = e.get_field::<String>("state_key").ok().flatten() else { continue };
            let via: Vec<String> = e.get_field::<serde_json::Value>("content").ok().flatten()
                .and_then(|v| v.get("via").cloned())
                .and_then(|v| serde_json::from_value(v).ok())
                .unwrap_or_default();
            via_of.entry(child).or_insert(via);
        }
    }
    let out: Vec<serde_json::Value> = rooms.iter().map(|c| {
        // The summary serialises flat (join_rule is flattened in), so the wire
        // names are read back from its own JSON rather than re-derived.
        let s = serde_json::to_value(&c.summary).unwrap_or(serde_json::Value::Null);
        let str_of = |k: &str| s.get(k).and_then(|v| v.as_str()).map(str::to_owned);
        let children: Vec<String> = c.children_state.iter()
            .filter_map(|e| e.get_field::<String>("state_key").ok().flatten()).collect();
        let room_id = c.summary.room_id.to_string();
        serde_json::json!({
            "room_id": room_id,
            "name": str_of("name"),
            "topic": str_of("topic"),
            "canonical_alias": str_of("canonical_alias"),
            "avatar_url": str_of("avatar_url"),
            "room_type": str_of("room_type"),
            "num_joined_members": u64::from(c.summary.num_joined_members),
            "join_rule": str_of("join_rule").unwrap_or_else(|| "public".to_owned()),
            "world_readable": c.summary.world_readable,
            "guest_can_join": c.summary.guest_can_join,
            "children": children,
            "via": via_of.get(&room_id).cloned().unwrap_or_default(),
            "joined": is_joined(&room_id),
        })
    }).collect();
    serde_json::json!({ "rooms": out, "next_batch": next_batch })
}

/// purpose: The hierarchy of a space from
///   `GET /_matrix/client/v1/rooms/{roomId}/hierarchy` (the space itself first,
///   then its descendants, joined or not). `from` is the pagination token,
///   empty for the first page. Blocks on the server (bounded by
///   `JOB_NETWORK_TIMEOUT`): Dart calls it on a background isolate. Joining a
///   listed room is the ordinary `barechat_join_room`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_space_hierarchy(
    handle: *const BareChatClient,
    room_id: *const c_char,
    from: *const c_char,
) -> *mut c_char {
    use ruma::api::client::space::get_hierarchy;
    let bc = handle_ref!(handle, err_json("null client handle"));
    let rid = match RoomId::parse(ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(_) => return err_json("invalid room_id") };
    let from_str = if from.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, from).to_owned() };
    let client = match &bc.client { Some(c) => c.clone(), None => return err_json("not logged in") };
    let result = bc.rt.block_on(async move {
        let mut req = get_hierarchy::v1::Request::new(rid);
        req.limit = UInt::new(50);
        if !from_str.is_empty() { req.from = Some(from_str); }
        match tokio::time::timeout(JOB_NETWORK_TIMEOUT, client.send(req)).await {
            Ok(Ok(resp)) => {
                let joined = |id: &str| RoomId::parse(id).ok()
                    .and_then(|r| client.get_room(&r))
                    .map(|r| r.state() == matrix_sdk::RoomState::Joined)
                    .unwrap_or(false);
                Ok(hierarchy_to_json(&resp.rooms, resp.next_batch.as_deref(), joined))
            }
            Ok(Err(e)) => Err(e.to_string()),
            Err(_) => Err("space hierarchy request timed out".to_owned()),
        }
    });
    match result {
        Ok(v) => to_c_string(&v.to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

#[cfg(test)]
mod threads_and_hierarchy_tests {
    use super::*;
    use serde_json::json;

    fn raw_events(v: serde_json::Value) -> Vec<ruma::serde::Raw<ruma::events::AnyMessageLikeEvent>> {
        serde_json::from_value(v).unwrap()
    }

    fn hier(v: serde_json::Value) -> Vec<ruma::api::client::space::SpaceHierarchyRoomsChunk> {
        serde_json::from_value(v).unwrap()
    }

    #[test]
    fn relations_maps_thread_replies_and_pagination_tokens() {
        let chunk = raw_events(json!([
            {"type": "m.room.message", "event_id": "$r2", "sender": "@b:s", "origin_server_ts": 20,
             "room_id": "!r:s",
             "content": {"msgtype": "m.text", "body": "second",
                         "m.relates_to": {"rel_type": "m.thread", "event_id": "$root"}}},
            {"type": "m.room.message", "event_id": "$r1", "sender": "@a:s", "origin_server_ts": 10,
             "room_id": "!r:s",
             "content": {"msgtype": "m.text", "body": "first",
                         "m.relates_to": {"rel_type": "m.thread", "event_id": "$root"}}}
        ]));
        let out = relations_to_json(&chunk, Some("n1"), None);
        assert_eq!(out["next_batch"], json!("n1"));
        assert_eq!(out["prev_batch"], serde_json::Value::Null);
        let ev = out["events"].as_array().unwrap();
        assert_eq!(ev.len(), 2);
        assert_eq!(ev[0]["id"], json!("$r2"));
        assert_eq!(ev[0]["body"], json!("second"));
        assert_eq!(ev[0]["sender_id"], json!("@b:s"));
        assert_eq!(ev[0]["thread_root_id"], json!("$root"));
        assert_eq!(ev[1]["id"], json!("$r1"));
    }

    // covers: REQ-CHAT-058
    #[tokio::test]
    async fn relations_encrypted_replies_come_out_decrypted() {
        let rel = json!({"rel_type": "m.thread", "event_id": "$root"});
        let chunk = raw_events(json!([
            {"type": "m.room.encrypted", "event_id": "$e1", "sender": "@b:s", "origin_server_ts": 30,
             "room_id": "!r:s",
             "content": {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AAAA", "session_id": "S1",
                         "m.relates_to": rel.clone()}},
            {"type": "m.room.message", "event_id": "$p1", "sender": "@a:s", "origin_server_ts": 20,
             "room_id": "!r:s",
             "content": {"msgtype": "m.text", "body": "plain reply", "m.relates_to": rel.clone()}},
            {"type": "m.room.encrypted", "event_id": "$e2", "sender": "@c:s", "origin_server_ts": 10,
             "room_id": "!r:s",
             "content": {"algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "BBBB", "session_id": "S2",
                         "m.relates_to": rel.clone()}}
        ]));
        // The decryptor stands in for `Room::decrypt_event`: a key for session
        // S1 only. Its output has no event_id/sender, like the SDK's inner JSON
        // when the envelope fields are not repeated inside.
        let inner = json!({"type": "m.room.message", "room_id": "!r:s",
            "content": {"msgtype": "m.text", "body": "secret reply", "m.relates_to": rel}})
            .to_string();
        let decrypt = |raw: String| {
            let inner = inner.clone();
            async move { if raw.contains("\"S1\"") { Some(inner) } else { None } }
        };
        let page = decrypt_relations_chunk(&chunk, decrypt).await;
        let out = relations_to_json(&page, None, None);
        let ev = out["events"].as_array().unwrap();
        assert_eq!(ev.len(), 3);
        assert_eq!(ev[0]["body"], json!("secret reply"), "{}", ev[0]);
        assert_eq!(ev[0]["event_type"], json!("m.room.message"));
        assert_eq!(ev[0]["id"], json!("$e1"));
        assert_eq!(ev[0]["sender_id"], json!("@b:s"));
        assert_eq!(ev[0]["origin_server_ts"], json!(30));
        assert_eq!(ev[0]["thread_root_id"], json!("$root"));
        assert_eq!(ev[1]["body"], json!("plain reply"));
        // No key: the event stays in the page, still encrypted, in its place.
        assert_eq!(ev[2]["id"], json!("$e2"));
        assert_eq!(ev[2]["event_type"], json!("m.room.encrypted"));
        assert_eq!(ev[2]["body"], json!(""));
    }

    #[test]
    fn relations_empty_chunk_is_an_empty_list_with_null_tokens() {
        let out = relations_to_json(&[], None, None);
        assert_eq!(out["events"], json!([]));
        assert_eq!(out["next_batch"], serde_json::Value::Null);
    }

    #[test]
    fn relations_bundled_summary_with_count_and_latest_event_on_the_root() {
        let raw = json!({
            "type": "m.room.message", "event_id": "$root", "sender": "@a:s", "origin_server_ts": 5,
            "content": {"msgtype": "m.text", "body": "root"},
            "unsigned": {"m.relations": {"m.thread": {
                "count": 3,
                "current_user_participated": true,
                "latest_event": {"type": "m.room.message", "event_id": "$last", "sender": "@c:s",
                                 "origin_server_ts": 99,
                                 "content": {"msgtype": "m.text", "body": "latest reply",
                                             "m.relates_to": {"rel_type": "m.thread", "event_id": "$root"}}}
            }}}
        });
        let j = timeline_event_json(&raw.to_string());
        assert_eq!(j["thread_summary"]["count"], json!(3));
        assert_eq!(j["thread_summary"]["current_user_participated"], json!(true));
        assert_eq!(j["thread_summary"]["latest_event"]["id"], json!("$last"));
        assert_eq!(j["thread_summary"]["latest_event"]["body"], json!("latest reply"));
        assert_eq!(j["thread_summary"]["latest_event"]["sender_id"], json!("@c:s"));
        // The root itself is not a thread reply.
        assert!(j.get("thread_root_id").is_none());
    }

    #[test]
    fn relations_bundled_summary_with_missing_optional_fields() {
        let raw = json!({"type": "m.room.message", "event_id": "$root", "sender": "@a:s",
            "content": {"body": "x"},
            "unsigned": {"m.relations": {"m.thread": {"count": 1}}}});
        let j = timeline_event_json(&raw.to_string());
        assert_eq!(j["thread_summary"]["count"], json!(1));
        assert_eq!(j["thread_summary"]["latest_event"], serde_json::Value::Null);
        assert_eq!(j["thread_summary"]["current_user_participated"], json!(false));
    }

    #[test]
    fn relations_event_without_summary_has_no_thread_keys() {
        let raw = json!({"type": "m.room.message", "event_id": "$e", "sender": "@a:s",
            "content": {"body": "x"}, "unsigned": {"m.relations": {"m.annotation": {"chunk": []}}}});
        let j = timeline_event_json(&raw.to_string());
        assert!(j.get("thread_summary").is_none());
        assert!(j.get("thread_root_id").is_none());
    }

    #[test]
    fn relations_receipt_with_thread_id_keeps_the_thread() {
        let r: ruma::events::receipt::Receipt =
            serde_json::from_value(json!({"ts": 1700, "thread_id": "$root"})).unwrap();
        let j = receipt_to_json("@a:s", &r);
        assert_eq!(j, json!({"user_id": "@a:s", "ts": 1700, "thread_id": "$root"}));
        let main: ruma::events::receipt::Receipt =
            serde_json::from_value(json!({"ts": 5, "thread_id": "main"})).unwrap();
        assert_eq!(receipt_to_json("@a:s", &main)["thread_id"], json!("main"));
        let plain: ruma::events::receipt::Receipt = serde_json::from_value(json!({"ts": 5})).unwrap();
        assert_eq!(receipt_to_json("@a:s", &plain)["thread_id"], serde_json::Value::Null);
    }

    #[test]
    fn hierarchy_lists_unjoined_child_with_all_summary_fields() {
        let rooms = hier(json!([
            {"room_id": "!space:s", "num_joined_members": 4, "world_readable": false,
             "guest_can_join": false, "join_rule": "public", "room_type": "m.space",
             "name": "Space", "children_state": [
                {"type": "m.space.child", "state_key": "!in:s", "sender": "@a:s",
                 "origin_server_ts": 1, "content": {"via": ["s"]}},
                {"type": "m.space.child", "state_key": "!out:s", "sender": "@a:s",
                 "origin_server_ts": 1, "content": {"via": ["s"]}}]},
            {"room_id": "!in:s", "num_joined_members": 2, "world_readable": false,
             "guest_can_join": false, "join_rule": "invite", "name": "In", "children_state": []},
            {"room_id": "!out:s", "num_joined_members": 17, "world_readable": true,
             "guest_can_join": true, "join_rule": "knock", "name": "Out", "topic": "about out",
             "avatar_url": "mxc://s/av", "canonical_alias": "#out:s", "children_state": []}
        ]));
        let out = hierarchy_to_json(&rooms, Some("tok"), |id| id == "!in:s" || id == "!space:s");
        assert_eq!(out["next_batch"], json!("tok"));
        let r = out["rooms"].as_array().unwrap();
        assert_eq!(r.len(), 3);
        assert_eq!(r[0]["room_type"], json!("m.space"));
        assert_eq!(r[0]["children"], json!(["!in:s", "!out:s"]));
        assert_eq!(r[1]["joined"], json!(true));
        let o = &r[2];
        assert_eq!(o["room_id"], json!("!out:s"));
        assert_eq!(o["joined"], json!(false));
        assert_eq!(o["name"], json!("Out"));
        assert_eq!(o["topic"], json!("about out"));
        assert_eq!(o["num_joined_members"], json!(17));
        assert_eq!(o["join_rule"], json!("knock"));
        assert_eq!(o["avatar_url"], json!("mxc://s/av"));
        assert_eq!(o["canonical_alias"], json!("#out:s"));
        assert_eq!(o["world_readable"], json!(true));
        assert_eq!(o["guest_can_join"], json!(true));
    }

    #[test]
    fn hierarchy_missing_optional_fields_come_out_null_not_missing() {
        let rooms = hier(json!([
            {"room_id": "!bare:s", "num_joined_members": 0, "world_readable": false,
             "guest_can_join": false, "children_state": []}
        ]));
        let out = hierarchy_to_json(&rooms, None, |_| false);
        let r = &out["rooms"][0];
        assert_eq!(out["next_batch"], serde_json::Value::Null);
        for k in ["name", "topic", "avatar_url", "room_type", "canonical_alias"] {
            assert_eq!(r[k], serde_json::Value::Null, "{k}");
        }
        assert_eq!(r["children"], json!([]));
        assert_eq!(r["num_joined_members"], json!(0));
        assert_eq!(r["join_rule"], json!("public"));
    }
}

/// One cached timeline event as the read-up-to picker sees it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct ReadPickEvent {
    pub(crate) id: String,
    pub(crate) sender: String,
    pub(crate) ts: u64,
    pub(crate) is_reaction: bool,
}

/// local-history: the newest own event another member has read. Pure.
/// `events` are the room's cached events in ANY order (they are ordered here
/// by `ts`, ties keeping their given order, so an oldest-first or newest-first
/// source gives the same answer); `own` is this account's user id;
/// `receipt_event_ids` are the events other members' read receipts point at.
/// A read receipt means everything up to its event is read, so the answer is
/// the newest own, non-reaction event that is at or before the newest receipt
/// event the cache knows. Receipts pointing outside the cached events cannot
/// be placed and are ignored. Returns `(event_id, ts)`.
pub(crate) fn pick_read_up_to(events: &[ReadPickEvent], own: &str, receipt_event_ids: &[String]) -> Option<(String, u64)> {
    let mut sorted: Vec<&ReadPickEvent> = events.iter().collect();
    sorted.sort_by_key(|e| e.ts); // stable
    let newest_receipt = sorted.iter().rposition(|e| receipt_event_ids.iter().any(|r| *r == e.id))?;
    sorted[..=newest_receipt]
        .iter()
        .rev()
        .find(|e| e.sender == own && !e.is_reaction)
        .map(|e| (e.id.clone(), e.ts))
}

/// local-history: `{"read_up_to_event_id", "read_up_to_ts"}` for a room (both
/// null when no own event is known read): the newest own event that any other
/// joined member's read receipt is at or after. Replaces the Dart loop that
/// called `barechat_get_receipts` for each of the 5 newest own events. Local
/// only: the receipt store (`load_user_receipt`) and the event cache, no
/// network. A separate call and not a `room_to_json_async` field because it
/// reads the room's whole event cache, which is too much per room on every
/// room-list build; the chat view asks once per opened room.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_read_up_to(
    handle: *mut BareChatClient,
    room_id: *const c_char,
) -> *mut c_char {
    let none = || to_c_string(r#"{"read_up_to_event_id":null,"read_up_to_ts":null}"#);
    // A read can start after the account switch released the handle.
    let bc = handle_mut!(handle, none());
    let client = match client_or_int(bc) { Ok(c) => c, Err(_) => return none() };
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(_) => return none() };
    let own = client.user_id().map(|u| u.to_string()).unwrap_or_default();
    let json = bc.rt.block_on(async {
        let mut receipt_ids: Vec<String> = Vec::new();
        for uid in room.joined_user_ids().await.unwrap_or_default() {
            if uid.as_str() == own { continue; }
            if let Ok(Some((eid, _))) = room
                .load_user_receipt(ruma::events::receipt::ReceiptType::Read, &ReceiptThread::Unthreaded, &uid)
                .await
            {
                receipt_ids.push(eid.to_string());
            }
        }
        if receipt_ids.is_empty() { return None; }
        let client = room.client();
        let ec = client.event_cache()?;
        let (cache, _handles) = ec.room(room.room_id()).await.ok()?;
        let cached = cache.events().await.ok()?;
        let events: Vec<ReadPickEvent> = cached.iter().filter_map(timeline_event_to_json).map(|j| ReadPickEvent {
            id: j["id"].as_str().unwrap_or_default().to_owned(),
            sender: j["sender_id"].as_str().unwrap_or_default().to_owned(),
            ts: j["origin_server_ts"].as_u64().unwrap_or(0),
            is_reaction: j["event_type"].as_str() == Some("m.reaction"),
        }).collect();
        pick_read_up_to(&events, &own, &receipt_ids)
    });
    match json {
        Some((id, ts)) => to_c_string(&serde_json::json!({"read_up_to_event_id": id, "read_up_to_ts": ts}).to_string()),
        None => none(),
    }
}

#[cfg(test)]
mod read_up_to_tests {
    // covers: REQ-CHAT-013
    use super::*;

    fn ev(id: &str, sender: &str, ts: u64) -> ReadPickEvent {
        ReadPickEvent { id: id.into(), sender: sender.into(), ts, is_reaction: false }
    }
    fn r(ids: &[&str]) -> Vec<String> { ids.iter().map(|s| s.to_string()).collect() }
    const ME: &str = "@me:x";
    const BOB: &str = "@bob:x";

    #[test] fn receipt_on_own_event_picks_it() {
        let evs = [ev("$1", ME, 1), ev("$2", ME, 2), ev("$3", ME, 3)];
        assert_eq!(pick_read_up_to(&evs, ME, &r(&["$2"])), Some(("$2".into(), 2)));
    }
    #[test] fn receipt_on_a_later_foreign_event_picks_newest_own_before_it() {
        let evs = [ev("$1", ME, 1), ev("$2", ME, 2), ev("$3", BOB, 3), ev("$4", ME, 4)];
        assert_eq!(pick_read_up_to(&evs, ME, &r(&["$3"])), Some(("$2".into(), 2)));
    }
    #[test] fn newest_of_several_receipts_wins() {
        let evs = [ev("$1", ME, 1), ev("$2", ME, 2), ev("$3", ME, 3)];
        assert_eq!(pick_read_up_to(&evs, ME, &r(&["$1", "$3"])), Some(("$3".into(), 3)));
    }
    #[test] fn no_receipt_or_unknown_receipt_event_is_none() {
        let evs = [ev("$1", ME, 1)];
        assert_eq!(pick_read_up_to(&evs, ME, &[]), None);
        assert_eq!(pick_read_up_to(&evs, ME, &r(&["$nope"])), None);
    }
    #[test] fn receipt_before_every_own_event_is_none() {
        let evs = [ev("$0", BOB, 1), ev("$1", ME, 2)];
        assert_eq!(pick_read_up_to(&evs, ME, &r(&["$0"])), None);
    }
    #[test] fn own_reactions_are_skipped() {
        let mut re = ev("$r", ME, 3);
        re.is_reaction = true;
        let evs = [ev("$1", ME, 1), re, ev("$b", BOB, 4)];
        assert_eq!(pick_read_up_to(&evs, ME, &r(&["$b"])), Some(("$1".into(), 1)));
    }
    #[test] fn input_order_does_not_matter() {
        let oldest_first = [ev("$1", ME, 1), ev("$2", BOB, 2), ev("$3", ME, 3)];
        let mut newest_first = oldest_first.to_vec();
        newest_first.reverse();
        assert_eq!(pick_read_up_to(&oldest_first, ME, &r(&["$2"])), pick_read_up_to(&newest_first, ME, &r(&["$2"])));
        assert_eq!(pick_read_up_to(&newest_first, ME, &r(&["$2"])), Some(("$1".into(), 1)));
    }
}
