// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── client view (read-only conformance output) ────────────────

/// purpose: Fold a flat list of RAW Matrix room events (the `room.messages`
///   chunk shape: `event_id`, `sender`, `origin_server_ts`, `type`, `content`,
///   `unsigned`) into what the chat screen presents: thread replies
///   (`rel_type m.thread`) leave the main list and go under
///   `threads[<root id>]`; `m.replace` edits are folded into their target (the
///   latest edit by `origin_server_ts` wins, only when sent by the target's own
///   sender, and the edit is never listed); `m.annotation` reactions become
///   `reactions:{key:count}` on the target; redacted events are listed as
///   `{event_id, sender, ts, redacted:true}`. Only `m.room.message`,
///   `m.sticker` and `m.room.encrypted` events are listed; state events and
///   anything else are not chat items. Items are ordered oldest first.
/// input: events: &[serde_json::Value] - raw events, any order.
/// output: {"main":[item...], "threads":{root_id:[item...]}}. Each item:
///   event_id, sender, sender_name (null here; see [`client_view_with_names`]),
///   ts, type, msgtype, is_notice, body, formatted_body, edited, in_reply_to,
///   mentions_user_ids, reactions, and for a thread root `thread`:
///   {count, last_ts, last_sender_name, last_body}.
/// sideEffects: none
pub fn client_view_from_events(events: &[serde_json::Value]) -> serde_json::Value {
    client_view_with_names(events, &std::collections::HashMap::new())
}

/// [`client_view_from_events`] plus a `user id -> room display name` map used
/// for `sender_name` / `last_sender_name` (a sender missing from the map gets null).
pub fn client_view_with_names(
    events: &[serde_json::Value],
    names: &std::collections::HashMap<String, String>,
) -> serde_json::Value {
    use serde_json::{json, Value};
    use std::collections::BTreeMap;
    let s = |e: &Value, p: &str| e.pointer(p).and_then(|v| v.as_str()).map(str::to_owned);
    let ts_of = |e: &Value| e.get("origin_server_ts").and_then(|v| v.as_u64()).unwrap_or(0);
    let is_redacted = |e: &Value| {
        e.pointer("/unsigned/redacted_because").is_some()
            || (e.get("type").and_then(|t| t.as_str()) == Some("m.room.message")
                && e.get("content").and_then(|c| c.as_object()).map_or(true, |o| o.is_empty()))
    };
    let rel = |e: &Value| (s(e, "/content/m.relates_to/rel_type"), s(e, "/content/m.relates_to/event_id"));

    let mut sorted: Vec<&Value> = events.iter().collect();
    sorted.sort_by_key(|e| ts_of(e)); // stable: equal ts keep input order

    // Pass 1: edits (latest wins) and reactions, keyed by target event id.
    let mut edits: BTreeMap<String, &Value> = BTreeMap::new();
    let mut reactions: BTreeMap<String, BTreeMap<String, u64>> = BTreeMap::new();
    let by_id: BTreeMap<String, &Value> = sorted
        .iter()
        .filter_map(|e| s(e, "/event_id").map(|id| (id, *e)))
        .collect();
    for e in &sorted {
        if is_redacted(e) { continue; }
        let ty = e.get("type").and_then(|t| t.as_str()).unwrap_or("");
        let (rt, target) = rel(e);
        let Some(target) = target else { continue };
        match (ty, rt.as_deref()) {
            ("m.reaction", Some("m.annotation")) => {
                if let Some(key) = s(e, "/content/m.relates_to/key") {
                    *reactions.entry(target).or_default().entry(key).or_insert(0) += 1;
                }
            }
            ("m.room.message", Some("m.replace")) => {
                let same_sender = by_id.get(&target).map_or(true, |t| t.get("sender") == e.get("sender"));
                if same_sender { edits.insert(target, e); } // sorted ascending: later overwrites
            }
            _ => {}
        }
    }

    let item = |e: &Value| -> Value {
        let id = s(e, "/event_id").unwrap_or_default();
        let sender = s(e, "/sender").unwrap_or_default();
        let name = names.get(&sender).map_or(Value::Null, |n| json!(n));
        if is_redacted(e) {
            return json!({"event_id": id, "sender": sender, "sender_name": name, "ts": ts_of(e), "redacted": true});
        }
        let edit = edits.get(&id);
        let (body, formatted) = match edit {
            Some(ed) => (s(ed, "/content/m.new_content/body"), s(ed, "/content/m.new_content/formatted_body")),
            None => (s(e, "/content/body"), s(e, "/content/formatted_body")),
        };
        let msgtype = s(e, "/content/msgtype");
        let mut it = json!({
            "event_id": id,
            "sender": sender,
            "sender_name": name,
            "ts": ts_of(e),
            "type": e.get("type").cloned().unwrap_or(Value::Null),
            "msgtype": msgtype,
            "is_notice": msgtype.as_deref() == Some("m.notice"),
            "body": body,
            "formatted_body": formatted,
            "edited": edit.is_some(),
            "in_reply_to": s(e, "/content/m.relates_to/m.in_reply_to/event_id"),
            "mentions_user_ids": e.pointer("/content/m.mentions/user_ids").cloned().unwrap_or_else(|| json!([])),
            "reactions": reactions.get(&id).cloned().unwrap_or_default(),
        });
        crate::console_media::add_media_fields(&mut it, e);
        it
    };

    // Pass 2: list items.
    let mut main: Vec<Value> = Vec::new();
    let mut threads: BTreeMap<String, Vec<Value>> = BTreeMap::new();
    for e in &sorted {
        let ty = e.get("type").and_then(|t| t.as_str()).unwrap_or("");
        if !matches!(ty, "m.room.message" | "m.sticker" | "m.room.encrypted") { continue; }
        let (rt, target) = rel(e);
        if rt.as_deref() == Some("m.replace") && !is_redacted(e) { continue; } // folded into target
        match (rt.as_deref(), target) {
            (Some("m.thread"), Some(root)) => threads.entry(root).or_default().push(item(e)),
            _ => main.push(item(e)),
        }
    }
    for m in main.iter_mut() {
        let id = m.get("event_id").and_then(|v| v.as_str()).unwrap_or("").to_owned();
        if let Some(rs) = threads.get(&id) {
            let last = rs.last().unwrap();
            m["thread"] = json!({
                "count": rs.len(),
                "last_ts": last.get("ts"),
                "last_sender_name": last.get("sender_name"),
                "last_body": last.get("body"),
            });
        }
    }
    json!({"main": main, "threads": threads})
}

pub(crate) fn raw_event_value(ev: &matrix_sdk_common::deserialized_responses::TimelineEvent) -> serde_json::Value {
    use matrix_sdk_common::deserialized_responses::TimelineEventKind as K;
    let raw = match &ev.kind {
        K::PlainText { event } | K::UnableToDecrypt { event, .. } => event.json().get().to_owned(),
        K::Decrypted(d) => d.event.json().get().to_owned(),
    };
    serde_json::from_str(&raw).unwrap_or(serde_json::Value::Null)
}

/// One `/messages` backward page of a room, raw events, OLDEST first.
/// READ-ONLY: a single GET; no receipt, no send queue, no join.
pub(crate) async fn console_fetch_raw(room: &Room, limit: u64) -> Result<Vec<serde_json::Value>, String> {
    let mut options = matrix_sdk::room::MessagesOptions::backward();
    options.limit = ruma::UInt::new(limit).unwrap_or(ruma::UInt::new(50).unwrap());
    let resp = room.messages(options).await.map_err(|e| e.to_string())?;
    let mut v: Vec<serde_json::Value> = resp.chunk.iter().map(raw_event_value).collect();
    v.reverse();
    Ok(v)
}

// START_CONSOLE_FETCH_ALL
// contract:
//   input: room - one joined room; cap - the most events to read.
//   output: the room's visible timeline events, oldest first, read backwards page by
//     page until the room's start or the cap. Together with console_view_json this is
//     how a caller sees the whole history of a hub room, not only the last sync.
// sideEffects: GET /messages only (read-only).
pub async fn console_fetch_all_raw(room: &Room, cap: usize) -> Result<Vec<serde_json::Value>, String> {
    let mut all: Vec<serde_json::Value> = Vec::new();
    let mut from: Option<String> = None;
    while all.len() < cap {
        let mut options = matrix_sdk::room::MessagesOptions::backward();
        options.limit = ruma::UInt::new(200).unwrap_or(ruma::UInt::MAX);
        options.from = from.clone();
        let resp = room.messages(options).await.map_err(|e| e.to_string())?;
        if resp.chunk.is_empty() {
            break;
        }
        all.extend(resp.chunk.iter().map(raw_event_value));
        match resp.end {
            Some(end) => from = Some(end),
            None => break,
        }
    }
    all.truncate(cap);
    all.reverse();
    Ok(all)
}
// END_CONSOLE_FETCH_ALL

pub(crate) async fn console_member_names(room: &Room, events: &[serde_json::Value]) -> std::collections::HashMap<String, String> {
    let mut names = std::collections::HashMap::new();
    for e in events {
        let Some(sender) = e.get("sender").and_then(|v| v.as_str()) else { continue };
        if names.contains_key(sender) { continue; }
        if let Ok(uid) = ruma::UserId::parse(sender) {
            if let Ok(Some(m)) = room.get_member_no_sync(&uid).await {
                if let Some(n) = m.display_name() { names.insert(sender.to_owned(), n.to_owned()); }
            }
        }
    }
    names
}

/// `bc-console view`: the chat screen's folded view of one room.
/// READ-ONLY (see bc_console `cmd_view`).
pub async fn console_view_json(client: &Client, room_id: &str, limit: u64) -> Result<serde_json::Value, String> {
    let rid = RoomId::parse(room_id).map_err(|e| e.to_string())?;
    let room = client.get_room(&rid).ok_or_else(|| format!("room not found locally: {room_id}"))?;
    let events = console_fetch_raw(&room, limit).await?;
    let names = console_member_names(&room, &events).await;
    let mut v = client_view_with_names(&events, &names);
    v["ok"] = serde_json::json!(true);
    v["op"] = serde_json::json!("view");
    v["room_id"] = serde_json::json!(room_id);
    Ok(v)
}

/// `bc-console rooms`: what the chat list shows for each joined room.
/// READ-ONLY: GET /messages and GET /state only.
///  - name/topic/avatar/alias/member count: `room_to_json`, the very function
///    the app's room list uses (name = m.room.name, canonical alias, SDK
///    computed display name, room id).
///  - is_space: `room.is_space()` OR the app's `im.barechat.space_room`
///    marker (`fetch_type_marker`), awaited here instead of the app's
///    background probe because this process is one-shot.
///  - unread: the app's own rule in the sync tick: the SDK's
///    notification/unread count when non-zero, else the fallback
///    `count_unread_from_events` over the room's events with the read marker
///    (`read_marker`) as cut-off. The app feeds it the sync delta; here the
///    delta is the last `events_limit` events of `/messages`.
///  - preview: `preview_event_from_delta` + `preview_event_value` over the same
///    events, restricted to message-like events (the app's chat list ignores
///    state events when drawing the preview).
pub async fn console_rooms_json(client: &Client, events_limit: u64) -> Result<serde_json::Value, String> {
    use serde_json::json;
    let self_id = client.user_id().map(|u| u.to_string()).unwrap_or_default();
    let mut children_of: std::collections::BTreeMap<String, Vec<String>> = Default::default();
    let mut parents_of: std::collections::BTreeMap<String, Vec<String>> = Default::default();
    let rooms = client.joined_rooms();
    // First pass, 8 rooms at a time: space marker + full /state. Results keep
    // the `joined_rooms()` order.
    let first: Vec<(bool, Result<Vec<serde_json::Value>, String>)> =
        crate::room_list::map_bounded(&rooms, crate::room_list::ROOM_LIST_CONCURRENCY, |room| async move {
            let sp = room.is_space() || fetch_type_marker(client, room, SPACE_ROOM_MARKER_TYPE).await;
            let req = ruma::api::client::state::get_state_events::v3::Request::new(room.room_id().to_owned());
            let st = client.send(req).await.map_err(|e| e.to_string()).map(|resp| {
                resp.room_state
                    .iter()
                    .filter_map(|raw| serde_json::from_str::<serde_json::Value>(raw.json().get()).ok())
                    .collect::<Vec<_>>()
            });
            (sp, st)
        })
        .await;
    let mut is_space_of: std::collections::BTreeMap<String, bool> = Default::default();
    let mut errors_of: std::collections::BTreeMap<String, Vec<String>> = Default::default();
    let mut state_failed = 0usize;
    for (room, (sp, st)) in rooms.iter().zip(first) {
        let id = room.room_id().to_string();
        is_space_of.insert(id.clone(), sp);
        let events = match st {
            Ok(e) => e,
            Err(e) => {
                state_failed += 1;
                errors_of.entry(id.clone()).or_default().push(format!("state: {e}"));
                continue;
            }
        };
        for v in &events {
            let non_empty = v.get("content").and_then(|c| c.as_object()).is_some_and(|o| !o.is_empty());
            let sk = v.get("state_key").and_then(|s| s.as_str()).unwrap_or("");
            if !non_empty || sk.is_empty() { continue; }
            match v.get("type").and_then(|t| t.as_str()) {
                Some("m.space.parent") => parents_of.entry(id.clone()).or_default().push(sk.to_owned()),
                Some("m.space.child") => children_of.entry(id.clone()).or_default().push(sk.to_owned()),
                _ => {}
            }
        }
    }
    if !rooms.is_empty() && state_failed == rooms.len() {
        let first_err = errors_of.values().next().and_then(|v| v.first()).cloned().unwrap_or_default();
        return Ok(json!({
            "ok": false, "op": "rooms", "rooms": [], "failed_rooms": state_failed,
            "error": format!("/state failed for all {} rooms ({first_err})", rooms.len()),
        }));
    }
    for (space, kids) in &children_of {
        for k in kids {
            let p = parents_of.entry(k.clone()).or_default();
            if !p.contains(space) { p.push(space.clone()); }
        }
    }
    // Second pass, 8 rooms at a time: /messages + member names.
    let second: Vec<(Result<Vec<serde_json::Value>, String>, std::collections::HashMap<String, String>)> =
        crate::room_list::map_bounded(&rooms, crate::room_list::ROOM_LIST_CONCURRENCY, |room| async move {
            match console_fetch_raw(room, events_limit).await {
                Ok(ev) => {
                    let names = console_member_names(room, &ev).await;
                    (Ok(ev), names)
                }
                Err(e) => (Err(e), Default::default()),
            }
        })
        .await;
    // One ignore read for the whole view, from the same single core source the app's
    // sync tick uses: a chat-list preview never shows a message the feed hides.
    let ignored = crate::social::console_ignored_ids(client).await;
    let mut out = Vec::new();
    for (room, (fetched, names)) in rooms.iter().zip(second) {
        let rid = room.room_id().to_string();
        let rj = room_to_json(room);
        let events = match fetched {
            Ok(e) => e,
            Err(e) => {
                errors_of.entry(rid.clone()).or_default().push(format!("messages: {e}"));
                Vec::new()
            }
        };
        let msgs: Vec<serde_json::Value> = events
            .iter()
            .filter(|e| matches!(e.get("type").and_then(|t| t.as_str()), Some("m.room.message" | "m.sticker" | "m.room.encrypted" | "m.reaction")))
            .map(|e| timeline_event_json(&e.to_string()))
            .collect();
        let notif = rj.get("notification_count").and_then(|v| v.as_u64()).unwrap_or(0);
        let unread_sdk = rj.get("unread_count").and_then(|v| v.as_u64()).unwrap_or(0);
        let unread = if server_counts_unknown(&room_unread_from_json(&rj)) {
            count_unread_from_events(&msgs, &self_id, rj.get("read_marker").and_then(|v| v.as_str()))
        } else {
            notif.max(unread_sdk)
        };
        let preview_candidates = crate::room_json::preview_events_of_room(
            crate::room_json::preview_events_without_ignored(&msgs, &ignored),
            room.encryption_state().is_encrypted(),
        );
        let preview = preview_event_from_delta(&preview_candidates).map(|e| {
            let p = preview_event_value(&e);
            let sender = p.get("sender_id").and_then(|v| v.as_str()).unwrap_or("");
            json!({
                "sender": sender,
                "sender_name": names.get(sender),
                "body": p.get("body"),
                "msgtype": p.get("message_type"),
                "ts": p.get("origin_server_ts"),
            })
        });
        let mut o = json!({
            "room_id": rid,
            "name": rj["name"],
            "topic": rj["topic"],
            "avatar_url": rj["avatar_url"],
            "canonical_alias": rj["canonical_alias"],
            "is_space": is_space_of.get(&rid).copied().unwrap_or(false),
            "space_parents": parents_of.get(&rid).cloned().unwrap_or_default(),
            "joined_members": rj["member_count"],
            "unread": unread,
            "preview": preview,
        });
        if let Some(k) = children_of.get(&rid) { o["space_children"] = json!(k); }
        if let Some(e) = errors_of.get(&rid) { o["errors"] = json!(e); }
        out.push(o);
    }
    let failed_rooms = errors_of.len();
    Ok(json!({"ok": true, "op": "rooms", "rooms": out, "failed_rooms": failed_rooms}))
}

// START_CONSOLE_CHAT_LIST_JSON
/// purpose: `bc_console chat-list`: the chat list the core model builds for
///   the signed-in account, in the exact JSON `barechat_chat_list_state`
///   returns. Read-only: the joined and invited rooms are read from the local
///   store (as `barechat_get_rooms` does after a first sync), fed as one
///   snapshot into a fresh model, then `chat_list_state_json` renders it.
/// input: a synced client, the ChatListConfig JSON ("" is the default).
/// output: the parsed `chat_list_state_json` value (`ok` true or false).
/// sideEffects: none.
// END_CONSOLE_CHAT_LIST_JSON
pub async fn console_chat_list_json(client: &Client, cfg_json: &str) -> Result<serde_json::Value, String> {
    let mut rows: Vec<serde_json::Value> = Vec::new();
    for room in client.joined_rooms().iter().chain(client.invited_rooms().iter()) {
        rows.push(room_to_json(room));
    }
    let mut model = crate::chat_list::ChatListModel::new(client.user_id().map(|u| u.to_string()));
    crate::chat_list::feed_rows(&mut model, &rows, true);
    let now_ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    serde_json::from_str(&crate::chat_list::chat_list_state_json(&model, cfg_json, now_ms))
        .map_err(|e| e.to_string())
}

#[cfg(test)]
mod client_view_tests {
    use super::{client_view_from_events, client_view_with_names};
    use serde_json::{json, Value};

    fn msg(id: &str, sender: &str, ts: u64, body: &str) -> Value {
        json!({"event_id": id, "sender": sender, "origin_server_ts": ts, "type": "m.room.message",
               "content": {"msgtype": "m.text", "body": body}})
    }
    fn with_rel(mut e: Value, rel: Value) -> Value { e["content"]["m.relates_to"] = rel; e }
    fn edit(id: &str, sender: &str, ts: u64, target: &str, new_body: &str) -> Value {
        let mut e = msg(id, sender, ts, &format!("* {new_body}"));
        e["content"]["m.new_content"] = json!({"msgtype": "m.text", "body": new_body});
        with_rel(e, json!({"rel_type": "m.replace", "event_id": target}))
    }
    fn ids(v: &Value) -> Vec<String> {
        v.as_array().unwrap().iter().map(|i| i["event_id"].as_str().unwrap().to_owned()).collect()
    }

    #[test]
    fn thread_reply_leaves_main_and_summarises_root() {
        let ev = vec![
            msg("$root", "@a:x", 1, "root"),
            with_rel(msg("$r1", "@b:x", 2, "one"), json!({"rel_type": "m.thread", "event_id": "$root"})),
            with_rel(msg("$r2", "@a:x", 3, "two"), json!({"rel_type": "m.thread", "event_id": "$root"})),
            msg("$plain", "@a:x", 4, "plain"),
        ];
        let names = [("@a:x".to_owned(), "Alice".to_owned())].into_iter().collect();
        let v = client_view_with_names(&ev, &names);
        assert_eq!(ids(&v["main"]), ["$root", "$plain"]);
        assert_eq!(ids(&v["threads"]["$root"]), ["$r1", "$r2"]);
        assert_eq!(v["main"][0]["thread"], json!({"count": 2, "last_ts": 3, "last_sender_name": "Alice", "last_body": "two"}));
        assert!(v["main"][1].get("thread").is_none());
    }

    #[test]
    fn latest_edit_wins_by_ts_and_edit_is_not_listed() {
        // Input order deliberately puts the newer edit first.
        let ev = vec![
            msg("$m", "@a:x", 1, "orig"),
            edit("$e2", "@a:x", 30, "$m", "third"),
            edit("$e1", "@a:x", 20, "$m", "second"),
        ];
        let v = client_view_from_events(&ev);
        assert_eq!(ids(&v["main"]), ["$m"]);
        assert_eq!(v["main"][0]["body"], "third");
        assert_eq!(v["main"][0]["edited"], true);
    }

    #[test]
    fn edit_by_other_sender_is_ignored() {
        let ev = vec![msg("$m", "@a:x", 1, "orig"), edit("$e", "@evil:x", 2, "$m", "hacked")];
        let v = client_view_from_events(&ev);
        assert_eq!(v["main"][0]["body"], "orig");
        assert_eq!(v["main"][0]["edited"], false);
    }

    #[test]
    fn reactions_are_counted_per_key_and_not_listed() {
        let react = |id: &str, ts: u64, key: &str| json!({"event_id": id, "sender": "@b:x", "origin_server_ts": ts,
            "type": "m.reaction", "content": {"m.relates_to": {"rel_type": "m.annotation", "event_id": "$m", "key": key}}});
        let ev = vec![msg("$m", "@a:x", 1, "hi"), react("$r1", 2, "👍"), react("$r2", 3, "👍"), react("$r3", 4, "❤")];
        let v = client_view_from_events(&ev);
        assert_eq!(ids(&v["main"]), ["$m"]);
        assert_eq!(v["main"][0]["reactions"], json!({"👍": 2, "❤": 1}));
    }

    #[test]
    fn notice_flag_and_reply_and_mentions() {
        let mut n = msg("$n", "@bot:x", 1, "deploy done");
        n["content"]["msgtype"] = json!("m.notice");
        let mut r = with_rel(msg("$r", "@a:x", 2, "re"), json!({"m.in_reply_to": {"event_id": "$n"}}));
        r["content"]["m.mentions"] = json!({"user_ids": ["@bot:x"]});
        let v = client_view_from_events(&[n, r]);
        assert_eq!(v["main"][0]["is_notice"], true);
        assert_eq!(v["main"][1]["is_notice"], false);
        assert_eq!(v["main"][1]["in_reply_to"], "$n");
        assert_eq!(v["main"][1]["mentions_user_ids"], json!(["@bot:x"]));
        assert_eq!(v["main"][0]["in_reply_to"], Value::Null);
    }

    #[test]
    fn redacted_event_is_shown_as_redacted_and_cannot_be_edited_into_life() {
        let mut gone = msg("$g", "@a:x", 1, "secret");
        gone["content"] = json!({});
        gone["unsigned"] = json!({"redacted_because": {"event_id": "$red"}});
        let v = client_view_from_events(&[gone, edit("$e", "@a:x", 2, "$g", "zombie")]);
        assert_eq!(ids(&v["main"]), ["$g"]);
        assert_eq!(v["main"][0]["redacted"], true);
        assert!(v["main"][0].get("body").is_none());
    }

    #[test]
    fn state_events_are_not_chat_items() {
        let st = json!({"event_id": "$s", "sender": "@a:x", "origin_server_ts": 1, "type": "m.room.member",
                        "state_key": "@a:x", "content": {"membership": "join"}});
        assert!(client_view_from_events(&[st])["main"].as_array().unwrap().is_empty());
    }
}
