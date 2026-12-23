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

    /// Run-time controls of the mock: while `hold` is set a `PUT /send` is
    /// recorded but its answer is withheld until `release` fires, then it is
    /// answered with `send_status`. Redaction PUTs are recorded in `redacts`.
    struct Ctl {
        hold: std::sync::atomic::AtomicBool,
        release: tokio::sync::Notify,
        send_status: std::sync::atomic::AtomicU16,
        redacts: std::sync::Mutex<Vec<String>>,
        /// `send_status == 1`: the server goes down on the next PUT. While
        /// `dead`, connections opened earlier are closed unanswered too.
        dead: std::sync::atomic::AtomicBool,
        kill: tokio::sync::Notify,
        down: tokio::sync::Notify,
    }
    fn ctl() -> Arc<Ctl> {
        Arc::new(Ctl {
            hold: std::sync::atomic::AtomicBool::new(false),
            release: tokio::sync::Notify::new(),
            send_status: std::sync::atomic::AtomicU16::new(200),
            redacts: std::sync::Mutex::new(Vec::new()),
            dead: std::sync::atomic::AtomicBool::new(false),
            kill: tokio::sync::Notify::new(),
            down: tokio::sync::Notify::new(),
        })
    }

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
    async fn serve(listener: TcpListener, puts: Puts, ctl: Arc<Ctl>) {
        loop {
            let accepted = tokio::select! {
                accepted = listener.accept() => accepted,
                () = ctl.kill.notified() => {
                    drop(listener);
                    ctl.down.notify_one();
                    return;
                }
            };
            let Ok((mut socket, _)) = accepted else { return };
            let puts = puts.clone();
            let ctl = ctl.clone();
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
                    if ctl.dead.load(std::sync::atomic::Ordering::SeqCst) {
                        return;
                    }
                    let mut it = headers.lines().next().unwrap_or("").split_whitespace();
                    let method = it.next().unwrap_or("").to_string();
                    let path = it.next().unwrap_or("").to_string();
                    let mut status = "200 OK";
                    let body = if path.starts_with("/_matrix/client/v3/sync") {
                        sync_body()
                    } else if method == "PUT" && path.contains("/send/") {
                        puts.lock().unwrap().push(path.clone());
                        if ctl.hold.load(std::sync::atomic::Ordering::SeqCst) {
                            ctl.release.notified().await;
                        }
                        let st = ctl.send_status.load(std::sync::atomic::Ordering::SeqCst);
                        if st == 0 {
                            // The request arrived; the answer never does.
                            return;
                        }
                        if st == 1 {
                            // The request arrived; the answer never does, and
                            // no retry can connect any more.
                            ctl.dead.store(true, std::sync::atomic::Ordering::SeqCst);
                            ctl.kill.notify_one();
                            ctl.down.notified().await;
                            return;
                        }
                        if st == 504 {
                            status = "504 Gateway Timeout";
                            "{}".to_string()
                        } else if st == 200 {
                            "{\"event_id\":\"$confirmed:localhost\"}".to_string()
                        } else {
                            status = "500 Internal Server Error";
                            "{\"errcode\":\"M_UNKNOWN\",\"error\":\"boom\"}".to_string()
                        }
                    } else if method == "PUT" && path.contains("/redact/") {
                        ctl.redacts.lock().unwrap().push(path.clone());
                        "{\"event_id\":\"$redaction:localhost\"}".to_string()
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
        let (a, b, c, d, _) = setup_ctl(tag).await;
        (a, b, c, d)
    }

    async fn setup_ctl(tag: &str) -> (usize, String, tokio::task::JoinHandle<()>, Puts, Arc<Ctl>) {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let puts: Puts = Arc::new(std::sync::Mutex::new(Vec::new()));
        let ctl = ctl();
        let server = tokio::spawn(serve(listener, puts.clone(), ctl.clone()));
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
        (addr, store, server, puts, ctl)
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

    /// Waits for a state; the bound only keeps a broken run from hanging.
    async fn within_hang_guard(mut f: impl FnMut() -> bool) -> bool {
        for _ in 0..1200 {
            if f() { return true; }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        f()
    }

    /// Sets up an in-flight send: the PUT /send has reached the mock and its
    /// answer is held. Returns once the mock has the request.
    async fn send_in_flight(c: &Client, db: &str, txn: &str, puts: &Puts, ctl: &Ctl) -> Room {
        ctl.hold.store(true, std::sync::atomic::Ordering::SeqCst);
        let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
        let queue = room.send_queue();
        queue.set_enabled(true);
        outbox_insert(db, ROOM, r#"{"body":"delete-me","msgtype":"m.text"}"#, Some(txn)).expect("outbox row");
        let t: ruma_common::OwnedTransactionId = txn.to_string().into();
        queue.send_raw_with_txn(text_content("delete-me"), "m.room.message".into(), Some(t)).await.expect("queued");
        assert!(within_hang_guard(|| !puts.lock().unwrap().is_empty()).await, "the PUT never reached the server");
        assert_eq!(puts.lock().unwrap().len(), 1, "precondition: the PUT is in flight");
        room
    }

    /// (e) The user deletes a message whose PUT /send is in flight and the
    /// server then confirms it: whatever outcome word the core reports must be
    /// true. `aborted` means the event gets redacted on the server, nothing is
    /// left in the pending list and the outbox row is gone.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn abort_of_in_flight_send_ends_redacted_and_not_pending() {
        init_logging();
        let (addr, store, server, puts, ctl) = setup_ctl("e").await;
        let st = store.clone();
        let ctl2 = ctl.clone();
        let (out, redacted, pending, rows) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room = send_in_flight(&c, &st, "txn-abort-e", &puts, &ctl2).await;
                let rid = RoomId::parse(ROOM).unwrap();
                let out = abort_pending_send_and_forget(&c, Some(&st), &rid, "txn-abort-e").await.expect("abort");
                ctl2.release.notify_waiters();
                ctl2.hold.store(false, std::sync::atomic::Ordering::SeqCst);
                let c2 = ctl2.clone();
                let redacted = within_hang_guard(|| !c2.redacts.lock().unwrap().is_empty()).await;
                let mut pending = Vec::new();
                for _ in 0..40 {
                    pending = crate::timeline::pending_sends_json(&c, &room).await.unwrap();
                    if pending.is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                (out, redacted, pending, outbox_count(&st).unwrap())
            })
        }).await.unwrap();
        let reds = ctl.redacts.lock().unwrap().clone();
        eprintln!("ABORT_E outcome={out:?} redacts={reds:?} pending={pending:?} rows={rows}");
        // The request was on the wire: the core must not claim a clean abort.
        assert_eq!(out, AbortOutcome::InFlight, "an in-flight send cannot be reported as aborted");
        assert_eq!(out.as_str(), "already_sent");
        assert!(redacted, "no redaction PUT reached the server after the send was confirmed");
        assert!(reds[0].contains("$confirmed"), "redaction targets the wrong event: {reds:?}");
        assert!(pending.is_empty(), "transaction still pending after abort+send: {pending:?}");
        assert_eq!(rows, 0, "outbox row survived");
        teardown(addr, store, server).await;
    }

    /// (f) Same, but the held PUT fails (500) after the abort: nothing was
    /// sent so nothing is redacted, and nothing stays pending.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn abort_of_in_flight_send_that_then_fails_leaves_nothing_pending() {
        init_logging();
        let (addr, store, server, puts, ctl) = setup_ctl("f").await;
        let st = store.clone();
        let ctl2 = ctl.clone();
        let (out, pending, rows) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room = send_in_flight(&c, &st, "txn-abort-f", &puts, &ctl2).await;
                let rid = RoomId::parse(ROOM).unwrap();
                let out = abort_pending_send_and_forget(&c, Some(&st), &rid, "txn-abort-f").await.expect("abort");
                ctl2.send_status.store(500, std::sync::atomic::Ordering::SeqCst);
                ctl2.release.notify_waiters();
                ctl2.hold.store(false, std::sync::atomic::Ordering::SeqCst);
                let mut pending = Vec::new();
                for _ in 0..60 {
                    pending = crate::timeline::pending_sends_json(&c, &room).await.unwrap();
                    if pending.is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                (out, pending, outbox_count(&st).unwrap())
            })
        }).await.unwrap();
        eprintln!("ABORT_F outcome={out:?} pending={pending:?} rows={rows} ");
        assert!(pending.is_empty(), "failed in-flight send still pending after abort: {pending:?}");
        assert_eq!(rows, 0, "outbox row survived");
        assert!(ctl.redacts.lock().unwrap().is_empty(), "redaction for an event that was never created");
        teardown(addr, store, server).await;
    }

    /// (g) The held PUT reaches the server but its answer is lost (the
    /// connection drops) after the abort. The server may have stored the
    /// event, so the core must not claim a clean abort it cannot back, and the
    /// echo must not stay listed as pending.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn abort_of_in_flight_send_whose_answer_is_lost_is_not_pending() {
        init_logging();
        let (addr, store, server, puts, ctl) = setup_ctl("g").await;
        let st = store.clone();
        let ctl2 = ctl.clone();
        let (out, pending, rows) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room = send_in_flight(&c, &st, "txn-abort-g", &puts, &ctl2).await;
                let rid = RoomId::parse(ROOM).unwrap();
                let out = abort_pending_send_and_forget(&c, Some(&st), &rid, "txn-abort-g").await.expect("abort");
                ctl2.send_status.store(0, std::sync::atomic::Ordering::SeqCst);
                ctl2.release.notify_waiters();
                ctl2.hold.store(false, std::sync::atomic::Ordering::SeqCst);
                let mut pending = Vec::new();
                for _ in 0..60 {
                    pending = crate::timeline::pending_sends_json(&c, &room).await.unwrap();
                    if pending.is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                (out, pending, outbox_count(&st).unwrap())
            })
        }).await.unwrap();
        eprintln!("ABORT_G outcome={out:?} pending={pending:?} rows={rows} redacts={:?}", ctl.redacts.lock().unwrap());
        assert!(pending.is_empty(), "in-flight send with a lost answer still pending after abort: {pending:?}");
        assert_eq!(rows, 0, "outbox row survived");
        teardown(addr, store, server).await;
    }

    /// (h) Right after the abort of an in-flight send, before the server has
    /// answered, the core must no longer list the transaction as a pending
    /// send: the user deleted it, a bubble built from this list would be a
    /// second copy of the message that was just taken back.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn aborted_in_flight_send_is_not_listed_as_pending_while_the_put_is_held() {
        init_logging();
        let (addr, store, server, puts, ctl) = setup_ctl("h").await;
        let st = store.clone();
        let ctl2 = ctl.clone();
        let (out, listed) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room = send_in_flight(&c, &st, "txn-abort-h", &puts, &ctl2).await;
                let rid = RoomId::parse(ROOM).unwrap();
                let out = abort_pending_send_and_forget(&c, Some(&st), &rid, "txn-abort-h").await.expect("abort");
                let listed = crate::timeline::pending_sends_json(&c, &room).await.unwrap();
                ctl2.release.notify_waiters();
                ctl2.hold.store(false, std::sync::atomic::Ordering::SeqCst);
                (out, listed)
            })
        }).await.unwrap();
        eprintln!("ABORT_H outcome={out:?} listed={listed:?}");
        assert!(listed.iter().all(|e| e["transaction_id"] != "txn-abort-h"),
            "aborted send still listed as pending while in flight: {listed:?}");
        teardown(addr, store, server).await;
    }

    /// (i) The user deletes a message whose PUT /send is in flight and every
    /// answer to it is lost (the server may hold the event): once the link is
    /// back the request is sent again under the same txn and redacted.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn deleted_in_flight_send_with_lost_answer_never_ends_stored_and_unredacted() {
        lost_answer_then_deleted("i", "txn-abort-i", false).await;
    }

    /// (i2) The same with the delete coming after the queue has already seen
    /// the lost answer and stopped.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn deleted_after_a_lost_answer_never_ends_stored_and_unredacted() {
        lost_answer_then_deleted("i2", "txn-abort-i2", true).await;
    }

    // purpose: drive one send whose answers are all lost, delete it, restore
    // the link. intent: wait on queue and server states, never on the clock.
    async fn lost_answer_then_deleted(tag: &str, txn: &'static str, delete_late: bool) {
        init_logging();
        let (addr, store, server, puts, ctl) = setup_ctl(tag).await;
        let st = store.clone();
        let ctl2 = ctl.clone();
        let (out, pending, rows, puts_n) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room = send_in_flight(&c, &st, txn, &puts, &ctl2).await;
                let rid = RoomId::parse(ROOM).unwrap();
                let early = if delete_late { None } else {
                    Some(abort_pending_send_and_forget(&c, Some(&st), &rid, txn).await.expect("abort"))
                };
                ctl2.send_status.store(0, std::sync::atomic::Ordering::SeqCst);
                ctl2.release.notify_waiters();
                ctl2.hold.store(false, std::sync::atomic::Ordering::SeqCst);
                // The queue has seen the lost answer: it stops the room. Enabled
                // any earlier it would stop again afterwards and nothing would
                // be sent after the link is back.
                assert!(within_hang_guard(|| !room.send_queue().is_enabled()).await, "the queue never saw the lost answer");
                let out = match early {
                    Some(out) => out,
                    None => abort_pending_send_and_forget(&c, Some(&st), &rid, txn).await.expect("abort"),
                };
                // The link is back.
                ctl2.send_status.store(200, std::sync::atomic::Ordering::SeqCst);
                room.send_queue().set_enabled(true);
                // Settled: the event is redacted and nothing is left to send
                // (the queue's requests and their dependents, the outbox, the
                // pending list).
                let settled = std::time::Instant::now() + Duration::from_secs(60);
                loop {
                    let store = c.state_store();
                    let queued = store.load_send_queue_requests(&rid).await.unwrap().len()
                        + store.load_dependent_queued_requests(&rid).await.unwrap().len();
                    let listed = crate::timeline::pending_sends_json(&c, &room).await.unwrap();
                    let redacted = !ctl2.redacts.lock().unwrap().is_empty();
                    if redacted && queued == 0 && listed.is_empty() && outbox_count(&st).unwrap() == 0 { break; }
                    assert!(std::time::Instant::now() < settled, "never settled: queued={queued} pending={listed:?} redacted={redacted}");
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                let pending = crate::timeline::pending_sends_json(&c, &room).await.unwrap();
                let n = puts.lock().unwrap().len();
                (out, pending, outbox_count(&st).unwrap(), n)
            })
        }).await.unwrap();
        let reds = ctl.redacts.lock().unwrap().clone();
        eprintln!("ABORT_{tag} outcome={out:?} puts={puts_n} redacts={reds:?} pending={pending:?} rows={rows}");
        assert!(!reds.is_empty(), "the message may be stored and was never redacted (puts={puts_n})");
        assert!(pending.is_empty(), "echo still pending: {pending:?}");
        assert_eq!(rows, 0, "outbox row survived");
        teardown(addr, store, server).await;
    }

    /// The app is unloaded and started again on the same store.
    async fn reopen(addr: usize, store: &str) -> usize {
        let s = store.to_owned();
        tokio::task::spawn_blocking(move || {
            barechat_destroy(addr as *mut BareChatClient);
            let db = CString::new(s).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap()
    }

    /// Right after a start the app's queue is not running yet: its first sync
    /// round wakes it. Held off here so that a deletion comes first.
    async fn after_start(c: &Client) -> Room {
        c.send_queue().set_enabled(false).await;
        c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room after start")
    }

    /// The same server, on the address the saved session points at.
    async fn serve_again(hs: std::net::SocketAddr, puts: Puts, ctl: Arc<Ctl>) -> tokio::task::JoinHandle<()> {
        let listener = TcpListener::bind(hs).await.expect("rebind");
        ctl.dead.store(false, std::sync::atomic::Ordering::SeqCst);
        tokio::spawn(serve(listener, puts, ctl))
    }

    /// What the app does with a message the queue took: no outbox row is left.
    async fn queue_text(c: &Client, txn: &str) -> Room {
        let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room after start");
        let t: ruma_common::OwnedTransactionId = txn.to_string().into();
        room.send_queue().send_raw_with_txn(text_content("delete-me"), "m.room.message".into(), Some(t))
            .await.expect("queued");
        room
    }

    async fn queued_len(c: &Client) -> usize {
        let rid = RoomId::parse(ROOM).unwrap();
        let store = c.state_store();
        store.load_send_queue_requests(&rid).await.unwrap().len()
            + store.load_dependent_queued_requests(&rid).await.unwrap().len()
    }

    #[derive(Clone, Copy, PartialEq)]
    enum Cut {
        /// The app is unloaded while the PUT is still unanswered.
        InFlight,
        /// The answer is lost; the message is deleted, then the app restarts.
        LostThenDelete,
        /// The answer is lost, the app restarts, then the message is deleted.
        LostThenRestart,
    }

    // purpose: a message the server may hold is deleted around an app restart.
    // intent: it must end redacted, never just forgotten. `lost` is how the
    // answer is lost: 0 closed socket, 1 closed socket and the server gone
    // for the retries, 504 a gateway that gave up.
    async fn deleted_around_a_restart(tag: &str, txn: &'static str, cut: Cut, lost: u16) {
        use std::sync::atomic::Ordering::SeqCst;
        init_logging();
        let (addr, store, server, puts, ctl) = setup_ctl(tag).await;
        let (c, rt) = client_of(addr);
        let hs: std::net::SocketAddr = c.homeserver().authority().parse().unwrap();
        let (p2, ctl2) = (puts.clone(), ctl.clone());
        tokio::task::spawn_blocking(move || {
            rt.block_on(async {
                ctl2.hold.store(true, SeqCst);
                let room = queue_text(&c, txn).await;
                assert!(within_hang_guard(|| !p2.lock().unwrap().is_empty()).await, "the PUT never reached the server");
                if cut == Cut::InFlight {
                    return;
                }
                ctl2.send_status.store(lost, SeqCst);
                ctl2.hold.store(false, SeqCst);
                ctl2.release.notify_waiters();
                assert!(within_hang_guard(|| !room.send_queue().is_enabled()).await, "the queue never saw the lost answer");
                if cut == Cut::LostThenDelete {
                    abort_pending_send(&c, room.room_id(), txn).await.expect("abort");
                }
            })
        }).await.unwrap();

        // Restart; the server is back (or answers again) afterwards.
        let addr = reopen(addr, &store).await;
        ctl.hold.store(false, SeqCst);
        ctl.send_status.store(200, SeqCst);
        ctl.release.notify_waiters();
        let server = if lost == 1 { serve_again(hs, puts.clone(), ctl.clone()).await } else { server };

        let (c, rt) = client_of(addr);
        let ctl2 = ctl.clone();
        tokio::task::spawn_blocking(move || {
            rt.block_on(async {
                let room = after_start(&c).await;
                if cut != Cut::LostThenDelete {
                    abort_pending_send(&c, room.room_id(), txn).await.expect("abort");
                }
                room.send_queue().set_enabled(true);
                let deadline = std::time::Instant::now() + Duration::from_secs(60);
                loop {
                    let queued = queued_len(&c).await;
                    let redacted = !ctl2.redacts.lock().unwrap().is_empty();
                    if redacted && queued == 0 { break; }
                    assert!(
                        std::time::Instant::now() < deadline,
                        "the stored message was forgotten: queued={queued} redacted={redacted}"
                    );
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
            })
        }).await.unwrap();
        teardown(addr, store, server).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn deleted_before_a_restart_is_still_redacted() {
        deleted_around_a_restart("r1", "txn-restart-1", Cut::LostThenDelete, 0).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn deleted_after_a_restart_is_redacted() {
        deleted_around_a_restart("r2", "txn-restart-2", Cut::LostThenRestart, 0).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn unloaded_mid_send_then_deleted_is_redacted() {
        deleted_around_a_restart("r3", "txn-restart-3", Cut::InFlight, 0).await;
    }

    /// The retries of the same send cannot connect: the last error says
    /// nothing about the first request, which the server took.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn lost_answer_followed_by_refused_retries_is_still_redacted() {
        deleted_around_a_restart("r4", "txn-restart-4", Cut::LostThenRestart, 1).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn gateway_timeout_counts_as_a_lost_answer() {
        deleted_around_a_restart("r5", "txn-restart-5", Cut::LostThenRestart, 504).await;
    }

    /// Control: a message that never reached the server (queue off, or every
    /// attempt refused at connect) is deleted after a restart without one PUT.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn never_sent_then_deleted_after_a_restart_sends_nothing() {
        init_logging();
        let (addr, store, server, puts, ctl) = setup_ctl("r6").await;
        let (c, _) = client_of(addr);
        let hs: std::net::SocketAddr = c.homeserver().authority().parse().unwrap();
        drop(c);
        server.abort();
        let _ = server.await;

        // Started with the server down: no pooled connection to it exists.
        let addr = reopen(addr, &store).await;
        let (c, rt) = client_of(addr);
        tokio::task::spawn_blocking(move || {
            rt.block_on(async {
                let room = after_start(&c).await;
                queue_text(&c, "txn-never-offline").await;
                // Attempted and refused at connect.
                room.send_queue().set_enabled(true);
                assert!(within_hang_guard(|| !room.send_queue().is_enabled()).await, "no attempt was made");
                // Queued on the now stopped queue: never attempted.
                queue_text(&c, "txn-never-off").await;
            })
        }).await.unwrap();

        let addr = reopen(addr, &store).await;
        let server = serve_again(hs, puts.clone(), ctl.clone()).await;
        let (c, rt) = client_of(addr);
        let p2 = puts.clone();
        tokio::task::spawn_blocking(move || {
            rt.block_on(async {
                let room = after_start(&c).await;
                for txn in ["txn-never-offline", "txn-never-off"] {
                    let out = abort_pending_send(&c, room.room_id(), txn).await.expect("abort");
                    assert_eq!(out, AbortOutcome::Aborted, "{txn}");
                }
                assert_eq!(queued_len(&c).await, 0, "a never sent message is still queued");
                // A later message shows the queue ran.
                queue_text(&c, "txn-after").await;
                room.send_queue().set_enabled(true);
                assert!(within_hang_guard(|| !p2.lock().unwrap().is_empty()).await, "the queue never ran");
            })
        }).await.unwrap();
        let sent = puts.lock().unwrap().clone();
        assert!(sent.len() == 1 && sent[0].ends_with("/txn-after"), "a deleted message was sent: {sent:?}");
        assert!(ctl.redacts.lock().unwrap().is_empty(), "nothing to redact");
        teardown(addr, store, server).await;
    }

    /// (j) The app's own path, FFI only: `barechat_send_message_start` sends a
    /// text, its PUT is held at the server, the user deletes it with
    /// `barechat_abort_pending_send` (the txn read from `barechat_get_pending_sends`),
    /// the server then answers. The room must end without the message: the
    /// event never stored, or stored AND redacted; the pending list is empty
    /// and the outbox row is gone. A confirmed answer to the send job is
    /// redacted by the caller like the chat does (`barechat_redact`), which
    /// must not leave a second, unredacted copy either.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn app_delete_of_a_text_whose_put_is_held_leaves_nothing_visible() {
        init_logging();
        let (addr, store, server, puts, ctl) = setup_ctl("j").await;
        let st = store.clone();
        let ctl2 = ctl.clone();
        let (outcome, job, pending_after, rows, puts_n) = tokio::task::spawn_blocking(move || {
            let h = addr as *mut BareChatClient;
            let room = CString::new(ROOM).unwrap();
            let call = |p: *mut std::os::raw::c_char| {
                let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
                barechat_free_string(p);
                s
            };
            ctl2.hold.store(true, std::sync::atomic::Ordering::SeqCst);
            let op = CString::new("send:j").unwrap();
            let j = CString::new(r#"{"msgtype":"m.text","body":"delete-me"}"#).unwrap();
            assert_eq!(barechat_send_message_start(h, room.as_ptr(), j.as_ptr(), op.as_ptr()), 0);
            for _ in 0..1200 {
                if !puts.lock().unwrap().is_empty() { break; }
                std::thread::sleep(Duration::from_millis(50));
            }
            assert_eq!(puts.lock().unwrap().len(), 1, "precondition: the PUT is in flight");
            let pend: serde_json::Value = serde_json::from_str(&call(barechat_get_pending_sends(h, room.as_ptr()))).unwrap();
            let txn = pend[0]["transaction_id"].as_str().expect("pending entry").to_string();
            let txn_c = CString::new(txn).unwrap();
            let outcome = call(barechat_abort_pending_send(h, room.as_ptr(), txn_c.as_ptr()));
            ctl2.release.notify_waiters();
            ctl2.hold.store(false, std::sync::atomic::Ordering::SeqCst);
            // The send job's own end.
            let mut job = String::new();
            for _ in 0..1200 {
                let a = call(barechat_job_poll(h, op.as_ptr()));
                if a != "{}" && !a.is_empty() { job = a; break; }
                std::thread::sleep(Duration::from_millis(50));
            }
            // The chat redacts the confirmed event when the job returned one.
            if let Some(eid) = serde_json::from_str::<serde_json::Value>(&job).ok().and_then(|v| v["event_id"].as_str().map(str::to_owned)) {
                let eid = CString::new(eid).unwrap();
                let none = CString::new("").unwrap();
                let rop = CString::new("redact:j").unwrap();
                barechat_redact_start(h, room.as_ptr(), eid.as_ptr(), none.as_ptr(), rop.as_ptr());
            }
            // the echo and the outbox row leave on their own tasks
            let mut pending_after = String::new();
            for _ in 0..1200 {
                pending_after = call(barechat_get_pending_sends(h, room.as_ptr()));
                let undone = !puts.lock().unwrap().is_empty() && ctl2.redacts.lock().unwrap().is_empty();
                if pending_after == "[]" && outbox_count(&st).unwrap() == 0 && !undone { break; }
                std::thread::sleep(Duration::from_millis(50));
            }
            (outcome, job, pending_after, outbox_count(&st).unwrap(), puts.lock().unwrap().len())
        }).await.unwrap();
        let reds = ctl.redacts.lock().unwrap().clone();
        eprintln!("ABORT_J outcome={outcome} job={job} puts={puts_n} redacts={reds:?} pending={pending_after} rows={rows}");
        assert!(puts_n == 0 || !reds.is_empty(), "stored and never redacted: puts={puts_n}");
        assert_eq!(pending_after, "[]", "an echo is still listed");
        assert_eq!(rows, 0, "outbox row survived");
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
        let seen = puts.clone();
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
                // A room queue sends in order: whatever the flush had enqueued
                // again would reach the server before this later message.
                let txn: ruma_common::OwnedTransactionId = "txn-after-flush".to_string().into();
                room.send_queue().send_raw_with_txn(text_content("sent after the flush"), "m.room.message".into(), Some(txn))
                    .await.expect("queued");
                assert!(within_hang_guard(|| seen.lock().unwrap().iter().any(|p| p.contains("txn-after-flush"))).await,
                    "the queue never sent the message queued after the flush");
            });
            (answer, rows_after, call("txn-abort-d"))
        }).await.unwrap();
        assert_eq!(answer, r#"{"outcome":"aborted"}"#);
        assert_eq!(rows_after, 0, "outbox row survived the abort");
        assert_eq!(answer_again, r#"{"outcome":"not_found"}"#);
        let sent = puts.lock().unwrap().clone();
        assert!(sent.iter().all(|p| p.contains("txn-after-flush")), "aborted message reached the server after the flush: {sent:?}");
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
        let seen = puts.clone();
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
                assert!(within_hang_guard(|| seen.lock().unwrap().len() >= 2 && outbox_count(&st).unwrap() == 0).await,
                    "the replayed rows were never sent");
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
            for _ in 0..1200 {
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
