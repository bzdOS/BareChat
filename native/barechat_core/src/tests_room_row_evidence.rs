// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// The room-list row of an encrypted group room right after a fresh sign-in:
/// the first sync carries a summary, encryption/create/member state and a
/// limited timeline of undecryptable `m.room.encrypted` events only. The row
/// must not project as empty (no time, no count, no event).
#[cfg(test)]
mod room_row_evidence_tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use std::time::Duration;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ROOM: &str = "!rowev:localhost";
    const TS_LAST: u64 = 1_700_000_900_000;

    async fn serve(listener: TcpListener, body: Arc<Mutex<String>>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let body = body.clone();
            tokio::spawn(async move {
                let mut pending: Vec<u8> = Vec::new();
                let mut buf = vec![0u8; 8192];
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    };
                    let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let clen: usize = head.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    }
                    pending.drain(..header_end + clen);
                    let path = head.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("");
                    let out = if path.contains("/sync") {
                        body.lock().unwrap().clone()
                    } else {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_owned()
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{}",
                        out.len(), out
                    );
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    fn state_ev(n: u32, ty: &str, key: &str, sender: &str, content: serde_json::Value) -> serde_json::Value {
        serde_json::json!({
            "type": ty, "state_key": key, "sender": sender,
            "event_id": format!("$s{n}"), "origin_server_ts": 1_700_000_000_000u64 + n as u64,
            "content": content,
        })
    }

    fn encrypted(n: u32, ts: u64) -> serde_json::Value {
        serde_json::json!({
            "type": "m.room.encrypted", "sender": "@bob:localhost",
            "event_id": format!("$e{n}"), "origin_server_ts": ts,
            "content": {
                "algorithm": "m.megolm.v1.aes-sha2", "sender_key": "kkkk",
                "session_id": "sess", "device_id": "DEV", "ciphertext": "AAAA",
            },
        })
    }

    fn base_state() -> Vec<serde_json::Value> {
        vec![
            state_ev(1, "m.room.create", "", "@bob:localhost", serde_json::json!({ "room_version": "10", "creator": "@bob:localhost" })),
            state_ev(2, "m.room.encryption", "", "@bob:localhost", serde_json::json!({ "algorithm": "m.megolm.v1.aes-sha2" })),
            state_ev(3, "m.room.member", "@alice:localhost", "@alice:localhost", serde_json::json!({ "membership": "join" })),
            state_ev(4, "m.room.member", "@bob:localhost", "@bob:localhost", serde_json::json!({ "membership": "join" })),
        ]
    }

    /// `summary`: joined count (None = the server omitted the summary).
    /// `timeline`: events. `notifs`: unread notification count.
    fn sync_body(summary: Option<u64>, timeline: Vec<serde_json::Value>, notifs: Option<u64>) -> String {
        let mut room = serde_json::json!({
            "state": { "events": base_state() },
            "timeline": { "events": timeline, "limited": true, "prev_batch": "p1" },
        });
        if let Some(j) = summary {
            room["summary"] = serde_json::json!({ "m.joined_member_count": j, "m.invited_member_count": 0 });
        }
        if let Some(n) = notifs {
            room["unread_notifications"] = serde_json::json!({ "notification_count": n, "highlight_count": 0 });
        }
        serde_json::json!({ "next_batch": "s1", "rooms": { "join": { ROOM: room } } }).to_string()
    }

    async fn row(label: &str, body: String) -> serde_json::Value {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve(listener, Arc::new(Mutex::new(body))));
        let dir = std::env::temp_dir().join(format!("bc_row_evidence_{label}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = Client::builder()
            .homeserver_url(&url)
            .sqlite_store(&dir, None)
            .handle_refresh_tokens()
            .build().await.unwrap();
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: format!("RE{label}").as_str().into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_re".into(), refresh_token: None },
        }).await.unwrap();
        if let Some(ec) = client.event_cache() { let _ = ec.subscribe_to_room_generic_updates(); }
        tokio::time::timeout(
            Duration::from_secs(60),
            client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))),
        ).await.expect("sync timed out").expect("sync failed");
        let room = client.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
        let st = AccountState::shared();
        let json = room_to_json_async(&st, &client, &room).await;
        eprintln!(
            "ROW[{label}] member_count={} time={} latest_event={} sdk_ts={:?} unread={} notif={}",
            json["member_count"], json["latest_event_time"], json["latest_event"],
            room.latest_event_timestamp(), json["unread_count"], json["notification_count"],
        );
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
        json
    }

    fn message(n: u32) -> serde_json::Value {
        serde_json::json!({
            "type": "m.room.message", "sender": "@bob:localhost",
            "event_id": format!("$m{n}"), "origin_server_ts": TS_LAST + n as u64,
            "content": { "msgtype": "m.text", "body": format!("hello {n}") },
        })
    }

    /// One sync answer of a server that sends no unread counts: new messages
    /// and the event alice's read receipt points at.
    fn read_up_to(batch: &str, timeline: Vec<serde_json::Value>, receipt: &str) -> String {
        let state: Vec<_> = base_state().into_iter().filter(|e| e["type"] != "m.room.encryption").collect();
        let content = serde_json::json!({ receipt: { "m.read": { "@alice:localhost": { "ts": TS_LAST } } } });
        let room = serde_json::json!({
            "state": { "events": state },
            "timeline": { "events": timeline, "limited": false },
            "ephemeral": { "events": [{ "type": "m.receipt", "content": content }] },
        });
        serde_json::json!({ "next_batch": batch, "rooms": { "join": { ROOM: room } } }).to_string()
    }

    /// One tick's row, as the sync loop finishes it, once the SDK's own count
    /// (computed behind the sync) has reached `counted`.
    async fn shown_after_sync(
        client: &Client, st: &Arc<AccountState>, store: &Mutex<UnreadStore>, counted: u64,
    ) -> u64 {
        client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))).await.expect("sync");
        let room = client.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
        tokio::time::timeout(Duration::from_secs(60), async {
            while room.num_unread_notifications() != counted {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        }).await.unwrap_or_else(|_| panic!("the SDK counts {}, not {counted}", room.num_unread_notifications()));
        let mut row = room_to_json_async(st, client, &room).await;
        finish_unread(store, ROOM, &mut row, &[], "@alice:localhost", true);
        row["merged_notification_count"].as_u64().expect("merged count")
    }

    /// Three new messages, then another device reads up to the second.
    #[tokio::test]
    async fn a_read_on_another_device_lowers_the_row_count() {
        let body = Arc::new(Mutex::new(read_up_to("s1", (0..4).map(message).collect(), "$m0")));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve(listener, body.clone()));
        let (client, dir) = client_before_sync("partread", &url).await;
        let st = AccountState::shared();
        let store = Mutex::new(UnreadStore::default());
        assert_eq!(shown_after_sync(&client, &st, &store, 3).await, 3);
        *body.lock().unwrap() = read_up_to("s2", vec![], "$m2");
        assert_eq!(shown_after_sync(&client, &st, &store, 1).await, 1, "read up to the second of three");
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The SDK counts behind the sync, so a tick's row can miss a read; the
    /// receipt watch publishes the row again. No tick builds the second row.
    #[tokio::test]
    async fn a_count_the_sdk_changes_is_published_again() {
        let body = Arc::new(Mutex::new(read_up_to("s1", (0..4).map(message).collect(), "$m0")));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve(listener, body.clone()));
        let (client, dir) = client_before_sync("republish", &url).await;
        let st = AccountState::shared();
        let store = Arc::new(Mutex::new(UnreadStore::default()));
        let slot = Arc::new(Mutex::new(SyncState::default()));
        let _watch = crate::unread::ReceiptRows::start(st.clone(), client.clone(), slot.clone(), store.clone());
        assert_eq!(shown_after_sync(&client, &st, &store, 3).await, 3);
        *body.lock().unwrap() = read_up_to("s2", vec![], "$m2");
        client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))).await.expect("sync");
        let published = || -> Option<u64> {
            let payload = slot.lock().unwrap().result.clone()?;
            let payload: serde_json::Value = serde_json::from_str(&payload).unwrap();
            payload["rooms"][0]["merged_notification_count"].as_u64()
        };
        tokio::time::timeout(Duration::from_secs(60), async {
            while published() != Some(1) {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        }).await.unwrap_or_else(|_| panic!("published {:?}, not 1", published()));
        let row: serde_json::Value = serde_json::from_str(slot.lock().unwrap().result.as_deref().unwrap()).unwrap();
        assert!(row["rooms"][0]["latest_event"].is_null(), "a count update says nothing about the preview");
        assert_eq!(row["rooms"][0]["latest_event_time"], 0);
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn encrypted_history_with_summary_is_not_an_empty_row() {
        let j = row("summary", sync_body(Some(3), vec![encrypted(1, TS_LAST - 5000), encrypted(2, TS_LAST)], None)).await;
        assert_eq!(j["member_count"], 3, "summary joined count");
        assert_eq!(j["latest_event_time"], TS_LAST, "time of the newest encrypted event");
        assert!(!j["latest_event"].is_null(), "an encrypted-event placeholder, not null");
    }

    /// Production entry only (`room_to_json_async`, which every chat-list row
    /// passes through): an encrypted-only room is not an empty row.
    #[tokio::test]
    async fn production_row_of_encrypted_only_room_has_time_and_members() {
        let j = row("prod", sync_body(None, vec![encrypted(1, TS_LAST)], None)).await;
        assert_ne!(j["latest_event_time"].as_u64().unwrap_or(0), 0, "row time must not be 0");
        assert!(j["member_count"].as_u64().unwrap_or(0) > 0, "row member count must not be 0");
    }

    #[tokio::test]
    async fn encrypted_history_without_summary_is_not_an_empty_row() {
        let j = row("nosummary", sync_body(None, vec![encrypted(1, TS_LAST - 5000), encrypted(2, TS_LAST)], None)).await;
        assert_eq!(j["member_count"], 2, "loaded joined members");
        assert_eq!(j["latest_event_time"], TS_LAST);
        assert!(!j["latest_event"].is_null());
    }

    fn body_with(state: Vec<serde_json::Value>, summary: serde_json::Value, timeline: Vec<serde_json::Value>, limited: bool) -> String {
        let mut tl = serde_json::json!({ "events": timeline, "limited": limited });
        if limited { tl["prev_batch"] = serde_json::json!("p1"); }
        let room = serde_json::json!({ "state": { "events": state }, "summary": summary, "timeline": tl });
        serde_json::json!({ "next_batch": "s1", "rooms": { "join": { ROOM: room } } }).to_string()
    }

    fn lazy_state() -> Vec<serde_json::Value> {
        // Lazy-loaded members: only the own member event is present.
        let mut v = base_state();
        v.retain(|e| e["state_key"] != "@bob:localhost");
        v
    }

    fn summary3() -> serde_json::Value {
        serde_json::json!({ "m.joined_member_count": 3, "m.invited_member_count": 0, "m.heroes": ["@bob:localhost", "@carol:localhost"] })
    }

    #[tokio::test]
    async fn variant_lazy_members_encrypted_tail() {
        let j = row("v_lazy", body_with(lazy_state(), summary3(), vec![encrypted(1, TS_LAST)], true)).await;
        assert_eq!(j["member_count"], 3);
        assert_eq!(j["latest_event_time"], TS_LAST);
        assert!(!j["latest_event"].is_null());
    }

    #[tokio::test]
    async fn variant_state_only_timeline() {
        let st = state_ev(9, "m.room.member", "@carol:localhost", "@carol:localhost", serde_json::json!({ "membership": "join" }));
        let j = row("v_state", body_with(lazy_state(), summary3(), vec![st], true)).await;
        assert_eq!(j["member_count"], 3);
        assert_ne!(j["latest_event_time"].as_u64().unwrap_or(0), 0, "time of the newest event");
    }

    #[tokio::test]
    async fn variant_empty_limited_timeline_with_summary() {
        let j = row("v_empty", body_with(lazy_state(), summary3(), vec![], true)).await;
        assert_eq!(j["member_count"], 3);
    }

    #[tokio::test]
    async fn variant_summary_without_member_events() {
        let st: Vec<_> = base_state().into_iter().take(2).collect(); // create + encryption only
        let j = row("v_nomem", body_with(st, summary3(), vec![encrypted(1, TS_LAST)], true)).await;
        assert_eq!(j["member_count"], 3);
        assert_eq!(j["latest_event_time"], TS_LAST);
        assert!(!j["latest_event"].is_null());
    }

    fn nosummary() -> serde_json::Value { serde_json::json!({}) }

    fn state_no_members() -> Vec<serde_json::Value> {
        base_state().into_iter().take(2).collect()
    }

    /// Mock homeserver that also answers `/messages` and `/members` and records
    /// which of the two were asked.
    async fn serve_full(listener: TcpListener, sync: String, messages: String, members: String, hits: Arc<Mutex<Vec<String>>>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let (sync, messages, members, hits) = (sync.clone(), messages.clone(), members.clone(), hits.clone());
            tokio::spawn(async move {
                let mut pending: Vec<u8> = Vec::new();
                let mut buf = vec![0u8; 8192];
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                    };
                    let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let clen: usize = head.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                    }
                    pending.drain(..header_end + clen);
                    let path = head.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("").to_owned();
                    let out = if path.contains("/sync") { sync.clone() }
                        else if path.contains("/messages") { hits.lock().unwrap().push("messages".into()); messages.clone() }
                        else if path.contains("/members") { hits.lock().unwrap().push("members".into()); members.clone() }
                        else { "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_owned() };
                    // An empty `/messages` body is a server that refuses the page;
                    // "!500", "!429" and "!drop" are a failing, a busy and a lost one.
                    let (status, out) = match out.as_str() {
                        "!drop" => return,
                        "!500" => ("500 Internal Server Error", r#"{"errcode":"M_UNKNOWN","error":"down"}"#.to_owned()),
                        "!429" => ("429 Too Many Requests", r#"{"errcode":"M_LIMIT_EXCEEDED","error":"slow","retry_after_ms":90000}"#.to_owned()),
                        "" if path.contains("/messages") => ("403 Forbidden", r#"{"errcode":"M_FORBIDDEN","error":"refused"}"#.to_owned()),
                        _ => ("200 OK", out),
                    };
                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{}",
                        out.len(), out);
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    /// A signed-in client with the event cache on and the SDK's own request
    /// retries off, before its first sync.
    async fn client_before_sync(label: &str, url: &str) -> (Client, std::path::PathBuf) {
        let dir = std::env::temp_dir().join(format!("bc_row_{label}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = Client::builder().homeserver_url(url).sqlite_store(&dir, None).handle_refresh_tokens()
            .request_config(matrix_sdk::config::RequestConfig::new().disable_retry())
            .build().await.unwrap();
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: format!("TK{label}").as_str().into() },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_tk".into(), refresh_token: None },
        }).await.unwrap();
        let _ = client.event_cache().expect("event cache").subscribe_to_room_generic_updates();
        (client, dir)
    }

    /// `client_before_sync` of `serve_full` that has taken the first sync.
    async fn synced_client(label: &str, url: &str) -> (Client, std::path::PathBuf) {
        let (client, dir) = client_before_sync(label, url).await;
        client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))).await.expect("sync");
        (client, dir)
    }

    fn joined_row(membership: &str) -> [serde_json::Value; 1] {
        [serde_json::json!({ "id": ROOM, "membership": membership })]
    }

    /// One tick's hydration, run to its end. Whether it asked for the page.
    async fn hydrate_asks(acc: &Arc<AccountState>, client: &Client, hits: &Mutex<Vec<String>>) -> bool {
        let asked = || hits.lock().unwrap().iter().filter(|h| *h == "messages").count();
        let before = asked();
        crate::chat_list_hydrate::spawn_hydration(&tokio::runtime::Handle::current(), acc.clone(), client.clone());
        tokio::time::timeout(Duration::from_secs(60), async {
            while acc.hydrate_gate.is_running() {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        }).await.expect("hydration did not finish");
        asked() > before
    }

    /// Moves tokio's clock forward without waiting.
    async fn skip(secs: u64) {
        tokio::time::pause();
        tokio::time::advance(Duration::from_secs(secs)).await;
        tokio::time::resume();
    }

    /// The page read failed while the member list loaded: nothing is taken from
    /// the local cache (it holds the sync's tail, which may be behind).
    #[tokio::test]
    async fn unread_server_page_chooses_no_preview() {
        let hits = Arc::new(Mutex::new(Vec::new()));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let sync = body_with(state_no_members(), nosummary(), vec![encrypted(1, TS_LAST)], true);
        let server = tokio::spawn(serve_full(listener, sync, String::new(), members_body(), hits.clone()));
        let (client, dir) = synced_client("nopage", &url).await;
        // Precondition: the local cache does hold a previewable event.
        let room = client.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
        let (cache, _handles) = client.event_cache().unwrap().room(room.room_id()).await.unwrap();
        tokio::time::timeout(Duration::from_secs(60), async {
            while cache.events().await.unwrap().is_empty() {
                tokio::time::sleep(Duration::from_millis(20)).await;
            }
        }).await.expect("the sync's event did not reach the cache");

        let got = crate::chat_list_hydrate::backfill_room(&client, ROOM).await.expect("members were read");
        assert_eq!(got.page_failure, Some(crate::chat_list_hydrate::ReadFailure::Refused));
        assert!(got.preview.is_none(), "no preview without a server page");
        assert_eq!(got.time, 0);
        assert_eq!(got.members, 3);
        assert!(hits.lock().unwrap().iter().any(|h| h == "messages"), "the page was asked for");
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A refused room is not asked again on later ticks, however late; leaving
    /// and joining it again is what allows one more read.
    #[tokio::test]
    async fn refused_page_is_not_asked_again_until_membership_changes() {
        let hits = Arc::new(Mutex::new(Vec::new()));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let sync = body_with(state_no_members(), nosummary(), vec![], true);
        let server = tokio::spawn(serve_full(listener, sync, String::new(), members_body(), hits.clone()));
        let (client, dir) = synced_client("refused", &url).await;
        let acc = Arc::new(AccountState::default());
        acc.feed_chat_list(Some("@alice:localhost"), &joined_row("join"), false);
        assert!(hydrate_asks(&acc, &client, &hits).await, "the first tick asks");
        for secs in [0, 31, 24 * 3600] {
            skip(secs).await;
            assert!(!hydrate_asks(&acc, &client, &hits).await, "asked a refusing server again after {secs} s");
        }
        acc.feed_chat_list(Some("@alice:localhost"), &joined_row("leave"), false);
        assert!(!hydrate_asks(&acc, &client, &hits).await, "a left room is not asked for");
        acc.feed_chat_list(Some("@alice:localhost"), &joined_row("join"), false);
        assert!(hydrate_asks(&acc, &client, &hits).await, "joined again: asked once more");
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// A server that is failing, busy or unreachable is asked again, at most
    /// once per 30 s, with a growing pause and not before its `retry_after`.
    #[tokio::test]
    async fn failed_page_is_retried_with_a_growing_pause() {
        // (mock reply, pauses after the 1st and the 2nd failed read in seconds)
        for (label, reply, first, second) in [
            ("s500", "!500", 30, 60),
            ("s429", "!429", 90, 90),
            ("drop", "!drop", 30, 60),
        ] {
            let hits = Arc::new(Mutex::new(Vec::new()));
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let url = format!("http://{}", listener.local_addr().unwrap());
            let sync = body_with(state_no_members(), nosummary(), vec![], true);
            let members = if reply == "!drop" { reply.to_owned() } else { members_body() };
            let server = tokio::spawn(serve_full(listener, sync, reply.to_owned(), members, hits.clone()));
            let (client, dir) = synced_client(label, &url).await;
            let acc = Arc::new(AccountState::default());
            acc.feed_chat_list(Some("@alice:localhost"), &joined_row("join"), false);
            assert!(hydrate_asks(&acc, &client, &hits).await, "{label}: the first tick asks");
            for pause in [first, second] {
                assert!(!hydrate_asks(&acc, &client, &hits).await, "{label}: asked again on the next tick");
                skip(pause - 2).await;
                assert!(!hydrate_asks(&acc, &client, &hits).await, "{label}: asked before {pause} s passed");
                skip(3).await;
                assert!(hydrate_asks(&acc, &client, &hits).await, "{label}: not asked after {pause} s");
            }
            server.abort();
            let _ = std::fs::remove_dir_all(&dir);
        }
    }

    /// The production path of a fresh sign-in: the first sync tick as the sync
    /// loop builds it, the core's chat list model, then the hydration task.
    /// Returns the chat-list row before and after hydration and the server
    /// reads the hydration made.
    async fn tick_then_hydrate(label: &str, sync: String, messages: String, members: String) -> (serde_json::Value, serde_json::Value, Vec<String>) {
        let hits = Arc::new(Mutex::new(Vec::new()));
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve_full(listener, sync, messages, members, hits.clone()));
        let dir = std::env::temp_dir().join(format!("bc_row_tick_{label}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = Client::builder().homeserver_url(&url).sqlite_store(&dir, None).handle_refresh_tokens().build().await.unwrap();
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: format!("TK{label}").as_str().into() },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_tk".into(), refresh_token: None },
        }).await.unwrap();
        if let Some(ec) = client.event_cache() { let _ = ec.subscribe_to_room_generic_updates(); }
        let id = RoomId::parse(ROOM).unwrap();
        let st = AccountState::shared();
        let acc = Arc::new(AccountState::default());
        let before = member_count_snapshot(&client);
        let resp = tokio::time::timeout(Duration::from_secs(60),
            client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2)))).await.expect("timeout").expect("sync");
        let update = resp.rooms.joined.get(&id).expect("room in delta");
        let room = client.get_room(&id).expect("room");
        let mut j = joined_room_json_async(&st, &client, &room, update, before.get(&id).copied()).await;
        j["membership"] = serde_json::json!("join");
        let new_events: Vec<serde_json::Value> = update.timeline.events.iter().filter_map(timeline_event_to_json).collect();
        if let Some(last) = preview_event_from_delta(&new_events) {
            let ts = last.get("origin_server_ts").and_then(|t| t.as_u64()).unwrap_or(0);
            if ts >= j["latest_event_time"].as_u64().unwrap_or(0) {
                j["latest_event"] = preview_event_value(&last);
                j["latest_event_time"] = serde_json::json!(ts);
            }
        }
        acc.feed_chat_list(Some("@alice:localhost"), &[j], false);
        let row_of = |acc: &AccountState| -> serde_json::Value {
            let m = acc.chat_list.lock().unwrap();
            let out: serde_json::Value = serde_json::from_str(&crate::chat_list::chat_list_state_json(&m, "", 1_800_000_000_000)).unwrap();
            let secs = &out["state"]["sections"];
            ["active", "inactive", "favourites"].iter().find_map(|k| secs[*k].get(0).cloned()).expect("a row")
        };
        let first = row_of(&acc);
        crate::chat_list_hydrate::spawn_hydration(&tokio::runtime::Handle::current(), acc.clone(), client.clone());
        tokio::time::timeout(Duration::from_secs(30), async {
            loop {
                tokio::time::sleep(Duration::from_millis(100)).await;
                if !acc.hydrate_gate.is_running() { break; }
            }
        }).await.expect("hydration did not finish");
        let after = row_of(&acc);
        let seen = hits.lock().unwrap().clone();
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
        (first, after, seen)
    }

    fn messages_body(events: Vec<serde_json::Value>) -> String {
        serde_json::json!({ "start": "p1", "chunk": events }).to_string()
    }

    fn members_body() -> String {
        let mut chunk = vec![
            state_ev(11, "m.room.member", "@alice:localhost", "@alice:localhost", serde_json::json!({ "membership": "join" })),
            state_ev(12, "m.room.member", "@bob:localhost", "@bob:localhost", serde_json::json!({ "membership": "join" })),
            state_ev(13, "m.room.member", "@carol:localhost", "@carol:localhost", serde_json::json!({ "membership": "join" })),
        ];
        for e in chunk.iter_mut() { e["room_id"] = serde_json::json!(ROOM); }
        serde_json::json!({ "chunk": chunk }).to_string()
    }

    /// First sync of a fresh sign-in that carries NOTHING for an encrypted
    /// group room (no summary, no member events, a limited empty timeline):
    /// the row has no time, no members and no event until the core asks the
    /// server.
    #[tokio::test]
    async fn empty_first_sync_row_is_filled_from_the_server() {
        let sync = body_with(state_no_members(), nosummary(), vec![], true);
        let msgs = messages_body(vec![encrypted(2, TS_LAST), encrypted(1, TS_LAST - 5000)]);
        let (first, after, hits) = tick_then_hydrate("bf1", sync, msgs, members_body()).await;
        eprintln!("BF1 first={first}\nBF1 after={after}\nBF1 hits={hits:?}");
        assert_eq!(first["member_count"], 0, "precondition: the sync gave nothing");
        assert_eq!(after["member_count"], 3, "joined members from the server");
        assert_eq!(after["sort_time"], TS_LAST, "time of the newest event, undecryptable included");
        assert_eq!(after["preview"]["kind"], "undecryptable", "preview from the newest event");
    }

    /// A tail the preview rules cannot use (a reaction to an event that is not
    /// loaded) leaves the same empty row; the server read fills it too.
    #[tokio::test]
    async fn non_previewable_first_sync_tail_row_is_filled_from_the_server() {
        let rx = serde_json::json!({"type":"m.reaction","sender":"@bob:localhost","event_id":"$rx","origin_server_ts":TS_LAST + 1,
            "content":{"m.relates_to":{"rel_type":"m.annotation","event_id":"$zzz","key":"x"}}});
        let sync = body_with(state_no_members(), nosummary(), vec![rx], true);
        let msgs = messages_body(vec![encrypted(2, TS_LAST), encrypted(1, TS_LAST - 5000)]);
        let (first, after, _) = tick_then_hydrate("bf2", sync, msgs, members_body()).await;
        assert_eq!(first["member_count"], 0);
        assert_eq!(after["member_count"], 3);
        assert_eq!(after["preview"]["kind"], "undecryptable");
    }

    /// A room the sync already described fully costs no server read.
    #[tokio::test]
    async fn room_with_evidence_makes_no_server_read() {
        let sync = body_with(lazy_state(), summary3(), vec![encrypted(1, TS_LAST)], true);
        let (_, after, hits) = tick_then_hydrate("bf3", sync, messages_body(vec![]), members_body()).await;
        assert_eq!(after["member_count"], 3);
        assert!(hits.is_empty(), "no /messages or /members read for a room with evidence: {hits:?}");
    }

    #[tokio::test]
    async fn empty_timeline_with_notifications_is_not_an_empty_row() {
        let j = row("notifs", sync_body(Some(3), vec![], Some(4))).await;
        assert_eq!(j["member_count"], 3);
        assert_eq!(j["unread_count"], 4, "server notification count when the client counted none");
        assert_eq!(j["has_new_messages"], true);
        assert_eq!(j["latest_event_time"], 0, "no event evidence: no time is made up");
    }
}

#[cfg(test)]
mod row_rules_tests {
    use super::*;

    #[test]
    fn member_count_order_summary_then_loaded_then_heroes() {
        assert_eq!(row_member_counts(3, 0, 2, 0, 1, true), (3, 0));
        assert_eq!(row_member_counts(0, 0, 2, 1, 1, true), (2, 1));
        assert_eq!(row_member_counts(0, 0, 0, 0, 2, true), (3, 0));
        assert_eq!(row_member_counts(0, 0, 0, 0, 0, true), (0, 0));
        // a summary that lags the own join (1) loses to the two members stored
        assert_eq!(row_member_counts(1, 0, 2, 0, 1, true), (2, 0));
    }

    #[test]
    fn latest_from_cached_uses_any_event_kind() {
        let ev = serde_json::json!({"event_type": "m.room.encrypted", "id": "$e", "origin_server_ts": 77u64});
        assert_eq!(row_latest_from_cached(&[ev]).map(|(t, _)| t), Some(77));
        assert!(row_latest_from_cached(&[]).is_none());
    }
}
