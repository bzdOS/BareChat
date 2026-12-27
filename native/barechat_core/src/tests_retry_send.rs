// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// Behaviour tests of `retry_pending_send` and the wedge fields of
// `pending_sends_json` against a local mock homeserver and the real
// matrix-sdk send queue. The mock records every `PUT .../send/...` and every
// media upload, and its answers for both can be switched at run time.
#[cfg(test)]
mod retry_pending_send_tests {
    use super::*;
    use crate::outbox::retry_pending_send;
    use crate::timeline::pending_sends_json;
    use matrix_sdk::attachment::AttachmentConfig;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use std::ffi::{CStr, CString};
    use std::sync::atomic::{AtomicU16, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ROOM: &str = "!retryroom:localhost";

    #[derive(Default)]
    struct Mock {
        puts: std::sync::Mutex<Vec<String>>,
        uploads: std::sync::Mutex<usize>,
        send_status: AtomicU16,
        upload_status: AtomicU16,
        hold_send: std::sync::atomic::AtomicBool,
        hold_upload: std::sync::atomic::AtomicBool,
    }
    type State = Arc<Mock>;

    fn sync_body() -> String {
        serde_json::json!({
            "next_batch": "s_retry_1",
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

    fn status_line(code: u16) -> &'static str {
        match code {
            200 => "200 OK",
            403 => "403 Forbidden",
            404 => "404 Not Found",
            413 => "413 Payload Too Large",
            _ => "500 Internal Server Error",
        }
    }

    async fn serve(listener: TcpListener, st: State) {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let st = st.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let mut pending: Vec<u8> = Vec::new();
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    };
                    let headers = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let clen: usize = headers.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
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
                        st.puts.lock().unwrap().push(path.clone());
                        if st.hold_send.load(Ordering::SeqCst) { std::future::pending::<()>().await; }
                        let code = st.send_status.load(Ordering::SeqCst);
                        if code != 200 {
                            status = status_line(code);
                            if code == 404 {
                                "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_string()
                            } else {
                                "{\"errcode\":\"M_FORBIDDEN\",\"error\":\"nope\"}".to_string()
                            }
                        } else {
                            "{\"event_id\":\"$confirmed:localhost\"}".to_string()
                        }
                    } else if path.contains("/media/") && path.ends_with("/config") {
                        // The SDK reads the upload limit before it uploads; a
                        // config without it wedges the upload before any POST.
                        "{\"m.upload.size\":52428800}".to_string()
                    } else if method == "POST" && path.contains("/media/") && path.contains("/upload") {
                        *st.uploads.lock().unwrap() += 1;
                        if st.hold_upload.load(Ordering::SeqCst) { std::future::pending::<()>().await; }
                        let code = st.upload_status.load(Ordering::SeqCst);
                        if code != 200 {
                            status = status_line(code);
                            "{\"errcode\":\"M_TOO_LARGE\",\"error\":\"too big\"}".to_string()
                        } else {
                            format!("{{\"content_uri\":\"mxc://localhost/uploaded{}\"}}", *st.uploads.lock().unwrap())
                        }
                    } else if (path.contains("/state/") || path.contains("/account_data/")) && method == "GET" {
                        status = "404 Not Found";
                        "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_string()
                    } else if path.contains("/joined_rooms") {
                        serde_json::json!({"joined_rooms": [ROOM, "!later:localhost"]}).to_string()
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

    /// Every wait below ends on what it waits for; this bounds a hang only
    /// (60 s at the usual 100 ms step), so a loaded host does not fail a test.
    const HANG_GUARD_TRIES: usize = 600;

    async fn setup(tag: &str, send: u16, upload: u16) -> (usize, String, tokio::task::JoinHandle<()>, State) {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let st: State = Arc::new(Mock::default());
        st.send_status.store(send, Ordering::SeqCst);
        st.upload_status.store(upload, Ordering::SeqCst);
        let server = tokio::spawn(serve(listener, st.clone()));
        let store = std::env::temp_dir()
            .join(format!("bc_retry_{tag}_{}", std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: "RETRYDEVICE".into(),
            },
            tokens: SessionTokens { access_token: "tok_retry".to_owned(), refresh_token: None },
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
        (addr, store, server, st)
    }

    async fn teardown(addr: usize, store: String, server: tokio::task::JoinHandle<()>) {
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    fn client_of(addr: usize) -> (Client, &'static Runtime) {
        let bc = unsafe { &mut *(addr as *mut BareChatClient) };
        let c = bc.client.clone().unwrap();
        (c, unsafe { &*(&bc.rt as *const Runtime) })
    }

    /// Polls the pending list until the entry for `txn` satisfies `pred`.
    async fn wait_pending(
        c: &Client, room: &Room, txn: &str, pred: impl Fn(&serde_json::Value) -> bool,
    ) -> Option<serde_json::Value> {
        for _ in 0..HANG_GUARD_TRIES {
            let list = pending_sends_json(c, room).await.unwrap();
            if let Some(e) = list.iter().find(|e| e["transaction_id"] == txn) {
                if pred(e) { return Some(e.clone()); }
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        None
    }

    /// Media send via the real attachment path; returns the media event's txn.
    async fn queue_media(room: &Room) -> String {
        let queue = room.send_queue();
        let (_, mut updates) = queue.subscribe().await.unwrap();
        let _h = queue
            .send_attachment("pic.png", mime::IMAGE_PNG, vec![7u8; 2048], AttachmentConfig::new())
            .await.expect("queued attachment");
        loop {
            match updates.recv().await {
                Ok(RoomSendQueueUpdate::NewLocalEvent(echo)) => return echo.transaction_id.to_string(),
                Ok(_) => continue,
                Err(_) => panic!("no local echo"),
            }
        }
    }

    /// The app closed after the upload went and before its event was made a
    /// request: the room is left with a dependent request only. After the
    /// restart the resume of the queue sends it, with nothing sent by hand.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_send_left_as_a_dependent_request_goes_after_a_restart() {
        use matrix_sdk_base::store::SentRequestKey;
        init_logging();
        let (addr, store, server, st) = setup("dep", 200, 200).await;
        let dir = store.clone();
        tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
                room.send_queue().set_enabled(false);
                queue_media(&room).await;
                // What the queue writes when the upload has gone.
                let db = c.state_store();
                let requests = db.load_send_queue_requests(room.room_id()).await.unwrap();
                assert_eq!(requests.len(), 1, "the upload");
                let upload = requests[0].transaction_id.clone();
                let sent: SentRequestKey = serde_json::from_value(serde_json::json!({
                    "Media": {"file": {"url": "mxc://localhost/uploaded"}, "thumbnail": null}
                })).unwrap();
                db.mark_dependent_queued_requests_as_ready(room.room_id(), &upload, sent).await.unwrap();
                db.remove_send_queue_request(room.room_id(), &upload).await.unwrap();
                assert_eq!(db.load_dependent_queued_requests(room.room_id()).await.unwrap().len(), 1);
            });
            barechat_destroy(addr as *mut BareChatClient);
        }).await.unwrap();
        assert!(st.puts.lock().unwrap().is_empty());
        let addr = tokio::task::spawn_blocking(move || {
            let db = CString::new(dir.as_str()).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        let st2 = st.clone();
        let puts = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                crate::e2ee_guard::enable_send_queue(&AccountState::shared(), &c, false).await;
                for _ in 0..HANG_GUARD_TRIES {
                    if !st2.puts.lock().unwrap().is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
                let db = c.state_store();
                let left = (
                    db.load_send_queue_requests(room.room_id()).await.map(|r| r.len()),
                    db.load_dependent_queued_requests(room.room_id()).await.map(|r| r.len()),
                    room.send_queue().is_enabled(),
                );
                (st2.puts.lock().unwrap().len(), format!("requests, dependents, enabled: {left:?}"))
            })
        }).await.unwrap();
        assert_eq!(puts.0, 1, "the event of the uploaded file was not sent; {}", puts.1);
        teardown(addr, store, server).await;
    }

    /// The server is out of reach while the file uploads: the queue stops, and
    /// its next resume sends the file, with nothing retried by hand.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn an_upload_cut_by_the_network_goes_at_the_next_resume() {
        init_logging();
        let (addr, store, server, st) = setup("net", 200, 500).await;
        let st2 = st.clone();
        let (stopped, puts) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
                queue_media(&room).await;
                for _ in 0..HANG_GUARD_TRIES {
                    if !room.send_queue().is_enabled() { break; }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                let stopped = !room.send_queue().is_enabled();
                st2.upload_status.store(200, Ordering::SeqCst);
                crate::e2ee_guard::enable_send_queue(&AccountState::shared(), &c, false).await;
                for _ in 0..HANG_GUARD_TRIES {
                    if !st2.puts.lock().unwrap().is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                (stopped, st2.puts.lock().unwrap().len())
            })
        }).await.unwrap();
        assert!(stopped, "the queue never stopped on the failing upload");
        assert_eq!(puts, 1, "the file did not go after the resume");
        teardown(addr, store, server).await;
    }

    /// A send under a transaction id into a room the account is not in: once
    /// synced, the answer says it is refused for good, under that id.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_send_to_a_room_the_account_is_not_in_is_refused_for_good() {
        let (addr, store, server, st) = setup("notin", 200, 200).await;
        let st2 = st.clone();
        tokio::task::spawn_blocking(move || {
            let b = addr as *mut BareChatClient;
            let json = CString::new("{\"body\":\"x\"}").unwrap();
            let txn = CString::new("bc-gone").unwrap();
            let answer_for = |room: &str, op: &str| {
                let room = CString::new(room).unwrap();
                let op = CString::new(op).unwrap();
                assert_eq!(crate::timeline::barechat_send_message_txn_start(b, room.as_ptr(), json.as_ptr(), op.as_ptr(), txn.as_ptr()), 0);
                (0..HANG_GUARD_TRIES).find_map(|_| {
                    std::thread::sleep(Duration::from_millis(50));
                    let p = crate::barechat_job_poll(b, op.as_ptr());
                    let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
                    (s != "{}").then_some(s)
                }).expect("an answer")
            };
            // Listed by the server, not yet brought by sync: try later.
            let early = answer_for("!later:localhost", "send_message:1");
            assert!(early.contains("room not found") && !early.contains("failed\":true"), "{early}");
            let answer = answer_for("!elsewhere:localhost", "send_message:2");
            let v: serde_json::Value = serde_json::from_str(&answer).unwrap();
            assert_eq!((&v["failed"], &v["local_id"]), (&serde_json::json!(true), &serde_json::json!("bc-gone")), "{answer}");
            assert!(st2.puts.lock().unwrap().is_empty());
        }).await.unwrap();
        teardown(addr, store, server).await;
    }

    /// Where the client may be closed between pressing Send and the server's
    /// answer, as the store is left at that moment.
    #[derive(Clone, Copy, Debug, PartialEq)]
    enum Point {
        NotedOnly,
        UploadRequestOnly,
        Queued,
        Uploading,
        UploadMarkedRequestStays,
        SentUploadStays,
        UploadDone,
        RequestGoneDependentWaits,
        RequestGoneUnnoted,
        EventQueuedDependentStays,
        SendingEvent,
        KeptWhileQueued,
        KeptWhileSendingEvent,
    }

    const POINTS: [Point; 13] = [
        Point::NotedOnly, Point::UploadRequestOnly, Point::Queued, Point::Uploading,
        Point::UploadMarkedRequestStays, Point::SentUploadStays, Point::UploadDone, Point::RequestGoneDependentWaits,
        Point::RequestGoneUnnoted, Point::EventQueuedDependentStays, Point::SendingEvent,
        Point::KeptWhileQueued, Point::KeptWhileSendingEvent,
    ];

    fn source() -> crate::outbox::HeldMediaSource {
        crate::outbox::HeldMediaSource {
            room_id: ROOM.into(), fname: "pic.png".into(), mime: "image/png".into(),
            caption: String::new(), reply_event_id: String::new(), info_json: "{}".into(),
            thumb_mime: String::new(), data: vec![7u8; 2048], thumb: None,
        }
    }

    async fn until(mut done: impl FnMut() -> bool) -> bool {
        for _ in 0..HANG_GUARD_TRIES {
            if done() { return true; }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        false
    }

    /// Brings the store to `point` and closes the client there.
    async fn close_at(point: Point, addr: usize, st: State, txn: &'static str) {
        tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            let db = unsafe { &*(addr as *mut BareChatClient) }.db_path.clone().expect("db");
            rt.block_on(async {
                use matrix_sdk_base::store::SentRequestKey;
                let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
                let id: ruma_common::OwnedTransactionId = txn.to_string().into();
                let kept = matches!(point, Point::KeptWhileQueued | Point::KeptWhileSendingEvent);
                if point != Point::RequestGoneUnnoted {
                    crate::media_reconcile::mark(&db, None, txn, &source());
                }
                if point == Point::NotedOnly { return; }
                let queue = room.send_queue();
                let network = matches!(point, Point::Uploading | Point::SendingEvent | Point::KeptWhileSendingEvent);
                st.hold_upload.store(point == Point::Uploading, Ordering::SeqCst);
                st.hold_send.store(network, Ordering::SeqCst);
                if !network { queue.set_enabled(false); }
                queue.send_attachment("pic.png", mime::IMAGE_PNG, vec![7u8; 2048],
                    AttachmentConfig::new().txn_id(id.clone())).await.expect("queued");
                if network {
                    let reached = until(|| if point == Point::Uploading {
                        *st.uploads.lock().unwrap() > 0
                    } else {
                        !st.puts.lock().unwrap().is_empty()
                    }).await;
                    assert!(reached, "{point:?}: the server was not reached");
                } else if point != Point::Queued && point != Point::KeptWhileQueued {
                    let records = c.state_store();
                    let upload = records.load_send_queue_requests(room.room_id()).await.unwrap()[0]
                        .transaction_id.clone();
                    // What a store of an earlier version was left with: the message
                    // went, its upload stays and nothing waits for it.
                    if point == Point::SentUploadStays {
                        crate::media_reconcile::unmark(&db, txn);
                    }
                    if matches!(point, Point::UploadRequestOnly | Point::SentUploadStays) {
                        for d in records.load_dependent_queued_requests(room.room_id()).await.unwrap() {
                            records.remove_dependent_queued_request(room.room_id(), &d.own_transaction_id).await.unwrap();
                        }
                        if point == Point::SentUploadStays {
                            records.update_send_queue_request_status(room.room_id(), &upload,
                                Some(matrix_sdk::QueueWedgeError::MissingMediaContent)).await.unwrap();
                        }
                        return;
                    }
                    // Before the dependent is ready: the queue's own task must
                    // not get to make this request first. From here on it finds
                    // the id taken and leaves the dependent, which is the state.
                    if point == Point::EventQueuedDependentStays {
                        queue.send_raw_with_txn(text_content("pic.png"), "m.room.message".into(), Some(id.clone()))
                            .await.expect("event queued");
                    }
                    if !matches!(point, Point::RequestGoneDependentWaits | Point::RequestGoneUnnoted) {
                        let sent: SentRequestKey = serde_json::from_value(serde_json::json!({
                            "Media": {"file": {"url": "mxc://localhost/uploaded"}, "thumbnail": null}
                        })).unwrap();
                        records.mark_dependent_queued_requests_as_ready(room.room_id(), &upload, sent).await.unwrap();
                    }
                    if point != Point::UploadMarkedRequestStays {
                        records.remove_send_queue_request(room.room_id(), &upload).await.unwrap();
                    }
                    if point == Point::EventQueuedDependentStays {
                        let left = records.load_dependent_queued_requests(room.room_id()).await.unwrap();
                        assert_eq!(left.len(), 1, "{point:?}: the dependent is gone");
                        // Both halves are stored: still one send to the shell.
                        let listed = crate::timeline::pending_sends_json(&c, &room).await.unwrap();
                        assert_eq!(listed.len(), 1, "{point:?}: {listed:?}");
                    }
                }
                if kept {
                    crate::outbox::held_media_store_as(&db, None, &source(), txn).expect("kept");
                }
            });
            barechat_destroy(addr as *mut BareChatClient);
        }).await.unwrap();
    }

    fn listed(addr: usize, dir: &str) -> Vec<serde_json::Value> {
        let (c, rt) = client_of(addr);
        rt.block_on(async {
            let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
            // An unreadable outbox answers with an error, never with a shorter
            // list: ask again, as the window does.
            for _ in 0..HANG_GUARD_TRIES {
                if let Ok(entries) = crate::timeline::pending_sends_json_with_outbox(&c, &room, Some(dir), None).await {
                    return entries;
                }
                tokio::time::sleep(Duration::from_millis(100)).await;
            }
            panic!("the list could not be read")
        })
    }

    /// The transaction ids the server was asked to send.
    fn asked(st: &State) -> std::collections::BTreeSet<String> {
        st.puts.lock().unwrap().iter()
            .map(|p| p.split('?').next().unwrap().rsplit('/').next().unwrap().to_owned())
            .collect()
    }

    /// Whatever the moment the client was closed, the next opening either
    /// sends the file (under its one transaction id) or shows it unsent; it
    /// never stays "sending" with nothing to send it.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_client_closed_at_any_point_of_a_file_send_leaves_no_stuck_entry() {
        init_logging();
        const TXN: &str = "txn-point";
        let mut wrong = Vec::new();
        for point in POINTS {
            let (addr, store, server, st) = setup("points", 200, 200).await;
            close_at(point, addr, st.clone(), TXN).await;
            st.hold_send.store(false, Ordering::SeqCst);
            st.hold_upload.store(false, Ordering::SeqCst);
            let dir = store.clone();
            let st2 = st.clone();
            let (addr, verdict) = tokio::task::spawn_blocking(move || {
                let db = CString::new(dir.as_str()).unwrap();
                let addr = barechat_init(db.as_ptr(), std::ptr::null()) as usize;
                let before = st2.puts.lock().unwrap().len();
                assert_eq!(barechat_sync_start(addr as *mut BareChatClient, std::ptr::null()), 0);
                let gone = point == Point::SentUploadStays;
                let unsent = matches!(point, Point::NotedOnly | Point::UploadRequestOnly
                    | Point::RequestGoneDependentWaits | Point::RequestGoneUnnoted
                    | Point::KeptWhileQueued | Point::KeptWhileSendingEvent);
                let settled = (0..HANG_GUARD_TRIES).any(|_| {
                    std::thread::sleep(Duration::from_millis(100));
                    let now = listed(addr, &dir);
                    if gone { now.is_empty() }
                    else if unsent { now.iter().any(|e| e["wedged"] == true) }
                    else { st2.puts.lock().unwrap().len() > before && now.is_empty() }
                });
                std::thread::sleep(Duration::from_millis(500));
                let now = listed(addr, &dir);
                let mut said = String::new();
                if !settled { said = format!("not settled: asked={:?} listed={now:?}", asked(&st2)); }
                else if gone { if !asked(&st2).is_empty() { said = format!("sent again: {:?}", asked(&st2)); } }
                else if unsent {
                    let retry = point != Point::NotedOnly;
                    if now.len() != 1 || now[0]["transaction_id"] != TXN || now[0]["can_retry"] != retry {
                        said = format!("listed={now:?}");
                    } else if point != Point::KeptWhileSendingEvent && !asked(&st2).is_empty() {
                        said = format!("sent without being asked: {:?}", asked(&st2));
                    } else if retry {
                        let room = CString::new(ROOM).unwrap();
                        let txn = CString::new(TXN).unwrap();
                        let out = barechat_retry_pending_send(addr as *mut BareChatClient, room.as_ptr(), txn.as_ptr());
                        let out = unsafe { CStr::from_ptr(out) }.to_string_lossy().into_owned();
                        let went = (0..HANG_GUARD_TRIES).any(|_| {
                            std::thread::sleep(Duration::from_millis(100));
                            asked(&st2).contains(TXN) && listed(addr, &dir).is_empty()
                        });
                        // The one id: a server that had already taken the
                        // first try drops the second.
                        if !went || asked(&st2).len() != 1 {
                            let (c, rt) = client_of(addr);
                            let queue = rt.block_on(async {
                                let records = c.state_store();
                                let id = RoomId::parse(ROOM).unwrap();
                                format!("enabled={} requests={:?} dependents={:?}",
                                    c.get_room(&id).unwrap().send_queue().is_enabled(),
                                    records.load_send_queue_requests(&id).await.unwrap(),
                                    records.load_dependent_queued_requests(&id).await.unwrap())
                            });
                            said = format!("retry {out}: puts={:?} uploads={} listed={:?} {queue}", st2.puts.lock().unwrap(), *st2.uploads.lock().unwrap(), listed(addr, &dir));
                        }
                    }
                } else if asked(&st2) != [TXN.to_owned()].into() {
                    said = format!("asked={:?}", asked(&st2));
                }
                // Whatever became of the file, the next message of the room goes.
                let (c, rt) = client_of(addr);
                let left = rt.block_on(async {
                    let id = RoomId::parse(ROOM).unwrap();
                    c.get_room(&id).unwrap().send_queue()
                        .send_raw_with_txn(text_content("after"), "m.room.message".into(), Some("txn-after".to_string().into()))
                        .await.expect("the next message is queued");
                    until(|| asked(&st2).contains("txn-after")).await;
                    tokio::time::sleep(Duration::from_millis(300)).await;
                    c.state_store().load_send_queue_requests(&id).await.unwrap()
                });
                if !asked(&st2).contains("txn-after") || !left.is_empty() {
                    said = format!("{said} the next message: asked={:?} left={left:?}", asked(&st2));
                }
                (addr, said)
            }).await.unwrap();
            if !verdict.is_empty() { wrong.push(format!("{point:?}: {verdict}")); }
            teardown(addr, store, server).await;
        }
        assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    }

    /// Retry of a held file whose bytes cannot be read now answers with an
    /// error and drops nothing.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_retry_over_unreadable_bytes_keeps_the_held_send() {
        let (addr, store, server, st) = setup("unread", 200, 200).await;
        let dir = store.clone();
        tokio::task::spawn_blocking(move || {
            crate::outbox::held_media_store_as(&dir, None, &source(), "txn-unread").expect("held");
            let bin = format!("{dir}/held_media/txn-unread.bin");
            std::fs::remove_file(&bin).unwrap();
            std::fs::create_dir(&bin).unwrap();
            let room = CString::new(ROOM).unwrap();
            let txn = CString::new("txn-unread").unwrap();
            let out = barechat_retry_pending_send(addr as *mut BareChatClient, room.as_ptr(), txn.as_ptr());
            let out = unsafe { CStr::from_ptr(out) }.to_string_lossy().into_owned();
            assert!(out.contains("error") && !out.contains("bytes_gone"), "{out}");
            assert!(listed(addr, &dir).iter().any(|e| e["transaction_id"] == "txn-unread"), "the entry is gone");
        }).await.unwrap();
        assert!(st.puts.lock().unwrap().is_empty());
        teardown(addr, store, server).await;
    }

    /// (a) 403 on /send wedges; the pending entry says so and can be retried;
    /// after the server accepts, retry sends exactly once more with the same
    /// txn and the pending list drains.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn wedged_text_is_reported_and_retry_resends_same_txn() {
        init_logging();
        let (addr, store, server, st) = setup("a", 403, 200).await;
        let st2 = st.clone();
        let (entry, out, list_after, puts) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room_id = RoomId::parse(ROOM).unwrap();
                let room = c.get_room(&room_id).expect("room");
                let txn: ruma_common::OwnedTransactionId = "txn-retry-a".to_string().into();
                room.send_queue().send_raw_with_txn(text_content("hello"), "m.room.message".into(), Some(txn)).await.expect("queued");
                let entry = wait_pending(&c, &room, "txn-retry-a", |e| e["wedged"] == true).await
                    .expect("entry never became wedged");
                assert_eq!(st2.puts.lock().unwrap().len(), 1, "one failed PUT before retry");
                st2.send_status.store(200, Ordering::SeqCst);
                let out = retry_pending_send(&AccountState::shared(), &c, ROOM, "txn-retry-a").await.expect("retry");
                for _ in 0..HANG_GUARD_TRIES {
                    if pending_sends_json(&c, &room).await.unwrap().is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                let list_after = pending_sends_json(&c, &room).await.unwrap();
                let puts = st2.puts.lock().unwrap().clone();
                (entry, out, list_after, puts)
            })
        }).await.unwrap();
        eprintln!("WEDGED_TEXT_ENTRY {entry}");
        assert_eq!(entry["wedged"], true);
        assert_eq!(entry["can_retry"], true);
        assert_eq!(entry["kind"], "text");
        assert_eq!(out, "retried");
        assert!(list_after.is_empty(), "pending list after retry: {list_after:?}");
        assert_eq!(puts.len(), 2, "exactly one more PUT: {puts:?}");
        assert!(puts.iter().all(|p| p.ends_with("/txn-retry-a")), "same txn on the wire: {puts:?}");
        teardown(addr, store, server).await;
    }

    /// (b) A media upload rejected with 413 wedges. matrix-sdk hides the
    /// wedged upload and rebuilds the echo with no error; the pending entry
    /// must still say wedged. After the server relents, retry uploads and
    /// sends without the test supplying any bytes.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn wedged_media_upload_is_reported_and_retry_uploads_and_sends() {
        init_logging();
        let (addr, store, server, st) = setup("b", 200, 413).await;
        let st2 = st.clone();
        let (entry, out, list_after, (rejected, uploads), puts) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room_id = RoomId::parse(ROOM).unwrap();
                let room = c.get_room(&room_id).expect("room");
                let txn = queue_media(&room).await;
                let entry = wait_pending(&c, &room, &txn, |e| e["wedged"] == true).await
                    .expect("wedged media upload never reported as wedged");
                let rejected = *st2.uploads.lock().unwrap();
                st2.upload_status.store(200, Ordering::SeqCst);
                let out = retry_pending_send(&AccountState::shared(), &c, ROOM, &txn).await.expect("retry");
                for _ in 0..HANG_GUARD_TRIES {
                    if pending_sends_json(&c, &room).await.unwrap().is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
                let list_after = pending_sends_json(&c, &room).await.unwrap();
                let uploads = *st2.uploads.lock().unwrap();
                let puts = st2.puts.lock().unwrap().clone();
                (entry, out, list_after, (rejected, uploads), puts)
            })
        }).await.unwrap();
        eprintln!("WEDGED_MEDIA_ENTRY {entry}");
        assert_eq!(entry["wedged"], true);
        assert_eq!(entry["can_retry"], true);
        assert_eq!(entry["kind"], "media");
        assert_eq!(out, "retried");
        assert!(list_after.is_empty(), "pending list after retry: {list_after:?}");
        assert!(rejected >= 1, "the wedge came from the rejected upload: {rejected}");
        assert!(uploads > rejected, "the upload was retried: {rejected} -> {uploads}");
        assert_eq!(puts.len(), 1, "the event went out once: {puts:?}");
        teardown(addr, store, server).await;
    }

    /// (c) Unknown txn: not_found. A queued, not wedged send: not_wedged and
    /// nothing is sent.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn unknown_is_not_found_and_queued_is_not_wedged() {
        init_logging();
        let (addr, store, server, st) = setup("c", 200, 200).await;
        let st2 = st.clone();
        let (nf, nw, entry, puts) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room_id = RoomId::parse(ROOM).unwrap();
                let room = c.get_room(&room_id).expect("room");
                let nf = retry_pending_send(&AccountState::shared(), &c, ROOM, "no-such-txn").await.expect("retry");
                let queue = room.send_queue();
                queue.set_enabled(false);
                let txn: ruma_common::OwnedTransactionId = "txn-retry-c".to_string().into();
                queue.send_raw_with_txn(text_content("held"), "m.room.message".into(), Some(txn)).await.expect("queued");
                let nw = retry_pending_send(&AccountState::shared(), &c, ROOM, "txn-retry-c").await.expect("retry");
                let entry = pending_sends_json(&c, &room).await.unwrap().remove(0);
                tokio::time::sleep(Duration::from_millis(800)).await;
                (nf, nw, entry, st2.puts.lock().unwrap().clone())
            })
        }).await.unwrap();
        assert_eq!(nf, "not_found");
        assert_eq!(nw, "not_wedged");
        assert_eq!(entry["wedged"], false);
        assert_eq!(entry["can_retry"], false);
        assert!(entry["wedge_reason"].is_null());
        assert!(puts.is_empty(), "retry of a non-wedged send must not send: {puts:?}");
        teardown(addr, store, server).await;
    }

    /// (d) The wedged upload's cached bytes are removed from the media store:
    /// can_retry turns false and retry answers bytes_gone without any request.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn media_bytes_gone_blocks_retry() {
        init_logging();
        let (addr, store, server, st) = setup("d", 200, 413).await;
        let st2 = st.clone();
        let (entry, out, uploads) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                use matrix_sdk_base::store::QueuedRequestKind;
                let room_id = RoomId::parse(ROOM).unwrap();
                let room = c.get_room(&room_id).expect("room");
                let txn = queue_media(&room).await;
                wait_pending(&c, &room, &txn, |e| e["wedged"] == true).await.expect("wedged");
                let reqs = c.state_store().load_send_queue_requests(&room_id).await.unwrap();
                for r in reqs {
                    if let QueuedRequestKind::MediaUpload { cache_key, .. } = r.kind {
                        let g = c.media_store().lock().await.unwrap();
                        g.remove_media_content(&cache_key).await.expect("remove cached bytes");
                    }
                }
                st2.upload_status.store(200, Ordering::SeqCst);
                let before = *st2.uploads.lock().unwrap();
                let entry = wait_pending(&c, &room, &txn, |e| e["wedged"] == true).await.unwrap();
                let out = retry_pending_send(&AccountState::shared(), &c, ROOM, &txn).await.expect("retry");
                tokio::time::sleep(Duration::from_millis(800)).await;
                (entry, out, *st2.uploads.lock().unwrap() - before)
            })
        }).await.unwrap();
        assert_eq!(entry["wedged"], true);
        assert_eq!(entry["can_retry"], false);
        assert_eq!(out, "bytes_gone");
        assert_eq!(uploads, 0, "no upload may be attempted without bytes");
        teardown(addr, store, server).await;
    }

    /// (e) The C export: a wedged text send retried through
    /// `barechat_retry_pending_send` answers `{"result":"retried"}` and the
    /// event goes out once more (one failed PUT before, two in all).
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn ffi_retry_resends_wedged_text() {
        init_logging();
        let (addr, store, server, st) = setup("e", 403, 200).await;
        let st2 = st.clone();
        let (answer, puts_before, puts) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            let (puts_before, ready) = rt.block_on(async {
                let room_id = RoomId::parse(ROOM).unwrap();
                let room = c.get_room(&room_id).expect("room");
                let txn: ruma_common::OwnedTransactionId = "txn-retry-e".to_string().into();
                room.send_queue().send_raw_with_txn(text_content("hello ffi"), "m.room.message".into(), Some(txn)).await.expect("queued");
                let entry = wait_pending(&c, &room, "txn-retry-e", |e| e["wedged"] == true).await;
                st2.send_status.store(200, Ordering::SeqCst);
                (st2.puts.lock().unwrap().len(), entry.is_some())
            });
            assert!(ready, "entry never became wedged");
            let room_c = CString::new(ROOM).unwrap();
            let txn_c = CString::new("txn-retry-e").unwrap();
            let ptr = barechat_retry_pending_send(addr as *mut BareChatClient, room_c.as_ptr(), txn_c.as_ptr());
            let answer = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
            barechat_free_string(ptr);
            rt.block_on(async {
                for _ in 0..HANG_GUARD_TRIES {
                    if st2.puts.lock().unwrap().len() >= 2 { break; }
                    tokio::time::sleep(Duration::from_millis(100)).await;
                }
            });
            let puts = st2.puts.lock().unwrap().clone();
            (answer, puts_before, puts)
        }).await.unwrap();
        assert_eq!(puts_before, 1, "one failed PUT before retry");
        assert_eq!(answer, r#"{"result":"retried"}"#);
        assert_eq!(puts.len() - puts_before, 1, "the retry sent the event once: {puts:?}");
        teardown(addr, store, server).await;
    }

    /// (f) A NULL txn id through the C export is an error answer, not a crash,
    /// and nothing is sent.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn ffi_retry_null_txn_is_an_error() {
        init_logging();
        let (addr, store, server, st) = setup("f", 200, 200).await;
        let answer = tokio::task::spawn_blocking(move || {
            let room_c = CString::new(ROOM).unwrap();
            let ptr = barechat_retry_pending_send(addr as *mut BareChatClient, room_c.as_ptr(), std::ptr::null());
            assert!(!ptr.is_null(), "an error answer, not NULL");
            let a = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
            barechat_free_string(ptr);
            a
        }).await.unwrap();
        assert!(answer.contains("\"error\""), "error answer expected: {answer}");
        assert!(st.puts.lock().unwrap().is_empty(), "nothing may be sent");
        teardown(addr, store, server).await;
    }

    /// (g) A transient 404 on /send does not wedge the event: the send queue
    /// retries it on its own after a backoff, and once the server answers 200
    /// the event is delivered and the pending list drains without ever being
    /// reported wedged.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn transient_404_is_retried_and_event_arrives() {
        init_logging();
        let (addr, store, server, st) = setup("g", 404, 200).await;
        let st2 = st.clone();
        let (ever_wedged, list_after, puts) = tokio::task::spawn_blocking(move || {
            let (c, rt) = client_of(addr);
            rt.block_on(async {
                let room_id = RoomId::parse(ROOM).unwrap();
                let room = c.get_room(&room_id).expect("room");
                let txn: ruma_common::OwnedTransactionId = "txn-retry-g".to_string().into();
                room.send_queue()
                    .send_raw_with_txn(text_content("hello 404"), "m.room.message".into(), Some(txn))
                    .await
                    .expect("queued");
                // Wait until the server answered the first PUT with 404, then
                // let it accept: the queue must retry by itself.
                for _ in 0..HANG_GUARD_TRIES {
                    if !st2.puts.lock().unwrap().is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                st2.send_status.store(200, Ordering::SeqCst);
                let mut ever_wedged = false;
                let mut list_after = Vec::new();
                for _ in 0..HANG_GUARD_TRIES {
                    list_after = pending_sends_json(&c, &room).await.unwrap();
                    ever_wedged |= list_after.iter().any(|e| e["wedged"] == true);
                    if list_after.is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                let puts = st2.puts.lock().unwrap().clone();
                (ever_wedged, list_after, puts)
            })
        }).await.unwrap();
        eprintln!("TRANSIENT_404 ever_wedged={ever_wedged} puts={puts:?}");
        assert!(!ever_wedged, "a transient 404 must not wedge the event");
        assert!(list_after.is_empty(), "the event must be delivered: {list_after:?}");
        assert!(puts.len() >= 2, "the queue retried the same txn: {puts:?}");
        assert!(puts.iter().all(|p| p.ends_with("/txn-retry-g")), "same txn on the wire: {puts:?}");
        teardown(addr, store, server).await;
    }
}
