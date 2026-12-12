// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

#[cfg(test)]
mod timeline_event_drop_tests {
    use super::*;

    // A raw event that does not parse used to come back as `None` from
    // `timeline_event_to_json`, and the `filter_map` over the fetched chunk
    // deleted it with no log line — so a page the server had fully answered
    // rendered as a room with no messages. The conversion must always yield a
    // value; degrading fields is `raw_timeline_to_json`'s job, not a reason to
    // lose the event.
    #[test]
    fn unparseable_raw_is_not_dropped_from_the_page() {
        let raws = vec![
            // A well-formed event, to prove the good path still works.
            r#"{"event_id":"$ok","sender":"@a:localhost","type":"m.room.message","origin_server_ts":1,"content":{"msgtype":"m.text","body":"hello"}}"#.to_owned(),
            // Not JSON at all — the shape that used to vanish.
            "}{ this is not json".to_owned(),
            // Valid JSON, but not an event: must still produce a value.
            r#"["not","an","event"]"#.to_owned(),
        ];

        let events: Vec<serde_json::Value> = raws
            .iter()
            .map(|raw| timeline_event_json(raw))
            .collect();

        assert_eq!(events.len(), 3, "an unparseable raw deleted an event");
        // The good event keeps its identity, so it is still addressable.
        assert_eq!(events[0]["id"], "$ok");
        assert_eq!(events[0]["sender_id"], "@a:localhost");
        assert_eq!(events[0]["body"], "hello");
        assert_eq!(events[0]["event_type"], "m.room.message");
        // The bad ones are present but empty rather than absent.
        assert!(events[1].is_object() || events[1].is_null() || events[1].is_string());
        assert!(events[2].is_object() || events[2].is_null() || events[2].is_array());
    }
}

// ──────────────── sync truncation (b952215) ────────────────
//
// b952215 added `limited` + `prev_batch` to the room JSON that BOTH
// `barechat_sync` (one-shot) and `barechat_sync_start` (background loop)
// emit. This module tests that pair is actually present in the FFI output
// of each function, via a mock homeserver that returns a capped timeline.
// Removing either line that b952215 added makes the matching assertion fail.
#[cfg(test)]
mod sync_truncation_ffi_tests {
    use super::*;
    use std::ffi::CStr;
    use std::sync::Arc;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    use matrix_sdk::{SessionMeta, SessionTokens};

    /// Canned `/sync` body: one joined room whose timeline is marked
    /// `limited` with a `prev_batch` token — the exact signal b952215
    /// propagates from matrix-sdk's parsed `update.timeline` into the
    /// room JSON that barechat_sync/barechat_sync_start emit.
    fn truncation_sync_body(room_id: &str) -> Arc<str> {
        serde_json::json!({
            "next_batch": "s_truncated_1",
            "rooms": {
                "join": {
                    room_id: {
                        "timeline": {
                            "events": [
                                {
                                    "content": {"msgtype":"m.text","body":"tail message"},
                                    "event_id": "$evt1:localhost",
                                    "origin_server_ts": 1_700_000_000_000i64,
                                    "sender": "@alice:localhost",
                                    "type": "m.room.message",
                                }
                            ],
                            "limited": true,
                            "prev_batch": "prev_batch_token_123",
                        },
                        "state": {
                            "events": [
                                {
                                    "content": {"name":"Truncation Test Room"},
                                    "event_id": "$state1:localhost",
                                    "origin_server_ts": 1_700_000_000_000i64,
                                    "sender": "@alice:localhost",
                                    "state_key": "",
                                    "type": "m.room.name",
                                },
                                {
                                    "content": {"membership":"join"},
                                    "event_id": "$member1:localhost",
                                    "origin_server_ts": 1_700_000_000_000i64,
                                    "sender": "@alice:localhost",
                                    "state_key": "@alice:localhost",
                                    "type": "m.room.member",
                                }
                            ]
                        },
                    }
                }
            }
        })
        .to_string()
        .into()
    }

    /// Mock homeserver: answers `/sync` with `sync_body`, everything else
    /// with a minimal versions document (so keys/upload, filter, whoami,
    /// versions all succeed). Single keep-alive connection per request,
    /// draining POST bodies so pipelined requests on the same connection
    /// don't desynchronize — same hard-won framing as `mock_sync_server`.
    async fn serve_mock(listener: TcpListener, sync_body: Arc<str>) {
        serve_mock_inner(listener, sync_body, std::time::Duration::ZERO, false, None).await
    }

    /// `serve_mock`, but a `/sync` with `since=s_utd_1` answers `second_sync`.
    /// Per-instance, so concurrent tests never see each other's override.
    async fn serve_mock_two_syncs(listener: TcpListener, sync_body: Arc<str>, second_sync: Arc<str>) {
        serve_mock_inner(listener, sync_body, std::time::Duration::ZERO, false, Some(second_sync)).await
    }

    /// `serve_mock`, but a `PUT .../send/...` answers only after `send_delay`
    /// (with a plain event id) — a homeserver that is slow to confirm a send.
    async fn serve_mock_slow_send(listener: TcpListener, sync_body: Arc<str>, send_delay: std::time::Duration) {
        serve_mock_inner(listener, sync_body, send_delay, true, None).await
    }

    /// `realistic == false` is the original `serve_mock` behaviour, unchanged
    /// (every non-sync path answers with the versions document, 200): the
    /// older sync tests were written and pass against exactly that. `true`
    /// adds shape-correct answers (404 for absent state, key counts, chunks)
    /// that a send through matrix-sdk's queue needs.
    /// Bodies of every media upload the `realistic` mock received, in order
    /// (ASCII payloads only: the mock reads requests as lossy UTF-8).
    static MOCK_UPLOAD_BODIES: std::sync::Mutex<Vec<String>> = std::sync::Mutex::new(Vec::new());
    /// (path, body) of every `PUT .../send/...` the `realistic` mock received.
    static MOCK_SEND_PUTS: std::sync::Mutex<Vec<(String, String)>> = std::sync::Mutex::new(Vec::new());
    /// While true, the `realistic` mock answers every `PUT .../send/...` for a
    /// room named `!offline...` with a 502 (a recoverable "network is down").
    static MOCK_SEND_ACCEPTED: std::sync::Mutex<Vec<(String, String)>> = std::sync::Mutex::new(Vec::new());
    /// (path, body) of every `POST .../receipt/...` any mock here received.
    static MOCK_RECEIPT_POSTS: std::sync::Mutex<Vec<(String, String)>> = std::sync::Mutex::new(Vec::new());
    static MOCK_SEND_DOWN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

    async fn serve_mock_inner(listener: TcpListener, sync_body: Arc<str>, send_delay: std::time::Duration, realistic: bool, second_sync: Option<Arc<str>>) {
        loop {
            let (mut socket, _) = match listener.accept().await {
                Ok(x) => x,
                Err(_) => return,
            };
            let sync_body = sync_body.clone();
            let second_sync = second_sync.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let mut pending = String::new();
                loop {
                    let header_end = loop {
                        if let Some(idx) = pending.find("\r\n\r\n") {
                            break idx + 4;
                        }
                        match socket.read(&mut buf).await {
                            Ok(0) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                            Err(_) => return,
                        }
                    };
                    let headers = pending[..header_end].to_string();
                    let content_length: usize = headers
                        .lines()
                        .find_map(|l| {
                            l.to_lowercase()
                                .strip_prefix("content-length:")
                                .map(|v| v.trim().to_owned())
                        })
                        .and_then(|v| v.parse().ok())
                        .unwrap_or(0);
                    while pending.len() < header_end + content_length {
                        match socket.read(&mut buf).await {
                            Ok(0) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                            Err(_) => return,
                        }
                    }
                    let path = headers
                        .lines()
                        .next()
                        .and_then(|line| line.split_whitespace().nth(1))
                        .unwrap_or("")
                        .to_string();
                    let req_body = pending[header_end..header_end + content_length].to_string();
                    pending.drain(..header_end + content_length);

                    let req_method = headers.split_whitespace().next().unwrap_or("").to_string();
                    if req_method == "POST" && path.contains("/receipt/") {
                        MOCK_RECEIPT_POSTS.lock().unwrap().push((path.clone(), req_body.clone()));
                    }
                    let is_upload = req_method == "POST"
                        && path.contains("/media/")
                        && path.contains("/upload");
                    let is_state_put = req_method == "PUT" && path.contains("/state/");
                    if realistic && (path.contains("/send/") || path.contains("/redact/") || is_upload || is_state_put) {
                        eprintln!("[mock] {req_method} {path} (delayed {send_delay:?})");
                        if req_method == "PUT" && path.contains("/send/") {
                            MOCK_SEND_PUTS.lock().unwrap().push((path.clone(), req_body.clone()));
                        }
                        if is_upload {
                            MOCK_UPLOAD_BODIES.lock().unwrap().push(req_body.clone());
                        }
                        if req_method == "PUT" && path.contains("/send/") && path.contains("!offline")
                            && MOCK_SEND_DOWN.load(std::sync::atomic::Ordering::SeqCst)
                        {
                            let b = "{\"errcode\":\"M_UNKNOWN\",\"error\":\"down\"}";
                            let response = format!(
                                "HTTP/1.1 502 Bad Gateway\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{b}",
                                b.len()
                            );
                            if socket.write_all(response.as_bytes()).await.is_err() { return; }
                            continue;
                        }
                        if req_method == "PUT" && path.contains("/send/") {
                            MOCK_SEND_ACCEPTED.lock().unwrap().push((path.clone(), req_body.clone()));
                        }
                        tokio::time::sleep(send_delay).await;
                        let body: String = if is_upload {
                            "{\"content_uri\":\"mxc://localhost/slowmedia\"}".to_string()
                        } else if is_state_put {
                            "{\"event_id\":\"$slowstate:localhost\"}".to_string()
                        } else if path.contains("/redact/") {
                            "{\"event_id\":\"$slowredact:localhost\"}".to_string()
                        } else if path.contains("!burst") {
                            // one event id per transaction, so a job that reports
                            // another message's confirmation is visible
                            format!("{{\"event_id\":\"$ev{}:localhost\"}}", path.rsplit('/').next().unwrap_or(""))
                        } else {
                            "{\"event_id\":\"$slowsent:localhost\"}".to_string()
                        };
                        let response = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
                            body.len()
                        );
                        if socket.write_all(response.as_bytes()).await.is_err() { return; }
                        continue;
                    }
                    let method = headers.split_whitespace().next().unwrap_or("").to_string();
                    if realistic { eprintln!("[mock] {method} {path}"); }
                    let mut status = "200 OK";
                    let body: String = if path.starts_with("/_matrix/client/v3/sync")
                        || path.starts_with("/_matrix/client/r0/sync")
                    {
                        match (path.contains("since=s_utd_1"), second_sync.clone()) {
                            (true, Some(b)) => b.to_string(),
                            _ => sync_body.to_string(),
                        }
                    } else if req_method == "POST" && path.starts_with("/_matrix/client/v3/login") {
                        "{\"user_id\":\"@alice:localhost\",\"access_token\":\"tok_fresh_login\",\"device_id\":\"SYNCDEVICE\"}".to_string()
                    } else if !realistic {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    } else if (path.contains("/state/") || path.contains("/account_data/")) && method == "GET" {
                        // Absent state / account data: the room is not
                        // encrypted, has no secret storage, etc.
                        status = "404 Not Found";
                        "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_string()
                    } else if path.contains("/media/") && path.contains("/config") {
                        "{\"m.upload.size\":104857600}".to_string()
                    } else if path.contains("/keys/upload") {
                        "{\"one_time_key_counts\":{}}".to_string()
                    } else if path.contains("/messages") || path.contains("/members") {
                        "{\"chunk\":[],\"start\":\"s\",\"end\":\"e\"}".to_string()
                    } else if path.contains("/keys/query") {
                        "{\"device_keys\":{}}".to_string()
                    } else if path.contains("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    } else {
                        "{}".to_string()
                    };
                    let response = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n",
                        body.len()
                    );
                    if socket.write_all(response.as_bytes()).await.is_err() { return; }
                    if socket.write_all(body.as_bytes()).await.is_err() { return; }
                    if socket.flush().await.is_err() { return; }
                }
            });
        }
    }

    fn temp_store_dir(tag: &str) -> String {
        let dir = std::env::temp_dir()
            .join(format!("bc_sync_trunc_{}_{}", tag, std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    /// Builds a BareChatClient via the real FFI entry point
    /// `barechat_init`, with a saved session pointing at the mock
    /// homeserver. Returns the handle address (usize, as the FFI tests in
    /// this file do) so it can be passed back into spawn_blocking.
    async fn init_handle_at(store: &str, hs_url: &str) -> usize {
        // sample_saved_session is private to session_export_tests; rebuild the
        // same SavedSession inline here so the test owns its session fixture.
        let saved = SavedSession {
            homeserver: hs_url.to_owned(),
            session: MatrixSession {
                meta: SessionMeta {
                    user_id: UserId::parse("@alice:localhost").unwrap(),
                    device_id: "SYNCDEVICE".into(),
                },
                tokens: SessionTokens {
                    access_token: "tok_trunc_ffi".to_owned(),
                    refresh_token: None,
                },
            },
        };
        save_session(store, hs_url, &saved.session, None);

        let store_owned = store.to_owned();
        tokio::task::spawn_blocking(move || {
            let db_c = CString::new(store_owned.as_str()).unwrap();
            barechat_init(db_c.as_ptr(), std::ptr::null()) as usize
        })
        .await
        .unwrap()
    }

    fn parse_rooms(json: &str) -> Vec<serde_json::Value> {
        let parsed: serde_json::Value = serde_json::from_str(json)
            .unwrap_or_else(|e| panic!("expected valid JSON from FFI, got {json:?}: {e}"));
        assert!(
            parsed.get("error").is_none(),
            "FFI sync should succeed, got error: {parsed}"
        );
        parsed
            .get("rooms")
            .and_then(|r| r.as_array())
            .cloned()
            .unwrap_or_default()
    }

    /// barechat_sync (one-shot path): room JSON must carry `limited` and
    /// `prev_batch` from b952215. A temporary deletion of either line that
    /// commit added makes this fail.
    #[tokio::test(flavor = "multi_thread")]
    async fn barechat_sync_emits_limited_and_prev_batch() {
        init_logging();
        let room_id_str = "!truncroom:localhost";
        let sync_body = truncation_sync_body(room_id_str);

        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let addr = listener.local_addr().expect("local_addr");
        let hs_url = format!("http://{addr}");
        let server = tokio::spawn(serve_mock(listener, sync_body));

        let store = temp_store_dir("sync-once");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");

        // FFI functions take *mut BareChatClient; pass the usize address and
        // cast inside the closure (the raw pointer isn't Send, usize is).
        let addr_for_sync = handle_addr;
        let addr_for_destroy = handle_addr;
        let result = tokio::task::spawn_blocking(move || {
            let bc = addr_for_sync as *mut BareChatClient;
            let ptr = barechat_sync(bc, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        })
        .await
        .unwrap();

        let rooms = parse_rooms(&result);
        assert!(!rooms.is_empty(), "at least one joined room in sync response");
        assert_eq!(
            rooms[0]["limited"],
            serde_json::Value::Bool(true),
            "barechat_sync must emit limited=true (b952215)"
        );
        assert_eq!(
            rooms[0]["prev_batch"],
            serde_json::Value::String("prev_batch_token_123".to_string()),
            "barechat_sync must emit prev_batch token (b952215)"
        );

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(addr_for_destroy as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    /// A homeserver that is slow to confirm a send must not park the calling
    /// thread: `barechat_send_message_start` (what the Dart UI isolate calls)
    /// has to return at once, and the confirmation arrives through
    /// `barechat_job_poll`. The blocking `barechat_send_message` is the
    /// control: it waits out the whole delay on the calling thread.
    #[tokio::test(flavor = "multi_thread")]
    async fn send_message_start_returns_before_slow_server_confirms() {
        init_logging();
        let room_id_str = "!slowsend:localhost";
        let delay = std::time::Duration::from_secs(4);
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_send(listener, truncation_sync_body(room_id_str), delay));

        let store = temp_store_dir("slow-send");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");
        tokio::task::spawn_blocking(move || {
            let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        })
        .await
        .unwrap();

        let room_c = CString::new(room_id_str).unwrap();
        let json_c = CString::new(r#"{"body":"hello","msgtype":"m.text"}"#).unwrap();
        let op_c = CString::new("send_message:test").unwrap();

        // The call under test, timed on the calling thread.
        let t0 = std::time::Instant::now();
        let rc = barechat_send_message_start(
            handle_addr as *mut BareChatClient, room_c.as_ptr(), json_c.as_ptr(), op_c.as_ptr());
        let returned_in = t0.elapsed();
        assert_eq!(rc, 0, "barechat_send_message_start must accept the send");
        assert!(
            returned_in < std::time::Duration::from_millis(500),
            "barechat_send_message_start parked the calling thread for {returned_in:?} \
             while the server took {delay:?} to confirm"
        );

        // The confirmation still arrives, through the job.
        let mut polled = String::new();
        for _ in 0..600 {
            let s = unsafe {
                let ptr = barechat_job_poll(handle_addr as *mut BareChatClient, op_c.as_ptr());
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            if s != "{}" { polled = s; break; }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        let v: serde_json::Value = serde_json::from_str(&polled)
            .unwrap_or_else(|e| panic!("job result must be JSON, got {polled:?}: {e}"));
        eprintln!("[1060] job result: {polled}");
        // The server confirms in 4 s, well inside the core's 20 s bounded wait,
        // so the confirmation must reach the caller. `{"queued":true}` here
        // would mean the confirmation was lost: that is the defect to catch.
        assert_eq!(v["event_id"], "$slowsent:localhost", "job result: {polled}");

        // Control: the blocking twin really does hold the thread for the delay.
        let t1 = std::time::Instant::now();
        let blocked_for = tokio::task::spawn_blocking(move || {
            let room_c = CString::new(room_id_str).unwrap();
            let json_c = CString::new(r#"{"body":"again","msgtype":"m.text"}"#).unwrap();
            let ptr = barechat_send_message(handle_addr as *mut BareChatClient, room_c.as_ptr(), json_c.as_ptr());
            unsafe { barechat_free_string(ptr) };
            t1.elapsed()
        })
        .await
        .unwrap();
        assert!(blocked_for >= delay, "control: blocking send returned in {blocked_for:?}");

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    /// A homeserver that answers `/members` and the ignored-user account data
    /// only after `delay`, and `/sync` at once: the room-open reads on a slow
    /// network.
    async fn serve_mock_slow_room_reads(listener: TcpListener, sync_body: Arc<str>, delay: std::time::Duration) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let sync_body = sync_body.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let mut pending = String::new();
                loop {
                    let header_end = loop {
                        if let Some(idx) = pending.find("\r\n\r\n") { break idx + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    };
                    let headers = pending[..header_end].to_string();
                    let content_length: usize = headers.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + content_length {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    }
                    let path = headers.lines().next()
                        .and_then(|l| l.split_whitespace().nth(1)).unwrap_or("").to_string();
                    pending.drain(..header_end + content_length);
                    let body: String = if path.contains("/sync") {
                        sync_body.to_string()
                    } else if path.ends_with("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_owned()
                    } else if path.contains("/members") {
                        tokio::time::sleep(delay).await;
                        serde_json::json!({"chunk": [
                            {
                                "content": {"membership":"join","displayname":"Alice"},
                                "event_id": "$member1:localhost",
                                "origin_server_ts": 1_700_000_000_000i64,
                                "sender": "@alice:localhost",
                                "state_key": "@alice:localhost",
                                "type": "m.room.member",
                                "room_id": "!slowread:localhost",
                            },
                            {
                                "content": {"membership":"join","displayname":"Bob"},
                                "event_id": "$member2:localhost",
                                "origin_server_ts": 1_700_000_000_001i64,
                                "sender": "@bob:localhost",
                                "state_key": "@bob:localhost",
                                "type": "m.room.member",
                                "room_id": "!slowread:localhost",
                            }
                        ]}).to_string()
                    } else if path.contains("m.ignored_user_list") {
                        tokio::time::sleep(delay).await;
                        r#"{"ignored_users":{"@bob:localhost":{}}}"#.to_owned()
                    } else {
                        "{}".to_owned()
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
                        body.len(), body);
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    /// Polls `op` until it has a result (not the `{}` pending marker), up to
    /// `max`, returning the result and how long it took.
    async fn poll_job_text(handle_addr: usize, op: &CStr, max: std::time::Duration) -> (String, std::time::Duration) {
        let t0 = std::time::Instant::now();
        while t0.elapsed() < max {
            let s = unsafe {
                let ptr = barechat_job_poll(handle_addr as *mut BareChatClient, op.as_ptr());
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            if s != "{}" { return (s, t0.elapsed()); }
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
        (String::new(), t0.elapsed())
    }

    /// The room-open reads that reach the server (the full member list and the
    /// ignored-user list) must not park the calling thread: the `_start` twins
    /// return at once and the result arrives through `barechat_job_poll`, equal
    /// to what the blocking call returns. The local member read answers from the
    /// store while the full list is still waiting for the server. The blocking
    /// calls are the control: they hold the thread for the whole delay.
    #[tokio::test(flavor = "multi_thread")]
    async fn room_open_reads_start_returns_before_slow_server_answers() {
        init_logging();
        let room_id_str = "!slowread:localhost";
        let delay = std::time::Duration::from_secs(3);
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_room_reads(listener, truncation_sync_body(room_id_str), delay));
        let store = temp_store_dir("slow-room-reads");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");
        tokio::task::spawn_blocking(move || {
            let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        }).await.unwrap();

        let room_c = CString::new(room_id_str).unwrap();
        let quick = std::time::Duration::from_millis(500);

        // Local member read: no request, answers long before the delay.
        let op_local = CString::new("members_local:test").unwrap();
        let t0 = std::time::Instant::now();
        let rc = barechat_get_members_start(handle_addr as *mut BareChatClient, room_c.as_ptr(), 1, op_local.as_ptr());
        assert_eq!(rc, 0);
        assert!(t0.elapsed() < quick, "members start parked the caller for {:?}", t0.elapsed());
        let (local, took) = poll_job_text(handle_addr, &op_local, std::time::Duration::from_secs(2)).await;
        assert!(took < delay / 2, "local member read took {took:?}, it must not wait for the server");
        let local_v: serde_json::Value = serde_json::from_str(&local).unwrap_or_else(|e| panic!("local members {local:?}: {e}"));
        let ids: Vec<&str> = local_v.as_array().expect("array").iter().filter_map(|m| m["user_id"].as_str()).collect();
        assert!(ids.contains(&"@alice:localhost"), "local members: {local}");

        // Full member read.
        let op_full = CString::new("members_full:test").unwrap();
        let t0 = std::time::Instant::now();
        let rc = barechat_get_members_start(handle_addr as *mut BareChatClient, room_c.as_ptr(), 0, op_full.as_ptr());
        assert_eq!(rc, 0);
        assert!(t0.elapsed() < quick, "members start parked the caller for {:?}", t0.elapsed());
        let (full, took) = poll_job_text(handle_addr, &op_full, std::time::Duration::from_secs(20)).await;
        assert!(took >= delay / 2, "full read arrived in {took:?}: it did not wait for the server");
        let full_v: serde_json::Value = serde_json::from_str(&full).unwrap_or_else(|e| panic!("members {full:?}: {e}"));
        let full_ids: Vec<&str> = full_v.as_array().expect("array").iter().filter_map(|m| m["user_id"].as_str()).collect();
        assert!(full_ids.contains(&"@bob:localhost"), "full members must include the server's list: {full}");
        // Same data as the old blocking call (the second read is local now).
        let rc2 = room_c.clone();
        let blocking = tokio::task::spawn_blocking(move || {
            let ptr = barechat_get_members(handle_addr as *mut BareChatClient, rc2.as_ptr());
            let s = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
            unsafe { barechat_free_string(ptr) };
            s
        }).await.unwrap();
        let mut a: Vec<serde_json::Value> = serde_json::from_str(&blocking).unwrap();
        let mut b: Vec<serde_json::Value> = serde_json::from_str(&full).unwrap();
        a.sort_by_key(|v| v["user_id"].to_string());
        b.sort_by_key(|v| v["user_id"].to_string());
        assert_eq!(a, b, "start/poll must return the same members as the blocking call");

        // Ignored users.
        let op_ign = CString::new("ignored:test").unwrap();
        let t0 = std::time::Instant::now();
        let rc = barechat_get_ignored_users_start(handle_addr as *mut BareChatClient, op_ign.as_ptr());
        assert_eq!(rc, 0);
        assert!(t0.elapsed() < quick, "ignored start parked the caller for {:?}", t0.elapsed());
        let (ign, took) = poll_job_text(handle_addr, &op_ign, std::time::Duration::from_secs(20)).await;
        // REQ-ROOM-047: the sync above delivered no `m.ignored_user_list`, and a
        // synced store with none means nobody is ignored: the read answers from
        // the store at once and never waits for the slow server (whose own copy
        // of the list is not asked).
        assert!(took < delay / 2, "ignored read took {took:?}: it must not wait for the server");
        assert_eq!(ign, "[]");
        let t1 = std::time::Instant::now();
        let (blocked_for, blocked_out) = tokio::task::spawn_blocking(move || {
            let ptr = barechat_get_ignored_users(handle_addr as *mut BareChatClient);
            let s = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
            unsafe { barechat_free_string(ptr) };
            (t1.elapsed(), s)
        }).await.unwrap();
        assert!(blocked_for < delay / 2, "blocking ignored read took {blocked_for:?}");
        assert_eq!(blocked_out, ign);

        let _ = tokio::task::spawn_blocking(move || { barechat_destroy(handle_addr as *mut BareChatClient); }).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    /// Shared body of the "start returns at once, result via the job" tests
    /// for the reaction/edit/reply sends: a mock homeserver (the `realistic`
    /// one, private to the slow-send tests) takes 4 s to answer the send;
    /// `start` is the call under test and is timed on the calling thread.
    /// Returns the job's result JSON. The job result must also arrive only
    /// after most of the delay, proving the job really waited for the server
    /// rather than the start call having failed fast.
    async fn run_slow_start_case(tag: &str, start: impl FnOnce(usize, &CStr, &CStr) -> i32) -> serde_json::Value {
        init_logging();
        let room_id_str = "!slowsend:localhost";
        let delay = std::time::Duration::from_secs(4);
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_send(listener, truncation_sync_body(room_id_str), delay));

        let store = temp_store_dir(tag);
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");
        tokio::task::spawn_blocking(move || {
            let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        })
        .await
        .unwrap();

        let room_c = CString::new(room_id_str).unwrap();
        let op_c = CString::new(format!("{tag}:test")).unwrap();

        let t0 = std::time::Instant::now();
        let rc = start(handle_addr, room_c.as_c_str(), op_c.as_c_str());
        let returned_in = t0.elapsed();
        assert_eq!(rc, 0, "{tag}: start must accept the send");
        assert!(
            returned_in < std::time::Duration::from_millis(500),
            "{tag}: start parked the calling thread for {returned_in:?} while the server took {delay:?} to answer"
        );

        let mut polled = String::new();
        for _ in 0..1800 {
            let s = unsafe {
                let ptr = barechat_job_poll(handle_addr as *mut BareChatClient, op_c.as_ptr());
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            if s != "{}" { polled = s; break; }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        let finished_after = t0.elapsed();
        assert!(
            finished_after >= std::time::Duration::from_millis(3500),
            "{tag}: job finished after only {finished_after:?}, so it did not wait for the server"
        );
        let v: serde_json::Value = serde_json::from_str(&polled)
            .unwrap_or_else(|e| panic!("{tag}: job result must be JSON, got {polled:?}: {e}"));

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        v
    }

    /// Like `run_slow_start_case` with its own server delay. Returns the job
    /// result, the time from just before the start call to the job's answer,
    /// and how long a plain timer of `reference` length, started at the same
    /// instant on the same runtime, actually took. Host stalls delay the
    /// timer and the job alike, so comparing the two cancels them out.
    async fn run_slow_start_case_timed(tag: &str, delay: std::time::Duration, reference: std::time::Duration, start: impl FnOnce(usize, &CStr, &CStr) -> i32) -> (serde_json::Value, std::time::Duration, std::time::Duration) {
        init_logging();
        let room_id_str = "!slowsend:localhost";
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_send(listener, truncation_sync_body(room_id_str), delay));

        let store = temp_store_dir(tag);
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");
        tokio::task::spawn_blocking(move || {
            let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        })
        .await
        .unwrap();

        let room_c = CString::new(room_id_str).unwrap();
        let op_c = CString::new(format!("{tag}:test")).unwrap();

        let t0 = std::time::Instant::now();
        // On the core's own runtime, where the job runs, so a stall of that
        // runtime delays the timer too.
        let ref_timer = unsafe { &*(handle_addr as *mut BareChatClient) }.rt.spawn(async move {
            let r0 = std::time::Instant::now();
            tokio::time::sleep(reference).await;
            r0.elapsed()
        });
        let rc = start(handle_addr, room_c.as_c_str(), op_c.as_c_str());
        let returned_in = t0.elapsed();
        assert_eq!(rc, 0, "{tag}: start must accept the send");
        assert!(
            returned_in < std::time::Duration::from_millis(500),
            "{tag}: start parked the calling thread for {returned_in:?} while the server took {delay:?} to answer"
        );

        let mut polled = String::new();
        for _ in 0..800 {
            let s = unsafe {
                let ptr = barechat_job_poll(handle_addr as *mut BareChatClient, op_c.as_ptr());
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            if s != "{}" { polled = s; break; }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        let finished_after = t0.elapsed();
        let reference_actual = ref_timer.await.expect("reference timer");
        let v: serde_json::Value = serde_json::from_str(&polled)
            .unwrap_or_else(|e| panic!("{tag}: job result must be JSON, got {polled:?}: {e}"));

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        (v, finished_after, reference_actual)
    }

    /// 20 messages started back to back from several threads (as the UI does
    /// for a scenario with no pause) must all reach the homeserver as 20
    /// distinct PUT /send requests with distinct transaction ids, and every
    /// job must report its own message.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn twenty_back_to_back_sends_all_reach_the_server() {
        init_logging();
        let room_id_str = "!burst:localhost";
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_send(listener, truncation_sync_body(room_id_str), std::time::Duration::ZERO));
        let store = temp_store_dir("burst");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");
        tokio::task::spawn_blocking(move || {
            let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        }).await.unwrap();

        let mut threads = Vec::new();
        for t in 0..4usize {
            threads.push(std::thread::spawn(move || {
                for k in 0..5usize {
                    let i = t * 5 + k;
                    let room_c = CString::new(room_id_str).unwrap();
                    let json_c = CString::new(format!(r#"{{"body":"burst-{i}","msgtype":"m.text"}}"#)).unwrap();
                    let op_c = CString::new(format!("send_message:{i}")).unwrap();
                    let rc = barechat_send_message_start(
                        handle_addr as *mut BareChatClient, room_c.as_ptr(), json_c.as_ptr(), op_c.as_ptr());
                    assert_eq!(rc, 0);
                }
            }));
        }
        for t in threads { t.join().unwrap(); }

        let mut results = Vec::new();
        for i in 0..20 {
            let op_c = CString::new(format!("send_message:{i}")).unwrap();
            let mut polled = String::new();
            // Wait on the job, not a fixed poll count: each send waits up to
            // 20 s for the server's confirmation on its own, so a 20 s poll
            // window (400 x 50 ms) ends when a loaded host makes that wait
            // run out. The deadline is only a hang guard.
            let poll_deadline = std::time::Instant::now() + std::time::Duration::from_secs(180);
            while std::time::Instant::now() < poll_deadline {
                let s = unsafe {
                    let ptr = barechat_job_poll(handle_addr as *mut BareChatClient, op_c.as_ptr());
                    let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                    barechat_free_string(ptr);
                    s
                };
                if s != "{}" { polled = s; break; }
                tokio::time::sleep(std::time::Duration::from_millis(50)).await;
            }
            results.push((i, polled));
        }
        // Give the queue time to flush whatever it still holds.
        let flush_deadline = std::time::Instant::now() + std::time::Duration::from_secs(120);
        while std::time::Instant::now() < flush_deadline {
            if MOCK_SEND_PUTS.lock().unwrap().iter().filter(|(p, _)| p.contains("!burst")).count() >= 20 { break; }
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }
        let puts: Vec<(String, String)> = MOCK_SEND_PUTS.lock().unwrap().iter()
            .filter(|(p, _)| p.contains("!burst")).cloned().collect();
        let mut event_ids: Vec<String> = results.iter().map(|(_, r)| r.clone()).collect();
        event_ids.sort();
        event_ids.dedup();
        assert_eq!(event_ids.len(), 20, "each job must report its own message's confirmation, got {} distinct", event_ids.len());
        let mut bodies: Vec<String> = puts.iter().map(|(_, b)| b.clone()).collect();
        bodies.sort();
        bodies.dedup();
        let mut txns: Vec<String> = puts.iter().map(|(p, _)| p.rsplit('/').next().unwrap_or("").to_string()).collect();
        txns.sort();
        txns.dedup();
        eprintln!("[burst] puts={} distinct bodies={} distinct txns={} results={results:?}", puts.len(), bodies.len(), txns.len());
        let unresolved: Vec<_> = results.iter().filter(|(_, r)| r.is_empty()).collect();
        assert!(unresolved.is_empty(), "jobs that never resolved: {unresolved:?}");
        assert_eq!(bodies.len(), 20, "server must receive 20 distinct message bodies, got {}", bodies.len());
        assert_eq!(txns.len(), 20, "server must receive 20 distinct txn ids, got {}", txns.len());

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        }).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    /// One user send that is Queued while the network is down, then the
    /// network returns and the sync loop's outbox flush runs: the server must
    /// see exactly one distinct transaction id, never a second copy.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn queued_send_then_flush_yields_one_server_event() {
        init_logging();
        let room_id_str = "!offline:localhost";
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_send(listener, truncation_sync_body(room_id_str), std::time::Duration::ZERO));
        let store = temp_store_dir("offline");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");
        let sync = move || tokio::task::spawn_blocking(move || {
            let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        });
        sync().await.unwrap();

        MOCK_SEND_DOWN.store(true, std::sync::atomic::Ordering::SeqCst);
        let sent = tokio::task::spawn_blocking(move || {
            let room_c = CString::new(room_id_str).unwrap();
            let json_c = CString::new(r#"{"body":"once-only","msgtype":"m.text"}"#).unwrap();
            let ptr = barechat_send_message(handle_addr as *mut BareChatClient, room_c.as_ptr(), json_c.as_ptr());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        }).await.unwrap();
        assert!(sent.contains("queued"), "send while down must be Queued, got {sent}");

        MOCK_SEND_DOWN.store(false, std::sync::atomic::Ordering::SeqCst);
        let mut extra_rounds = 0;
        for _ in 0..30 {
            // The background loop's own "we are online" tick.
            tokio::task::spawn_blocking(move || {
                let bc = unsafe { &mut *(handle_addr as *mut BareChatClient) };
                let c = bc.client.clone().unwrap();
                bc.rt.block_on(c.send_queue().set_enabled(true));
            }).await.unwrap();
            sync().await.unwrap();
            tokio::time::sleep(std::time::Duration::from_millis(1500)).await;
            if !MOCK_SEND_ACCEPTED.lock().unwrap().is_empty() {
                extra_rounds += 1;
                if extra_rounds >= 3 { break; }
            }
        }
        let ok_txns: Vec<String> = MOCK_SEND_ACCEPTED.lock().unwrap().iter()
            .filter(|(p, b)| p.contains("!offline") && b.contains("once-only"))
            .map(|(p, _)| p.rsplit('/').next().unwrap_or("").to_string()).collect();
        let mut distinct = ok_txns.clone();
        distinct.sort();
        distinct.dedup();
        eprintln!("[offline] puts={ok_txns:?}");
        assert_eq!(distinct.len(), 1, "one user send must use one transaction id, got {ok_txns:?}");
        assert_eq!(ok_txns.len(), 1, "one user send must be accepted by the server once, got {ok_txns:?}");

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        }).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    async fn run_slow_start_case_error(tag: &str, start: impl FnOnce(usize, &CStr, &CStr) -> i32) -> serde_json::Value {
        init_logging();
        let room_id_str = "!slowsend:localhost";
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_send(listener, truncation_sync_body(room_id_str), std::time::Duration::ZERO));
        let store = temp_store_dir(tag);
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");
        tokio::task::spawn_blocking(move || {
            let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        })
        .await
        .unwrap();
        let room_c = CString::new(room_id_str).unwrap();
        let op_c = CString::new(format!("{tag}:test")).unwrap();
        assert_eq!(start(handle_addr, room_c.as_c_str(), op_c.as_c_str()), 0);
        let mut polled = String::new();
        for _ in 0..100 {
            let s = unsafe {
                let ptr = barechat_job_poll(handle_addr as *mut BareChatClient, op_c.as_ptr());
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            if s != "{}" { polled = s; break; }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        let v: serde_json::Value = serde_json::from_str(&polled)
            .unwrap_or_else(|e| panic!("{tag}: job result must be JSON, got {polled:?}: {e}"));
        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        v
    }

    /// A new process that restores the session and reads the room list with no
    /// sync, in a room the user just sent a message to: `latest_event` must
    /// carry the body, sender and timestamp, not just `{"id": ...}`. The send
    /// is real (matrix-sdk's send queue against the mock). In this unencrypted
    /// mock room the restored value is already `Remote`, so this test is a
    /// restore regression guard only and passes without the `LocalHasBeenSent`
    /// fix; that fix is covered by
    /// `latest_event_of_own_sent_message_carries_body_sender_and_ts`.
    #[tokio::test(flavor = "multi_thread")]
    async fn restored_session_room_list_keeps_own_last_sent_message_preview() {
        init_logging();
        let room_id_str = "!restorepreview:localhost";
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_send(listener, truncation_sync_body(room_id_str), std::time::Duration::ZERO));
        let store = temp_store_dir("restore-preview");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");
        tokio::task::spawn_blocking(move || {
            let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        })
        .await
        .unwrap();
        let sent = tokio::task::spawn_blocking(move || {
            let room_c = CString::new(room_id_str).unwrap();
            let json_c = CString::new(r#"{"body":"restore me","msgtype":"m.text"}"#).unwrap();
            let ptr = barechat_send_message(handle_addr as *mut BareChatClient, room_c.as_ptr(), json_c.as_ptr());
            let s = unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string();
            unsafe { barechat_free_string(ptr) };
            s
        })
        .await
        .unwrap();
        assert!(sent.contains("$slowsent:localhost"), "send must be confirmed: {sent}");
        // Let the latest-events task record the sent event before the drop.
        tokio::time::sleep(std::time::Duration::from_millis(1500)).await;
        tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        })
        .await
        .unwrap();

        // New process stand-in: init again from the same store, NO sync.
        let handle2 = init_handle_at(&store, &hs_url).await;
        assert!(handle2 != 0, "second barechat_init must succeed");
        let rooms_json = tokio::task::spawn_blocking(move || {
            let ptr = barechat_get_rooms(handle2 as *const BareChatClient);
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        })
        .await
        .unwrap();
        let rooms: Vec<serde_json::Value> = serde_json::from_str(&rooms_json)
            .unwrap_or_else(|e| panic!("get_rooms must return a JSON array, got {rooms_json:?}: {e}"));
        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle2 as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();

        let room = rooms.iter().find(|r| r["id"] == room_id_str)
            .unwrap_or_else(|| panic!("room missing after restore: {rooms_json}"));
        let le = &room["latest_event"];
        assert_eq!(le["body"], "restore me", "latest_event after restore: {le}");
        assert_eq!(le["sender_id"], "@alice:localhost", "latest_event after restore: {le}");
        assert!(le["origin_server_ts"].as_u64().unwrap_or(0) > 0, "latest_event after restore: {le}");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn send_reaction_start_returns_before_slow_server_confirms() {
        let v = run_slow_start_case("send_reaction", |h, room, op| {
            let ev = CString::new("$evt1:localhost").unwrap();
            let key = CString::new("\u{1F44D}").unwrap();
            barechat_send_reaction_start(h as *mut BareChatClient, room.as_ptr(), ev.as_ptr(), key.as_ptr(), op.as_ptr())
        }).await;
        assert_eq!(v["ok"], true, "job result: {v}");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn send_edit_start_returns_before_slow_server_confirms() {
        let v = run_slow_start_case("send_edit", |h, room, op| {
            let ev = CString::new("$evt1:localhost").unwrap();
            let text = CString::new("edited").unwrap();
            let mt = CString::new("m.text").unwrap();
            let empty = CString::new("").unwrap();
            barechat_send_edit_start(h as *mut BareChatClient, room.as_ptr(), ev.as_ptr(), text.as_ptr(),
                mt.as_ptr(), empty.as_ptr(), empty.as_ptr(), op.as_ptr())
        }).await;
        assert_eq!(v["event_id"], "$slowsent:localhost", "job result: {v}");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn send_reply_start_returns_before_slow_server_confirms() {
        let v = run_slow_start_case("send_reply", |h, room, op| {
            let ev = CString::new("$evt1:localhost").unwrap();
            let text = CString::new("a reply").unwrap();
            let empty = CString::new("").unwrap();
            barechat_send_reply_start(h as *mut BareChatClient, room.as_ptr(), ev.as_ptr(), text.as_ptr(),
                empty.as_ptr(), op.as_ptr())
        }).await;
        assert_eq!(v["event_id"], "$slowsent:localhost", "job result: {v}");
    }

    /// Argument problems surface through the job with the blocking call's text.
    #[tokio::test(flavor = "multi_thread")]
    async fn send_edit_start_reports_bad_event_id_through_the_job() {
        let v = run_slow_start_case_error("send_edit_bad", |h, room, op| {
            let ev = CString::new("not-an-event-id").unwrap();
            let text = CString::new("x").unwrap();
            let mt = CString::new("m.text").unwrap();
            let empty = CString::new("").unwrap();
            barechat_send_edit_start(h as *mut BareChatClient, room.as_ptr(), ev.as_ptr(), text.as_ptr(),
                mt.as_ptr(), empty.as_ptr(), empty.as_ptr(), op.as_ptr())
        }).await;
        assert_eq!(v["error"], "invalid event_id", "job result: {v}");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn send_state_event_start_returns_before_slow_server_confirms() {
        let v = run_slow_start_case("send_state", |h, room, op| {
            let et = CString::new("im.barechat.test").unwrap();
            let sk = CString::new("k").unwrap();
            let cj = CString::new(r#"{"a":1}"#).unwrap();
            barechat_send_state_event_start(h as *mut BareChatClient, room.as_ptr(), et.as_ptr(), sk.as_ptr(), cj.as_ptr(), op.as_ptr())
        }).await;
        assert_eq!(v["event_id"], "$slowstate:localhost", "job result: {v}");
    }

    /// Argument problems surface through the job with the blocking call's text.
    #[tokio::test(flavor = "multi_thread")]
    async fn send_state_event_start_reports_bad_content_through_the_job() {
        let v = run_slow_start_case_error("send_state_bad", |h, room, op| {
            let et = CString::new("im.barechat.test").unwrap();
            let sk = CString::new("").unwrap();
            let cj = CString::new("[1]").unwrap();
            barechat_send_state_event_start(h as *mut BareChatClient, room.as_ptr(), et.as_ptr(), sk.as_ptr(), cj.as_ptr(), op.as_ptr())
        }).await;
        assert_eq!(v["error"], "content must be a JSON object", "job result: {v}");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn redact_start_returns_before_slow_server_confirms() {
        let v = run_slow_start_case("redact", |h, room, op| {
            let ev = CString::new("$evt1:localhost").unwrap();
            let reason = CString::new("spam").unwrap();
            barechat_redact_start(h as *mut BareChatClient, room.as_ptr(), ev.as_ptr(), reason.as_ptr(), op.as_ptr())
        }).await;
        assert_eq!(v["ok"], true, "job result: {v}");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn redact_start_reports_bad_event_id_through_the_job() {
        let v = run_slow_start_case_error("redact_bad", |h, room, op| {
            let ev = CString::new("nope").unwrap();
            let reason = CString::new("").unwrap();
            barechat_redact_start(h as *mut BareChatClient, room.as_ptr(), ev.as_ptr(), reason.as_ptr(), op.as_ptr())
        }).await;
        assert_eq!(v["error"], "invalid event id", "job result: {v}");
    }

    const MEDIA_PAYLOAD: &str = "BARECHAT-MEDIA-PAYLOAD-0123456789-ABCDEFGHIJKLMNOPQRSTUVWXYZ";

    /// The media start call must not hold the caller's buffer past its own
    /// return: the buffer is overwritten (as the Dart side frees it) right
    /// after `_start` returns, and the upload the mock receives must still
    /// carry the original bytes.
    #[tokio::test(flavor = "multi_thread")]
    async fn send_media_start_returns_before_slow_server_and_copies_the_buffer() {
        let _serial = MEDIA_UPLOAD_SERIAL.lock().await;
        MOCK_UPLOAD_BODIES.lock().unwrap().clear();
        // The upload and the send each take 4 s at the mock; the default 20 s
        // confirmation wait leaves too little room on a loaded host. A longer
        // wait still proves the job waits for the server's real answer.
        MEDIA_TEST_OVERRIDE.lock().unwrap().push(("send_media:test".to_string(), 90000, 0));
        let mut buf: Vec<u8> = MEDIA_PAYLOAD.as_bytes().to_vec();
        let buf_addr = buf.as_mut_ptr() as usize;
        let buf_len = buf.len();
        let v = run_slow_start_case("send_media", |h, room, op| {
            let mime = CString::new("application/octet-stream").unwrap();
            let fname = CString::new("p.bin").unwrap();
            let empty = CString::new("").unwrap();
            let info = CString::new("{}").unwrap();
            let rc = barechat_send_media_start(
                h as *mut BareChatClient, room.as_ptr(), buf_addr as *const u8, buf_len as i32,
                mime.as_ptr(), fname.as_ptr(), empty.as_ptr(), empty.as_ptr(), info.as_ptr(),
                std::ptr::null(), 0, empty.as_ptr(), op.as_ptr(),
            );
            // The caller's buffer is gone the moment start returns.
            buf.iter_mut().for_each(|b| *b = b'X');
            rc
        }).await;
        assert_eq!(v["event_id"], "$slowsent:localhost", "job result: {v}");
        let bodies = MOCK_UPLOAD_BODIES.lock().unwrap().clone();
        assert_eq!(bodies.len(), 1, "exactly one upload expected, got {}", bodies.len());
        assert_eq!(bodies[0], MEDIA_PAYLOAD, "upload carried the wrong bytes (caller buffer was read after start returned?)");
    }

    /// Both media tests share the mock's global upload log.
    static MEDIA_UPLOAD_SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

    /// The media job's idle bound starts after its setup, not before it. The
    /// idle bound is 4 s, the setup takes 5 s; the server answers 6 s after
    /// the request and nothing moves meanwhile, so the job is still `queued`,
    /// but only once 4 s of silence have passed AFTER the setup: not before 9 s
    /// from the start. A bound started before the setup would answer at about
    /// 5 s. Host stalls only lengthen the job, so the lower bound is
    /// load-independent.
    #[tokio::test(flavor = "multi_thread")]
    async fn media_job_idle_bound_starts_after_setup() {
        let _serial = MEDIA_UPLOAD_SERIAL.lock().await;
        MEDIA_TEST_OVERRIDE.lock().unwrap().push(("send_media_bound:test".to_string(), 4000, 5000));
        let v = run_slow_start_case_timed("send_media_bound", std::time::Duration::from_secs(6), std::time::Duration::from_millis(5000), |h, room, op| {
            let mime = CString::new("application/octet-stream").unwrap();
            let fname = CString::new("p.bin").unwrap();
            let empty = CString::new("").unwrap();
            let info = CString::new("{}").unwrap();
            let data = b"abc";
            barechat_send_media_start(
                h as *mut BareChatClient, room.as_ptr(), data.as_ptr(), 3,
                mime.as_ptr(), fname.as_ptr(), empty.as_ptr(), empty.as_ptr(), info.as_ptr(),
                std::ptr::null(), 0, empty.as_ptr(), op.as_ptr(),
            )
        }).await;
        let (v, took, _timer) = v;
        assert_eq!(v["queued"], true, "a silent send after the setup is still queued: {v}");
        assert!(took >= std::time::Duration::from_secs(9),
            "queued after {took:?}: the 5 s setup was counted into the 4 s idle bound");
    }

    /// Deterministic for any load: the setup's end instant is taken inside the
    /// setup itself, and the budget must still hold its whole idle bound there.
    /// A bound started before the setup would have lost the setup's 300 ms.
    #[tokio::test]
    async fn media_wait_begin_starts_bound_after_setup() {
        let idle = Duration::from_millis(100);
        let (setup_end, b, took) = media_wait_begin(idle, Duration::from_millis(50), async {
            tokio::time::sleep(Duration::from_millis(300)).await;
            tokio::time::Instant::now()
        }).await;
        assert!(took >= Duration::from_millis(350), "setup took {took:?}");
        assert!(b.remaining(setup_end) >= idle, "the bound was started before the setup ended");
    }

    /// The foreground media send must wake a send queue the SDK stopped after a
    /// recoverable send error: enable_send_queue is the same resume the outbox
    /// and console retries use, and it runs before the idle wait. A queue left
    /// disabled stays asleep, so the event remains queued with no progress even
    /// after the upload; the wake re-enables it before the wait. The mock room is
    /// unencrypted, so the e2ee device refresh is a no-op and only the one
    /// `set_enabled(true)` reaches the global queue. One-shot sync (no background
    /// resume loop) keeps the wake attributable to the media path itself.
    /// With the queue woken and a server that answers at once, the send makes
    /// real progress, so the outcome is Sent (event_id) — not Queued.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn media_foreground_send_wakes_a_stopped_send_queue() {
        let _serial = MEDIA_UPLOAD_SERIAL.lock().await;
        init_logging();
        let room_id_str = "!mediawake:localhost";
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let server = tokio::spawn(serve_mock_slow_send(
            listener,
            truncation_sync_body(room_id_str),
            std::time::Duration::ZERO,
        ));
        let store = temp_store_dir("mediawake");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");

        let sync = move || {
            tokio::task::spawn_blocking(move || {
                let ptr = barechat_sync(handle_addr as *mut BareChatClient, std::ptr::null());
                unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
            })
        };
        sync().await.unwrap();

        // The SDK disables the whole send queue on a recoverable send error;
        // reproduce that stopped state before the foreground media send.
        tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(handle_addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            bc.rt.block_on(c.send_queue().set_enabled(false));
        })
        .await
        .unwrap();

        // Short idle bound, no artificial setup pause; the wake runs before the wait.
        MEDIA_TEST_OVERRIDE
            .lock()
            .unwrap()
            .push(("send_media_wake:test".to_string(), 8000, 0));
        let room_c = CString::new(room_id_str).unwrap();
        let op_c = CString::new("send_media_wake:test").unwrap();
        let mime = CString::new("application/octet-stream").unwrap();
        let fname = CString::new("p.bin").unwrap();
        let empty = CString::new("").unwrap();
        let info = CString::new("{}").unwrap();
        let data = b"abc";
        let rc = barechat_send_media_start(
            handle_addr as *mut BareChatClient,
            room_c.as_ptr(),
            data.as_ptr(),
            3,
            mime.as_ptr(),
            fname.as_ptr(),
            empty.as_ptr(),
            empty.as_ptr(),
            info.as_ptr(),
            std::ptr::null(),
            0,
            empty.as_ptr(),
            op_c.as_ptr(),
        );
        assert_eq!(rc, 0, "media start must accept the send");

        // The wake happens before the idle wait, so by the time the job answers
        // the queue has been resumed. Poll to a terminal JSON result.
        let mut polled = String::new();
        for _ in 0..200 {
            let s = unsafe {
                let ptr = barechat_job_poll(handle_addr as *mut BareChatClient, op_c.as_ptr());
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            if s != "{}" && !s.is_empty() {
                polled = s;
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        assert!(!polled.is_empty(), "media job must answer, poll stayed at {{}}");
        let v: serde_json::Value =
            serde_json::from_str(&polled).unwrap_or_else(|e| panic!("job result must be JSON, got {polled:?}: {e}"));
        // The queue was woken before the wait and the mock answers at once, so
        // the send makes real progress and must be Sent; Queued is only for a
        // real no-progress window >= MEDIA_SEND_WAIT.
        assert!(
            v.get("event_id").is_some(),
            "woken queue with a responsive server must end Sent, not Queued: {v}"
        );
        assert!(
            v.get("queued").is_none(),
            "Queued means no progress for the idle bound; this send had progress: {v}"
        );

        // The foreground media path re-enabled the queue the test stopped.
        let enabled = tokio::task::spawn_blocking(move || {
            let bc = unsafe { &*(handle_addr as *mut BareChatClient) };
            let c = bc.client.clone().expect("client handle");
            let rid = ruma::RoomId::parse(room_id_str).expect("valid room id");
            let room = c.get_room(&rid).expect("synced room is known to the client");
            room.send_queue().is_enabled()
        })
        .await
        .unwrap();
        assert!(
            enabled,
            "foreground media send must wake a stopped send queue before the idle wait"
        );

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    /// barechat_sync_start (background loop path): room JSON must carry
    /// `limited` and `prev_batch` too — b952215 patched both call sites.
    #[tokio::test(flavor = "multi_thread")]
    async fn barechat_sync_start_emits_limited_and_prev_batch() {
        init_logging();
        let room_id_str = "!truncroombg:localhost";
        let sync_body = truncation_sync_body(room_id_str);

        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let addr = listener.local_addr().expect("local_addr");
        let hs_url = format!("http://{addr}");
        let server = tokio::spawn(serve_mock(listener, sync_body));

        let store = temp_store_dir("sync-start");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");

        // barechat_sync_start launches a background tokio task on the
        // handle's own runtime; it returns immediately (0 = started).
        let addr_for_start = handle_addr;
        let start_rc = tokio::task::spawn_blocking(move || {
            barechat_sync_start(addr_for_start as *mut BareChatClient, std::ptr::null())
        })
        .await
        .unwrap();
        assert_eq!(start_rc, 0, "barechat_sync_start should start successfully");

        // Poll barechat_sync_poll until the first sync tick lands or we time
        // out. barechat_sync_poll does NOT use the runtime (it reads the
        // SyncState Mutex directly), so no spawn_blocking is needed for it.
        let handle = handle_addr as *mut BareChatClient;
        let mut polled: Option<String> = None;
        // The loop ends at the first result, so a generous bound costs nothing
        // on a healthy host and keeps a heavily loaded one from failing the
        // test on scheduling delay alone.
        for _ in 0..300 {
            let poll_result = unsafe {
                let ptr = barechat_sync_poll(handle);
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            if poll_result.as_str() != "{}" && !poll_result.is_empty() {
                polled = Some(poll_result);
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }

        let rooms = parse_rooms(
            polled.as_deref().expect("barechat_sync_poll must return a sync result"),
        );
        assert!(!rooms.is_empty(), "at least one joined room in sync response");
        assert_eq!(
            rooms[0]["limited"],
            serde_json::Value::Bool(true),
            "barechat_sync_start must emit limited=true (b952215)"
        );
        assert_eq!(
            rooms[0]["prev_batch"],
            serde_json::Value::String("prev_batch_token_123".to_string()),
            "barechat_sync_start must emit prev_batch token (b952215)"
        );

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    /// A `LocalHasBeenSent` latest-event value (what a restored store holds for
    /// the user's own just-sent message) must still give body, sender and ts.
    #[test]
    fn latest_event_of_own_sent_message_carries_body_sender_and_ts() {
        use matrix_sdk_base::latest_event::LocalLatestEventValue;
        use matrix_sdk_base::store::SerializableEventContent;
        use ruma::events::room::message::RoomMessageEventContent;
        use ruma::events::AnyMessageLikeEventContent;
        let content = SerializableEventContent::new(&AnyMessageLikeEventContent::RoomMessage(
            RoomMessageEventContent::text_plain("sent from before restart"))).unwrap();
        let value = LatestEventValue::LocalHasBeenSent {
            event_id: ruma::EventId::parse("$sent1:localhost").unwrap(),
            value: LocalLatestEventValue {
                timestamp: ruma::MilliSecondsSinceUnixEpoch(1_700_000_000_123u64.try_into().unwrap()),
                content,
            },
        };
        let v = latest_event_value_to_json(&value, "@alice:localhost");
        assert_eq!(v["id"], "$sent1:localhost");
        assert_eq!(v["body"], "sent from before restart", "latest_event: {v}");
        assert_eq!(v["sender_id"], "@alice:localhost", "latest_event: {v}");
        assert_eq!(v["origin_server_ts"], 1_700_000_000_123u64, "latest_event: {v}");
        assert_eq!(v["event_type"], "m.room.message", "latest_event: {v}");
    }

    // START_CHAT_PREVIEW_FALLBACK_TEST
    // purpose: Pin what the one-shot sync (`barechat_sync`) puts into a room's
    //   chat-list preview when matrix-sdk's cached `latest_event` is empty:
    //   the fallback substitutes the timeline delta's last event. A trailing
    //   reaction must not replace the message it annotates, while an edit's
    //   text may still stand for that message.
    // END_CHAT_PREVIEW_FALLBACK_TEST

    /// Canned `/sync` body for a joined, encrypted room whose timeline is
    /// exactly `timeline_events` — the delta the preview fallback reads.
    fn preview_sync_body(room_id: &str, timeline_events: serde_json::Value) -> Arc<str> {
        serde_json::json!({
            "next_batch": "s_preview_1",
            "rooms": {
                "join": {
                    room_id: {
                        "timeline": { "events": timeline_events },
                        "state": {
                            "events": [
                                {
                                    "content": {"name":"Preview Test Room"},
                                    "event_id": "$pstate1:localhost",
                                    "origin_server_ts": 1_700_000_000_000i64,
                                    "sender": "@alice:localhost",
                                    "state_key": "",
                                    "type": "m.room.name",
                                },
                                {
                                    "content": {"algorithm":"m.megolm.v1.aes-sha2"},
                                    "event_id": "$penc1:localhost",
                                    "origin_server_ts": 1_700_000_000_000i64,
                                    "sender": "@alice:localhost",
                                    "state_key": "",
                                    "type": "m.room.encryption",
                                },
                                {
                                    "content": {"membership":"join"},
                                    "event_id": "$pmember1:localhost",
                                    "origin_server_ts": 1_700_000_000_000i64,
                                    "sender": "@alice:localhost",
                                    "state_key": "@alice:localhost",
                                    "type": "m.room.member",
                                }
                            ]
                        }
                    }
                }
            }
        })
        .to_string()
        .into()
    }

    fn preview_message() -> serde_json::Value {
        serde_json::json!({
            "content": {"msgtype":"m.text","body":"encrypted hello"},
            "event_id": "$pmsg1:localhost",
            "origin_server_ts": 1_700_000_000_000i64,
            "sender": "@bob:localhost",
            "type": "m.room.message",
        })
    }

    fn preview_reaction() -> serde_json::Value {
        serde_json::json!({
            "content": {"m.relates_to": {
                "rel_type": "m.annotation",
                "event_id": "$pmsg1:localhost",
                "key": "👍"
            }},
            "event_id": "$preact1:localhost",
            "origin_server_ts": 1_700_000_000_001i64,
            "sender": "@alice:localhost",
            "type": "m.reaction",
        })
    }

    fn preview_edit() -> serde_json::Value {
        serde_json::json!({
            "content": {
                "msgtype": "m.text",
                "body": "edited hello",
                "m.relates_to": {"rel_type":"m.replace","event_id":"$pmsg1:localhost"}
            },
            "event_id": "$pedit1:localhost",
            "origin_server_ts": 1_700_000_000_001i64,
            "sender": "@bob:localhost",
            "type": "m.room.message",
        })
    }

    /// Run one `barechat_sync` against a mock homeserver serving `sync_body`
    /// and return the parsed room objects it emitted.
    async fn run_one_shot_sync(tag: &str, sync_body: Arc<str>) -> Vec<serde_json::Value> {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let addr = listener.local_addr().expect("local_addr");
        let hs_url = format!("http://{addr}");
        let server = tokio::spawn(serve_mock(listener, sync_body));

        let store = temp_store_dir(tag);
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");

        let result = tokio::task::spawn_blocking(move || {
            let bc = handle_addr as *mut BareChatClient;
            let ptr = barechat_sync(bc, std::ptr::null());
            unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
        })
        .await
        .unwrap();

        let _ = tokio::task::spawn_blocking(move || {
            barechat_destroy(handle_addr as *mut BareChatClient);
        })
        .await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        parse_rooms(&result)
    }

    // covers: REQ-CHAT-058
    /// Opening a thread must send a receipt that NAMES the thread. The mock
    /// homeserver records the request the real FFI call put on the wire.
    #[tokio::test(flavor = "multi_thread")]
    async fn mark_thread_read_sends_a_threaded_read_receipt() {
        init_logging();
        let room_id = "!threadrcpt:localhost";
        let sync_body = preview_sync_body(room_id, serde_json::json!([preview_message()]));
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let addr = listener.local_addr().expect("local_addr");
        let server = tokio::spawn(serve_mock_slow_send(listener, sync_body, std::time::Duration::ZERO));
        let store = temp_store_dir("thread-receipt");
        let handle_addr = init_handle_at(&store, &format!("http://{addr}")).await;
        assert!(handle_addr != 0, "barechat_init must succeed");

        let code = tokio::task::spawn_blocking(move || {
            let bc = handle_addr as *mut BareChatClient;
            let _ = barechat_sync(bc, std::ptr::null());
            let room = std::ffi::CString::new(room_id).unwrap();
            let thread = std::ffi::CString::new("$troot:localhost").unwrap();
            let eid = std::ffi::CString::new("$treply:localhost").unwrap();
            let rc = barechat_mark_thread_read(bc as *mut std::ffi::c_void, room.as_ptr(), thread.as_ptr(), eid.as_ptr());
            barechat_destroy(bc);
            rc
        })
        .await
        .unwrap();
        server.abort();
        let _ = std::fs::remove_dir_all(&store);
        assert_eq!(code, 0, "barechat_mark_thread_read must succeed");

        let posts = MOCK_RECEIPT_POSTS.lock().unwrap().clone();
        let mine: Vec<_> = posts.iter().filter(|(p, _)| p.contains("threadrcpt")).collect();
        assert_eq!(mine.len(), 1, "exactly one receipt request expected, got {mine:?}");
        assert!(mine[0].0.contains("/receipt/m.read/"), "{}", mine[0].0);
        assert!(mine[0].0.contains("treply"), "{}", mine[0].0);
        let body: serde_json::Value = serde_json::from_str(&mine[0].1).unwrap();
        assert_eq!(body["thread_id"], serde_json::json!("$troot:localhost"), "body: {}", mine[0].1);
    }

    /// With matrix-sdk's cached `latest_event` empty (a fresh sync), the last
    /// timeline message becomes the room's preview — the intended fallback.
    #[tokio::test(flavor = "multi_thread")]
    async fn encrypted_room_preview_uses_last_message_when_latest_event_is_empty() {
        let room_id = "!previewplain:localhost";
        let body = preview_sync_body(room_id, serde_json::json!([preview_message()]));
        let rooms = run_one_shot_sync("preview-plain", body).await;

        assert_eq!(rooms.len(), 1, "one joined room expected");
        assert_eq!(rooms[0]["is_encrypted"], serde_json::json!(true), "{:?}", rooms[0]);
        assert_eq!(
            rooms[0]["latest_event"]["id"], "$pmsg1:localhost",
            "an empty cached latest_event must fall back to the delta's message"
        );
        assert_eq!(rooms[0]["latest_event"]["event_type"], "m.room.message");
    }

    /// The delta's last event is a reaction: the preview must still name the
    /// message the reaction annotates, not the reaction's empty body.
    #[tokio::test(flavor = "multi_thread")]
    async fn encrypted_room_preview_does_not_take_a_trailing_reaction() {
        let room_id = "!previewreact:localhost";
        let body = preview_sync_body(
            room_id,
            serde_json::json!([preview_message(), preview_reaction()]),
        );
        let rooms = run_one_shot_sync("preview-reaction", body).await;

        assert_eq!(rooms.len(), 1, "one joined room expected");
        assert_eq!(
            rooms[0]["latest_event"]["id"], "$pmsg1:localhost",
            "a trailing reaction must not replace the message it annotates in the chat-list preview"
        );
        assert_eq!(
            rooms[0]["latest_event"]["event_type"], "m.room.message",
            "the preview of a room whose last event is a reaction must stay a message"
        );
    }

    /// The delta's last event is an edit: its text is a message body, so the
    /// preview may carry the edited text (this is the path that already works).
    #[tokio::test(flavor = "multi_thread")]
    async fn encrypted_room_preview_edit_keeps_the_message_text() {
        let room_id = "!previewedit:localhost";
        let body = preview_sync_body(
            room_id,
            serde_json::json!([preview_message(), preview_edit()]),
        );
        let rooms = run_one_shot_sync("preview-edit", body).await;

        assert_eq!(rooms.len(), 1, "one joined room expected");
        assert_eq!(rooms[0]["latest_event"]["event_type"], "m.room.message");
        assert_eq!(rooms[0]["latest_event"]["body"], "edited hello");
    }

    /// A reaction sent in an encrypted room by one OlmMachine and decrypted by a
    /// second, independent one (keys moved through export/import between the two
    /// stores) must reach the JSON the Dart side reads with its annotation intact:
    /// event type, event id, and content.m.relates_to {rel_type, event_id, key}.
    #[tokio::test(flavor = "multi_thread")]
    async fn decrypted_peer_reaction_keeps_its_annotation_in_timeline_json() {
        use matrix_sdk_crypto::{OlmMachine, TrustRequirement, DecryptionSettings};
        let alice_id = ruma::user_id!("@alice:localhost");
        let bob_id = ruma::user_id!("@bob:localhost");
        let room_id = ruma::room_id!("!encreact:localhost");
        let alice = OlmMachine::new(alice_id, ruma::device_id!("ALICEDEV")).await;
        let bob = OlmMachine::new(bob_id, ruma::device_id!("BOBDEV")).await;

        alice
            .share_room_key(room_id, std::iter::once(alice_id), matrix_sdk_crypto::olm::EncryptionSettings::default())
            .await
            .unwrap();
        let keys = alice.store().export_room_keys(|_| true).await.unwrap();
        assert!(!keys.is_empty(), "alice must hold the megolm session she just made");
        bob.store().import_exported_room_keys(keys, |_, _| {}).await.unwrap();

        let content = serde_json::json!({"m.relates_to": {
            "rel_type": "m.annotation", "event_id": "$target:localhost", "key": "\u{1F44D}"}});
        let raw_content = ruma::serde::Raw::new(&content).unwrap().cast_unchecked();
        let enc = alice.encrypt_room_event_raw(room_id, "m.reaction", &raw_content).await.unwrap();
        let wire = serde_json::json!({
            "type": "m.room.encrypted", "event_id": "$react:localhost",
            "sender": alice_id, "origin_server_ts": 1_700_000_000_000u64,
            "content": enc.content,
        });
        let raw_enc: ruma::serde::Raw<matrix_sdk_crypto::types::events::room::encrypted::EncryptedEvent> =
            ruma::serde::Raw::new(&wire).unwrap().cast_unchecked();
        let dec = bob
            .decrypt_room_event(
                &raw_enc,
                room_id,
                &DecryptionSettings { sender_device_trust_requirement: TrustRequirement::Untrusted },
            )
            .await
            .expect("bob decrypts alice's reaction");
        let ev = matrix_sdk_common::deserialized_responses::TimelineEvent::from_decrypted(dec, None);
        let j = timeline_event_to_json(&ev).expect("json");
        assert_eq!(j["event_type"], "m.reaction");
        assert_eq!(j["id"], "$react:localhost");
        assert_eq!(j["sender_id"], "@alice:localhost");
        assert_eq!(j["content"]["m.relates_to"]["rel_type"], "m.annotation");
        assert_eq!(j["content"]["m.relates_to"]["event_id"], "$target:localhost");
        assert_eq!(j["content"]["m.relates_to"]["key"], "\u{1F44D}");
        assert_eq!(j["redacted"], false);
        assert_eq!(j["was_encrypted"], true, "a decrypted event says so: {j}");
    }

    #[test]
    fn utd_reason_label_maps_each_sdk_reason() {
        use matrix_sdk_common::deserialized_responses::{UnableToDecryptReason as R, UnableToDecryptInfo, TimelineEvent, VerificationLevel};
        use matrix_sdk_common::deserialized_responses::WithheldCode;
        let raw = || ruma::serde::Raw::from_json_string(r#"{"type":"m.room.encrypted","event_id":"$u:localhost","sender":"@a:localhost","origin_server_ts":1,"content":{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"x"}}"#.to_owned()).unwrap();
        let cases: Vec<(R, &str)> = vec![
            (R::MissingMegolmSession { withheld_code: None }, "waiting"),
            (R::UnknownMegolmMessageIndex, "waiting"),
            (R::MissingMegolmSession { withheld_code: Some(WithheldCode::Unverified) }, "unavailable"),
            (R::MissingMegolmSession { withheld_code: Some(WithheldCode::Unauthorised) }, "unavailable"),
            (R::SenderIdentityNotTrusted(VerificationLevel::UnsignedDevice), "unavailable"),
            (R::MegolmDecryptionFailure, "unknown"),
            (R::MalformedEncryptedEvent, "unknown"),
            (R::Unknown, "unknown"),
        ];
        for (reason, want) in cases {
            let ev = TimelineEvent::from_utd(raw(), UnableToDecryptInfo { session_id: None, reason: reason.clone() });
            let j = timeline_event_to_json(&ev).expect("json");
            assert_eq!(j["utd_reason"], want, "reason {reason:?}");
            assert_eq!(j["event_type"], "m.room.encrypted");
        }
    }

    /// Waits until the redecryptor has queued a resolved event for the next
    /// sync to deliver. The 60s bound only guards against a hang; when it runs
    /// out the caller's own assertion reports the missing redelivery.
    async fn wait_for_redecrypted(handle_addr: usize) {
        let buf = unsafe { &*(handle_addr as *const BareChatClient) }.redecrypted.clone();
        let guard = std::time::Instant::now();
        while buf.lock().unwrap().is_empty() && guard.elapsed() < std::time::Duration::from_secs(60) {
            tokio::time::sleep(std::time::Duration::from_millis(20)).await;
        }
    }

    /// Shared setup: bob's megolm session encrypts a reaction; the client (alice,
    /// device SYNCDEVICE) first syncs it WITHOUT the key (UTD), then receives the
    /// key (imported into its OlmMachine, as a late to-device room key would be),
    /// then syncs again. `second_repeats_event` makes the second sync carry the
    /// same event again (the control: delivery by a fresh sync) instead of an
    /// empty timeline. Returns (first sync event types, second sync new_events).
    async fn utd_then_key_then_sync(second_repeats_event: bool) -> (Vec<String>, Vec<serde_json::Value>) {
        // the override static is process-wide: run the two users one at a time
        use matrix_sdk_crypto::OlmMachine;
        let bob_id = ruma::user_id!("@bob:localhost");
        let room_id = ruma::room_id!("!utdreact:localhost");
        let bob = OlmMachine::new(bob_id, ruma::device_id!("BOBDEV")).await;
        bob.share_room_key(room_id, std::iter::once(bob_id), matrix_sdk_crypto::olm::EncryptionSettings::default())
            .await
            .unwrap();
        let keys = bob.store().export_room_keys(|_| true).await.unwrap();
        let content = serde_json::json!({"m.relates_to": {
            "rel_type": "m.annotation", "event_id": "$target:localhost", "key": "\u{1F44D}"}});
        let raw_content = ruma::serde::Raw::new(&content).unwrap().cast_unchecked();
        let enc = bob.encrypt_room_event_raw(room_id, "m.reaction", &raw_content).await.unwrap();
        let wire = serde_json::json!({
            "type": "m.room.encrypted", "event_id": "$react:localhost",
            "sender": bob_id, "origin_server_ts": 1_700_000_000_000u64,
            "content": enc.content,
        });
        let first = preview_sync_body(room_id.as_str(), serde_json::json!([wire.clone()]));
        let second: Arc<str> = serde_json::json!({
            "next_batch": "s_utd_2",
            "rooms": {"join": {room_id.as_str(): {
                "timeline": {"events": if second_repeats_event { serde_json::json!([wire]) } else { serde_json::json!([]) }}
            }}}
        })
        .to_string()
        .into();
        // first body's next_batch must be the token the override keys on
        let first: Arc<str> = first.replace("s_preview_1", "s_utd_1").into();

        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve_mock_two_syncs(listener, first, second));
        let store = temp_store_dir("utd-reaction");
        let handle_addr = init_handle_at(&store, &hs_url).await;
        assert!(handle_addr != 0, "barechat_init must succeed");

        let sync = move |since: Option<&'static str>| async move {
            tokio::task::spawn_blocking(move || {
                let bc = handle_addr as *mut BareChatClient;
                let c = since.map(|s| CString::new(s).unwrap());
                let ptr = barechat_sync(bc, c.as_ref().map_or(std::ptr::null(), |c| c.as_ptr()));
                unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
            })
            .await
            .unwrap()
        };
        let r1 = parse_rooms(&sync(None).await);
        let first_types: Vec<String> = r1[0]["new_events"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["event_type"].as_str().unwrap_or("").to_string())
            .collect();

        // the late room key arrives
        let client = unsafe { &*(handle_addr as *const BareChatClient) }.client.clone().unwrap();
        {
            let guard = client.olm_machine().await;
            let m = guard.as_ref().expect("olm machine");
            m.store().import_exported_room_keys(keys, |_, _| {}).await.unwrap();
        }
        if !second_repeats_event {
            // Wait for the redecryptor's report to land in the buffer the next
            // sync drains (an event, not a delay); the bound is a hang guard.
            wait_for_redecrypted(handle_addr).await;
        }

        let rooms2 = parse_rooms(&sync(Some("s_utd_1")).await);
        let new2 = rooms2
            .iter()
            .find(|r| r["id"] == room_id.as_str() || r["room_id"] == room_id.as_str())
            .map(|r| r["new_events"].as_array().cloned().unwrap_or_default())
            .unwrap_or_default();

        let _ = tokio::task::spawn_blocking(move || barechat_destroy(handle_addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        (first_types, new2)
    }

    /// Control (must be GREEN): when the second sync carries the event again,
    /// the now-keyed client decrypts it and new_events holds the reaction. This
    /// proves the instrument can see a decrypted reaction at all.
    #[tokio::test(flavor = "multi_thread")]
    async fn utd_control_fresh_sync_after_key_delivers_decrypted_reaction() {
        let (first, second) = utd_then_key_then_sync(true).await;
        assert_eq!(first, vec!["m.room.encrypted".to_string()], "first sync must be UTD: {first:?}");
        assert!(
            second.iter().any(|e| e["event_type"] == "m.reaction" && e["content"]["m.relates_to"]["key"] == "\u{1F44D}"),
            "control: {second:?}"
        );
    }

    /// RED on current code: the key arrives after the UTD sync and the next sync
    /// has no new timeline events. Nothing re-delivers the now-decryptable
    /// reaction, so the chat never learns of it.
    #[tokio::test(flavor = "multi_thread")]
    async fn utd_reaction_is_redelivered_once_its_key_arrives() {
        let (first, second) = utd_then_key_then_sync(false).await;
        assert_eq!(first, vec!["m.room.encrypted".to_string()], "first sync must be UTD: {first:?}");
        assert!(
            second.iter().any(|e| e["event_type"] == "m.reaction"),
            "no re-delivery of the decrypted reaction after its key arrived; second sync new_events = {second:?}"
        );
    }

    /// RED before the fix: same scenario as above, but the client got its
    /// session from a FRESH LOGIN (barechat_login + barechat_auth_poll), not a
    /// restore. make_client used to subscribe the event cache before login, so
    /// the SDK redecryptor found no OlmMachine and shut down for good.
    #[tokio::test(flavor = "multi_thread")]
    async fn utd_reaction_is_redelivered_after_fresh_login() {
        use matrix_sdk_crypto::OlmMachine;
        let bob_id = ruma::user_id!("@bob:localhost");
        let room_id = ruma::room_id!("!utdfresh:localhost");
        let bob = OlmMachine::new(bob_id, ruma::device_id!("BOBDEV")).await;
        bob.share_room_key(room_id, std::iter::once(bob_id), matrix_sdk_crypto::olm::EncryptionSettings::default())
            .await
            .unwrap();
        let keys = bob.store().export_room_keys(|_| true).await.unwrap();
        let content = serde_json::json!({"m.relates_to": {
            "rel_type": "m.annotation", "event_id": "$target:localhost", "key": "\u{1F44D}"}});
        let raw_content = ruma::serde::Raw::new(&content).unwrap().cast_unchecked();
        let enc = bob.encrypt_room_event_raw(room_id, "m.reaction", &raw_content).await.unwrap();
        let wire = serde_json::json!({
            "type": "m.room.encrypted", "event_id": "$react:localhost",
            "sender": bob_id, "origin_server_ts": 1_700_000_000_000u64,
            "content": enc.content,
        });
        let first: Arc<str> = preview_sync_body(room_id.as_str(), serde_json::json!([wire]))
            .replace("s_preview_1", "s_utd_1")
            .into();
        let second: Arc<str> = serde_json::json!({
            "next_batch": "s_utd_2",
            "rooms": {"join": {room_id.as_str(): {"timeline": {"events": []}}}}
        })
        .to_string()
        .into();

        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock hs");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve_mock_two_syncs(listener, first, second));
        let store = temp_store_dir("utd-fresh-login");

        // barechat_init on an empty store: no saved session, so no restore
        let store_c = store.clone();
        let handle_addr = tokio::task::spawn_blocking(move || {
            let db_c = CString::new(store_c.as_str()).unwrap();
            barechat_init(db_c.as_ptr(), std::ptr::null()) as usize
        })
        .await
        .unwrap();
        assert!(handle_addr != 0, "barechat_init must succeed");
        let hs = hs_url.clone();
        let login_rc = tokio::task::spawn_blocking(move || {
            let bc = handle_addr as *mut BareChatClient;
            let (h, u, p) = (CString::new(hs).unwrap(), CString::new("alice").unwrap(), CString::new("pw").unwrap());
            barechat_login(bc, h.as_ptr(), u.as_ptr(), p.as_ptr())
        })
        .await
        .unwrap();
        assert_eq!(login_rc, 0);
        let mut logged_in = false;
        // Ends at the first "ok"; the long bound only matters on a loaded host.
        for _ in 0..600 {
            let r = tokio::task::spawn_blocking(move || {
                let ptr = barechat_auth_poll(handle_addr as *mut BareChatClient);
                unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
            })
            .await
            .unwrap();
            if r.contains("\"ok\"") { logged_in = true; break; }
            assert!(!r.contains("error"), "login failed: {r}");
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }
        assert!(logged_in, "fresh login must complete");

        let sync = move |since: Option<&'static str>| async move {
            tokio::task::spawn_blocking(move || {
                let bc = handle_addr as *mut BareChatClient;
                let c = since.map(|s| CString::new(s).unwrap());
                let ptr = barechat_sync(bc, c.as_ref().map_or(std::ptr::null(), |c| c.as_ptr()));
                unsafe { CStr::from_ptr(ptr) }.to_string_lossy().to_string()
            })
            .await
            .unwrap()
        };
        let r1 = parse_rooms(&sync(None).await);
        let first_types: Vec<String> = r1[0]["new_events"]
            .as_array()
            .unwrap()
            .iter()
            .map(|e| e["event_type"].as_str().unwrap_or("").to_string())
            .collect();
        assert_eq!(first_types, vec!["m.room.encrypted".to_string()], "first sync must be UTD");

        let client = unsafe { &*(handle_addr as *const BareChatClient) }.client.clone().unwrap();
        {
            let guard = client.olm_machine().await;
            let m = guard.as_ref().expect("olm machine after login");
            m.store().import_exported_room_keys(keys, |_, _| {}).await.unwrap();
        }
        // Wait for the redecryptor's report to land in the buffer the next
        // sync drains (an event, not a delay); the bound is a hang guard.
        wait_for_redecrypted(handle_addr).await;
        let rooms2 = parse_rooms(&sync(Some("s_utd_1")).await);
        let new2 = rooms2
            .iter()
            .find(|r| r["id"] == room_id.as_str() || r["room_id"] == room_id.as_str())
            .map(|r| r["new_events"].as_array().cloned().unwrap_or_default())
            .unwrap_or_default();

        let _ = tokio::task::spawn_blocking(move || barechat_destroy(handle_addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        assert!(
            new2.iter().any(|e| e["event_type"] == "m.reaction"),
            "no re-delivery after fresh login; second sync new_events = {new2:?}"
        );
    }
}
