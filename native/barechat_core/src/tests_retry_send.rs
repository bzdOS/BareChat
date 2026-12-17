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
                        let code = st.upload_status.load(Ordering::SeqCst);
                        if code != 200 {
                            status = status_line(code);
                            "{\"errcode\":\"M_TOO_LARGE\",\"error\":\"too big\"}".to_string()
                        } else {
                            "{\"content_uri\":\"mxc://localhost/uploaded\"}".to_string()
                        }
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
        for _ in 0..100 {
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
                for _ in 0..100 {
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
                for _ in 0..100 {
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
                for _ in 0..100 {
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
                for _ in 0..100 {
                    if !st2.puts.lock().unwrap().is_empty() { break; }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                st2.send_status.store(200, Ordering::SeqCst);
                let mut ever_wedged = false;
                let mut list_after = Vec::new();
                for _ in 0..200 {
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
