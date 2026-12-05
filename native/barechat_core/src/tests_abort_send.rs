// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// Behaviour tests of `abort_pending_send` against a local mock homeserver and
// the real matrix-sdk send queue. The mock records every `PUT .../send/...`
// it receives, so "the server never got the message" is observed on the wire.
#[cfg(test)]
mod abort_pending_send_tests {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use std::ffi::{CStr, CString};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ROOM: &str = "!abortroom:localhost";

    type Puts = Arc<std::sync::Mutex<Vec<String>>>;

    fn sync_body() -> String {
        serde_json::json!({
            "next_batch": "s_abort_1",
            "rooms": {"join": {ROOM: {
                "timeline": {"events": [], "limited": false},
                "state": {"events": [{
                    "content": {"membership": "join"},
                    "event_id": "$member1:localhost",
                    "origin_server_ts": 1_700_000_000_000i64,
                    "sender": "@alice:localhost",
                    "state_key": "@alice:localhost",
                    "type": "m.room.member",
                }]},
            }}}
        })
        .to_string()
    }

    /// Minimal homeserver: `/sync` answers one joined room, `PUT .../send/...`
    /// is recorded (path) and confirmed, absent state/account data is 404,
    /// everything else an empty object.
    async fn serve(listener: TcpListener, puts: Puts) {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let puts = puts.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let mut pending = String::new();
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.find("\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    };
                    let headers = pending[..header_end].to_string();
                    let clen: usize = headers.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    }
                    pending.drain(..header_end + clen);
                    let mut it = headers.lines().next().unwrap_or("").split_whitespace();
                    let method = it.next().unwrap_or("").to_string();
                    let path = it.next().unwrap_or("").to_string();
                    let mut status = "200 OK";
                    let body = if path.starts_with("/_matrix/client/v3/sync") {
                        sync_body()
                    } else if method == "PUT" && path.contains("/send/") {
                        puts.lock().unwrap().push(path.clone());
                        "{\"event_id\":\"$confirmed:localhost\"}".to_string()
                    } else if (path.contains("/state/") || path.contains("/account_data/")) && method == "GET" {
                        status = "404 Not Found";
                        "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_string()
                    } else if path.contains("/keys/upload") {
                        "{\"one_time_key_counts\":{}}".to_string()
                    } else if path.contains("/keys/query") {
                        "{\"device_keys\":{}}".to_string()
                    } else if path.contains("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    } else {
                        "{}".to_string()
                    };
                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
                        body.len()
                    );
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    fn text_content(body: &str) -> ruma::serde::Raw<ruma::events::AnyMessageLikeEventContent> {
        ruma::serde::Raw::from_json_string(
            serde_json::json!({"msgtype": "m.text", "body": body}).to_string(),
        ).unwrap()
    }

    /// Real client (via `barechat_init`, saved session) that has synced the
    /// mock's room. Returns (handle address, store dir, server task, PUT log).
    async fn setup(tag: &str) -> (usize, String, tokio::task::JoinHandle<()>, Puts) {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let puts: Puts = Arc::new(std::sync::Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, puts.clone()));
        let store = std::env::temp_dir()
            .join(format!("bc_abort_{tag}_{}", std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: "ABORTDEVICE".into(),
            },
            tokens: SessionTokens { access_token: "tok_abort".to_owned(), refresh_token: None },
        };
        save_session(&store, &hs_url, &session, None);
        let s = store.clone();
        let addr = tokio::task::spawn_blocking(move || {
            let db = CString::new(s.as_str()).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(addr != 0, "barechat_init must succeed");
        tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            bc.rt.block_on(async {
                c.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))).await.expect("sync");
            });
        }).await.unwrap();
        (addr, store, server, puts)
    }

    async fn teardown(addr: usize, store: String, server: tokio::task::JoinHandle<()>) {
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    fn client_of(addr: usize) -> (Client, &'static Runtime) {
        let bc = unsafe { &mut *(addr as *mut BareChatClient) };
        let c = bc.client.clone().unwrap();
        // The handle outlives the test body (destroyed in teardown).
        (c, unsafe { &*(&bc.rt as *const Runtime) })
    }

    /// (a) A message held in the queue (queue disabled, so nothing is sent)
    /// is aborted: result Aborted, the echo is gone from the queue, and after
    /// the queue is re-enabled the server still never receives the PUT.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn queued_message_is_aborted_and_never_reaches_the_server() {
        init_logging();
        let (addr, store, server, puts) = setup("a").await;
        let outcome = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room_id = RoomId::parse(ROOM).unwrap();
                let room = c.get_room(&room_id).expect("room");
                let queue = room.send_queue();
                queue.set_enabled(false);
                let txn: ruma_common::OwnedTransactionId = "txn-abort-a".to_string().into();
                queue.send_raw_with_txn(text_content("to be aborted"), "m.room.message".into(), Some(txn))
                    .await.expect("queued");
                let (before, _) = queue.subscribe().await.unwrap();
                assert!(before.iter().any(|e| e.transaction_id.as_str() == "txn-abort-a"),
                    "precondition: the message is in the queue");

                let out = abort_pending_send(&c, &room_id, "txn-abort-a").await.expect("abort");

                let (after, _) = queue.subscribe().await.unwrap();
                let still_there = after.iter().any(|e| e.transaction_id.as_str() == "txn-abort-a");
                // Let the queue run: an aborted message must not go out now.
                queue.set_enabled(true);
                tokio::time::sleep(Duration::from_millis(1500)).await;
                (out, still_there)
            })
        }).await.unwrap();
        assert_eq!(outcome.0, AbortOutcome::Aborted);
        assert!(!outcome.1, "echo is still in the send queue after abort");
        let sent = puts.lock().unwrap().clone();
        assert!(sent.is_empty(), "server received PUT /send for an aborted message: {sent:?}");
        teardown(addr, store, server).await;
    }

    /// (b) A message that went out completely. The send queue drops the local
    /// echo of a confirmed message, so the lookup finds nothing: NotFound.
    /// (AlreadySent is only reachable in the race where the echo is listed
    /// but its request is gone before `abort` runs; it cannot be provoked
    /// deterministically, so it is not asserted here.)
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn fully_sent_message_is_not_found() {
        init_logging();
        let (addr, store, server, puts) = setup("b").await;
        let out = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room_id = RoomId::parse(ROOM).unwrap();
                let room = c.get_room(&room_id).expect("room");
                let queue = room.send_queue();
                queue.set_enabled(true);
                let txn: ruma_common::OwnedTransactionId = "txn-abort-b".to_string().into();
                queue.send_raw_with_txn(text_content("goes out"), "m.room.message".into(), Some(txn))
                    .await.expect("queued");
                // Wait until the server has it and the echo has left the queue.
                for _ in 0..100 {
                    let (echoes, _) = queue.subscribe().await.unwrap();
                    if !echoes.iter().any(|e| e.transaction_id.as_str() == "txn-abort-b") { break; }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                abort_pending_send(&c, &room_id, "txn-abort-b").await.expect("abort")
            })
        }).await.unwrap();
        let sent = puts.lock().unwrap().clone();
        assert_eq!(sent.len(), 1, "the message must have reached the server once: {sent:?}");
        assert!(sent[0].ends_with("/txn-abort-b"), "wrong txn on the wire: {sent:?}");
        assert_eq!(out, AbortOutcome::NotFound);
        teardown(addr, store, server).await;
    }

    /// (c) A transaction id the queue never had.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn unknown_txn_id_is_not_found() {
        init_logging();
        let (addr, store, server, puts) = setup("c").await;
        let out = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room_id = RoomId::parse(ROOM).unwrap();
                abort_pending_send(&c, &room_id, "no-such-txn").await.expect("abort")
            })
        }).await.unwrap();
        assert_eq!(out, AbortOutcome::NotFound);
        assert!(puts.lock().unwrap().is_empty());
        teardown(addr, store, server).await;
    }

    /// The FFI export: aborts a queued message and removes its sqlite outbox
    /// row, so the outbox flush that runs on the next sync tick does not
    /// enqueue it again. Without the row delete the flush re-sends it (the
    /// queue no longer holds the txn), which is what this asserts against.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn extern_abort_removes_outbox_row_so_flush_never_resends() {
        init_logging();
        let (addr, store, server, puts) = setup("d").await;
        let st = store.clone();
        let (answer, rows_after, answer_again) = tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            bc.rt.block_on(async {
                let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
                let queue = room.send_queue();
                queue.set_enabled(false);
                let txn: ruma_common::OwnedTransactionId = "txn-abort-d".to_string().into();
                queue.send_raw_with_txn(text_content("deleted while queued"), "m.room.message".into(), Some(txn))
                    .await.expect("queued");
                outbox_insert(&st, ROOM, r#"{"body":"deleted while queued","msgtype":"m.text"}"#, Some("txn-abort-d"))
                    .expect("outbox row");
            });
            assert_eq!(outbox_count(&st).unwrap(), 1, "precondition: the outbox row exists");
            let call = |t: &str| {
                let room_c = CString::new(ROOM).unwrap();
                let txn_c = CString::new(t).unwrap();
                let ptr = barechat_abort_pending_send(addr as *mut BareChatClient, room_c.as_ptr(), txn_c.as_ptr());
                unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
            };
            let answer = call("txn-abort-d");
            let rows_after = outbox_count(&st).unwrap();
            // The queue runs again and the sync tick's flush follows.
            bc.rt.block_on(async {
                let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
                room.send_queue().set_enabled(true);
                flush_outbox(bc, &c).await;
                tokio::time::sleep(Duration::from_millis(1500)).await;
            });
            (answer, rows_after, call("txn-abort-d"))
        }).await.unwrap();
        assert_eq!(answer, r#"{"outcome":"aborted"}"#);
        assert_eq!(rows_after, 0, "outbox row survived the abort");
        assert_eq!(answer_again, r#"{"outcome":"not_found"}"#);
        let sent = puts.lock().unwrap().clone();
        assert!(sent.is_empty(), "aborted message reached the server after the flush: {sent:?}");
        teardown(addr, store, server).await;
    }

    /// The outbox row records the event type and a replay sends it again: a
    /// sticker row (m.sticker) goes out as `PUT .../send/m.sticker/...`, a row
    /// with no recorded type (an ordinary message, or a row an older build
    /// wrote) as `m.room.message`.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn flush_replays_the_stored_event_type() {
        init_logging();
        let (addr, store, server, puts) = setup("t").await;
        let st = store.clone();
        tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            outbox_insert_typed(&st, ROOM, r#"{"body":"Sticker","url":"mxc://s/x"}"#, Some("txn-type-sticker"), None, "m.sticker")
                .expect("typed row");
            outbox_insert(&st, ROOM, r#"{"body":"plain","msgtype":"m.text"}"#, Some("txn-type-plain"))
                .expect("untyped row");
            // An older build's row: the table has no event_type column.
            let rows = outbox_list_typed_with_key(&st, None).unwrap();
            assert!(rows.iter().any(|r| r.1 == "txn-type-sticker" && r.3 == "m.sticker"));
            assert!(rows.iter().any(|r| r.1 == "txn-type-plain" && r.3 == "m.room.message"));
            bc.rt.block_on(async {
                flush_outbox(bc, &c).await;
                tokio::time::sleep(Duration::from_millis(1500)).await;
            });
        }).await.unwrap();
        let sent = puts.lock().unwrap().clone();
        assert_eq!(sent.iter().filter(|p| p.contains("/send/m.sticker/")).count(), 1, "sticker replay: {sent:?}");
        assert_eq!(sent.iter().filter(|p| p.contains("/send/m.room.message/")).count(), 1, "plain replay: {sent:?}");
        assert_eq!(outbox_count(&store).unwrap(), 0, "replayed rows are removed");
        teardown(addr, store, server).await;
    }

    /// The FFI entry `barechat_send_event_start`: the event goes to the server
    /// as its own type through the send queue, its content is not given a
    /// msgtype, and the outbox row is gone once it is confirmed.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn send_event_start_sends_the_given_event_type() {
        init_logging();
        let (addr, store, server, puts) = setup("e").await;
        let st = store.clone();
        let answer = tokio::task::spawn_blocking(move || {
            let h = addr as *mut BareChatClient;
            let room = CString::new(ROOM).unwrap();
            let et = CString::new("m.sticker").unwrap();
            let j = CString::new(r#"{"body":"Sticker","url":"mxc://s/x","info":{"mimetype":"image/png"}}"#).unwrap();
            let op = CString::new("send_event:test").unwrap();
            let tok = CString::new("").unwrap();
            assert_eq!(barechat_send_event_start(h, room.as_ptr(), et.as_ptr(), j.as_ptr(), op.as_ptr(), tok.as_ptr()), 0);
            for _ in 0..200 {
                let ptr = barechat_job_poll(h, op.as_ptr());
                let a = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
                if a != "{}" && !a.is_empty() { return a; }
                std::thread::sleep(Duration::from_millis(50));
            }
            "timeout".to_string()
        }).await.unwrap();
        assert!(answer.contains("event_id"), "answer: {answer}");
        let sent = puts.lock().unwrap().clone();
        assert_eq!(sent.len(), 1, "{sent:?}");
        assert!(sent[0].contains("/send/m.sticker/"), "sent as {}", sent[0]);
        assert_eq!(outbox_count(&st).unwrap(), 0);
        teardown(addr, store, server).await;
    }

    /// Content rules of a typed send: an ordinary message gets its msgtype and
    /// body defaults, any other event type is sent as given (a sticker must
    /// carry no msgtype) and must be a JSON object.
    #[test]
    fn typed_content_is_not_given_a_msgtype() {
        let sticker = normalize_event_content("m.sticker", r#"{"body":"Sticker","url":"mxc://s/x"}"#).unwrap();
        assert!(sticker.get("msgtype").is_none(), "{sticker}");
        let msg = normalize_event_content("m.room.message", r#"{"body":"x"}"#).unwrap();
        assert_eq!(msg["msgtype"], "m.text");
        assert!(normalize_event_content("m.sticker", "[1]").is_err());
        assert!(normalize_event_content("m.sticker", "nope").is_err());
    }

    /// A table an older build made (no event_type column) is migrated in
    /// place: its rows read as `m.room.message`, new typed rows work, and an
    /// encrypted row keeps its type.
    #[test]
    fn old_outbox_table_defaults_to_message_and_is_migrated() {
        let dir = std::env::temp_dir().join(format!("bc_outbox_old_{}", std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.to_str().unwrap();
        {
            let conn = rusqlite::Connection::open(dir.join("outbox.sqlite3")).unwrap();
            conn.execute_batch("CREATE TABLE outbox (room TEXT NOT NULL, txn_id TEXT NOT NULL PRIMARY KEY, content TEXT NOT NULL, created_at INTEGER NOT NULL);").unwrap();
            conn.execute("INSERT INTO outbox (room, txn_id, content, created_at) VALUES ('!r:s','old-1','{\"body\":\"old\"}',1)", []).unwrap();
        }
        let rows = outbox_list_typed_with_key(db, None).unwrap();
        assert_eq!(rows, vec![("!r:s".to_string(), "old-1".to_string(), "{\"body\":\"old\"}".to_string(), "m.room.message".to_string())]);
        let key = [7u8; 32];
        outbox_insert_typed(db, "!r:s", r#"{"body":"Sticker"}"#, Some("new-1"), Some(&key), "m.sticker").unwrap();
        let rows = outbox_list_typed_with_key(db, Some(&key)).unwrap();
        assert!(rows.iter().any(|r| r.1 == "new-1" && r.3 == "m.sticker" && r.2 == r#"{"body":"Sticker"}"#), "{rows:?}");
        assert!(rows.iter().any(|r| r.1 == "old-1" && r.3 == "m.room.message"), "{rows:?}");
        // The 3-field list (bc_console's) still works.
        assert_eq!(outbox_list_with_key(db, Some(&key)).unwrap().len(), 2);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
