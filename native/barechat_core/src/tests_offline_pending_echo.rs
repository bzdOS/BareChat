// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// A file sent while the network is cut must show a pending item.
// The chat's items are two reads the app merges: the room's messages page
// (`barechat_get_messages_start`, here answered from the offline cache) and
// the pending list (`barechat_get_pending_sends`, the send queue's local
// echoes plus failed outbox rows). Dart merges them; the core side of the
// merge is the pending list, so the test asserts a media entry in it within
// 5 s of starting the send, with the room opened from the cache.
#[cfg(test)]
mod offline_pending_echo {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use serde_json::Value;
    use std::ffi::{CStr, CString};
    use std::sync::atomic::{AtomicU8, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ROOM: &str = "!offecho:localhost";
    const UP: u8 = 0;
    /// Requests are read and never answered.
    const HANG: u8 = 1;
    /// Connections are dropped at once (and the listener is gone).
    const CUT: u8 = 2;

    fn sync_body(enc: bool) -> String {
        let ev = |ty: &str, sk: Option<&str>, sender: &str, n: u32, c: Value| {
            let mut e = serde_json::json!({"type": ty, "sender": sender, "event_id": format!("$ev{n}:localhost"),
                "origin_server_ts": 1_700_000_000_000i64 + n as i64, "content": c});
            if let Some(s) = sk { e["state_key"] = s.into(); }
            e
        };
        let mut st = vec![
            ev("m.room.create", Some(""), "@alice:localhost", 1, serde_json::json!({"creator": "@alice:localhost", "room_version": "10"})),
            ev("m.room.member", Some("@alice:localhost"), "@alice:localhost", 2, serde_json::json!({"membership": "join"})),
        ];
        if enc {
            st.push(ev("m.room.member", Some("@bob:localhost"), "@bob:localhost", 5, serde_json::json!({"membership": "join"})));
            st.push(ev("m.room.encryption", Some(""), "@alice:localhost", 6, serde_json::json!({"algorithm": "m.megolm.v1.aes-sha2"})));
        }
        serde_json::json!({"next_batch": "s_off_1", "rooms": {"join": {ROOM: {
            "state": {"events": st},
            "timeline": {"limited": false, "events": [
                ev("m.room.message", None, "@alice:localhost", 3, serde_json::json!({"msgtype": "m.text", "body": "older one"})),
                ev("m.room.message", None, "@alice:localhost", 4, serde_json::json!({"msgtype": "m.text", "body": "newer one"})),
            ]},
        }}}}).to_string()
    }

    async fn serve(listener: TcpListener, mode: Arc<AtomicU8>, enc: bool) {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let mode = mode.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16384];
                let mut pending: Vec<u8> = Vec::new();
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
                    match mode.load(Ordering::SeqCst) {
                        HANG => { std::future::pending::<()>().await; }
                        CUT => return,
                        _ => {}
                    }
                    let mut it = head.lines().next().unwrap_or("").split_whitespace();
                    let method = it.next().unwrap_or("").to_string();
                    let path = it.next().unwrap_or("").to_string();
                    let mut status = "200 OK";
                    let body = if path.starts_with("/_matrix/client/v3/sync") { sync_body(enc) }
                    else if method == "PUT" && path.contains("/send/") { "{\"event_id\":\"$c:localhost\"}".to_string() }
                    else if path.contains("/_matrix/media/") && method == "POST" { "{\"content_uri\":\"mxc://localhost/abc\"}".to_string() }
                    else if (path.contains("/state/") || path.contains("/account_data/")) && method == "GET" {
                        status = "404 Not Found"; "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"nf\"}".to_string()
                    } else if path.contains("/keys/upload") { "{\"one_time_key_counts\":{}}".to_string() }
                    else if path.contains("/keys/query") { "{\"device_keys\":{}}".to_string() }
                    else if path.contains("/versions") { "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string() }
                    else { "{}".to_string() };
                    let resp = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}", body.len());
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    fn ffi_str(p: *mut c_char) -> String {
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
        barechat_free_string(p);
        s
    }

    async fn job(h: usize, op: &'static str) -> Value {
        for _ in 0..1000 {
            let v: Value = tokio::task::spawn_blocking(move || {
                let o = CString::new(op).unwrap();
                serde_json::from_str(&ffi_str(barechat_job_poll(h as *mut BareChatClient, o.as_ptr()))).unwrap_or(Value::Null)
            }).await.unwrap();
            if v.as_object().map(|o| !o.is_empty()).unwrap_or(false) { return v; }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        panic!("job {op} gave no result");
    }

    async fn pending(h: usize) -> Vec<Value> {
        tokio::task::spawn_blocking(move || {
            let r = CString::new(ROOM).unwrap();
            let v: Value = serde_json::from_str(&ffi_str(barechat_get_pending_sends(h as *mut BareChatClient, r.as_ptr()))).unwrap();
            v.as_array().cloned().unwrap_or_default()
        }).await.unwrap()
    }

    /// `net`: how the network is lost after the first sync (HANG or CUT).
    async fn run(net: u8, tag: &str, enc: bool) {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let mode = Arc::new(AtomicU8::new(UP));
        let server = tokio::spawn(serve(listener, mode.clone(), enc));
        let store = std::env::temp_dir().join(format!("bc_offecho_{tag}_{}",
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        save_session(&store, &hs_url, &MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "OFFECHODEV".into() },
            tokens: SessionTokens { access_token: "tok_off".to_owned(), refresh_token: None },
        }, None);
        let s = store.clone();
        let h = tokio::task::spawn_blocking(move || {
            let db = CString::new(s).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "init");
        tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(h as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            bc.rt.block_on(async {
                c.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))).await.expect("sync");
                // Let the event cache take the synced timeline.
                tokio::time::sleep(Duration::from_millis(500)).await;
            });
        }).await.unwrap();

        // The network goes away.
        mode.store(net, Ordering::SeqCst);
        if net == CUT { server.abort(); }

        // The chat is opened: the page must come from the offline cache.
        tokio::task::spawn_blocking(move || {
            let r = CString::new(ROOM).unwrap();
            let o = CString::new("messages").unwrap();
            let e = CString::new("").unwrap();
            assert_eq!(barechat_get_messages_start(h as *mut BareChatClient, r.as_ptr(), e.as_ptr(), 30, o.as_ptr()), 0);
        }).await.unwrap();
        let page = tokio::time::timeout(Duration::from_secs(110), job(h, "messages")).await.expect("page in time");
        assert_eq!(page["fromCache"], true, "precondition: chat opened from the offline cache: {page}");
        let bodies: Vec<String> = page["events"].as_array().map(|a| a.iter()
            .filter_map(|e| e["body"].as_str().map(str::to_owned)).collect()).unwrap_or_default();
        assert_eq!(bodies.first().map(String::as_str), Some("newer one"), "page is newest first: {page}");

        // A file is sent while the network is gone.
        let started = std::time::Instant::now();
        let rc = tokio::task::spawn_blocking(move || {
            let r = CString::new(ROOM).unwrap();
            let o = CString::new("send_media:off").unwrap();
            let name = CString::new("offline-file.bin").unwrap();
            let mime = CString::new("application/octet-stream").unwrap();
            let empty = CString::new("").unwrap();
            let info = CString::new("{}").unwrap();
            let data = b"offline-bytes";
            barechat_send_media_start(h as *mut BareChatClient, r.as_ptr(), data.as_ptr(), data.len() as i32,
                mime.as_ptr(), name.as_ptr(), empty.as_ptr(), empty.as_ptr(), info.as_ptr(),
                std::ptr::null(), 0, empty.as_ptr(), o.as_ptr())
        }).await.unwrap();
        assert_eq!(rc, 0);

        let mut seen: Option<Value> = None;
        let mut last = Vec::new();
        while started.elapsed() < Duration::from_secs(5) {
            last = pending(h).await;
            seen = last.iter().find(|e| e["kind"] == "media" && e["body"] == "offline-file.bin").cloned();
            if seen.is_some() { break; }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(h as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        assert!(seen.is_some(), "{tag}: no pending item for the file within 5 s of the send; pending list: {last:?}");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn cache_opened_chat_shows_pending_file_while_server_hangs() { run(HANG, "hang", false).await; }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn cache_opened_chat_shows_pending_file_while_server_refuses() { run(CUT, "cut", false).await; }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn encrypted_room_cache_opened_chat_shows_pending_file_while_server_hangs() { run(HANG, "ench", true).await; }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn encrypted_room_cache_opened_chat_shows_pending_file_while_server_refuses() { run(CUT, "encc", true).await; }

    /// A text send into a queue the SDK disabled (a recoverable error parked
    /// it) comes back as queued at once: a disabled queue processes nothing
    /// until the sync loop re-enables it, so waiting for the outcome could only
    /// run out the 20 s deadline. The request is durable and in the pending
    /// list under the same transaction id, which is what the bubble renders.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn text_send_into_disabled_queue_reports_queued_at_once() {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let mode = Arc::new(AtomicU8::new(UP));
        let server = tokio::spawn(serve(listener, mode.clone(), false));
        let store = std::env::temp_dir().join(format!("bc_offecho_dq_{}",
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        save_session(&store, &hs_url, &MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "OFFECHODEV".into() },
            tokens: SessionTokens { access_token: "tok_off".to_owned(), refresh_token: None },
        }, None);
        let s = store.clone();
        let h = tokio::task::spawn_blocking(move || {
            let db = CString::new(s).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "init");
        tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(h as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            bc.rt.block_on(async {
                c.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))).await.expect("sync");
                // The state the SDK leaves after a recoverable send error.
                let room = c.get_room(&RoomId::parse(ROOM).unwrap()).expect("room");
                room.send_queue().set_enabled(false);
            });
        }).await.unwrap();

        let started = std::time::Instant::now();
        let rc = tokio::task::spawn_blocking(move || {
            let r = CString::new(ROOM).unwrap();
            let j = CString::new(r#"{"msgtype":"m.text","body":"queued text"}"#).unwrap();
            let o = CString::new("send_text:dq").unwrap();
            barechat_send_message_start(h as *mut BareChatClient, r.as_ptr(), j.as_ptr(), o.as_ptr())
        }).await.unwrap();
        assert_eq!(rc, 0);

        let mut got = Value::Null;
        while started.elapsed() < Duration::from_secs(5) {
            got = tokio::task::spawn_blocking(move || {
                let o = CString::new("send_text:dq").unwrap();
                serde_json::from_str::<Value>(&ffi_str(barechat_job_poll(h as *mut BareChatClient, o.as_ptr())))
                    .unwrap_or(Value::Null)
            }).await.unwrap();
            if got.get("queued") == Some(&Value::Bool(true)) { break; }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        let txn = got["local_id"].as_str().unwrap_or_default().to_string();
        let list = pending(h).await;
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(h as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        assert_eq!(got["queued"], Value::Bool(true),
            "a send into a disabled queue must report queued within 5 s, not at the 20 s deadline: {got}");
        assert!(list.iter().any(|e| e["transaction_id"] == txn.as_str() && e["body"] == "queued text"),
            "the queued text is in the pending list under {txn}: {list:?}");
    }
}
