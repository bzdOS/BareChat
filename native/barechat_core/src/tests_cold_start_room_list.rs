// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// Module: tests_cold_start_room_list
// Purpose: the cold-start room list is read from the store and waits for no
//   server; what the server says about a space's children follows it.
// END_AI_HEADER

use super::*;

#[cfg(test)]
mod cold_start_room_list_tests {
    use super::*;
    use matrix_sdk::{authentication::matrix::MatrixSession, SessionMeta, SessionTokens};
    use std::ffi::{CStr, CString};
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;
    use std::time::{Duration, Instant};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const SPACE: &str = "!space:localhost";
    const SLOW: Duration = Duration::from_secs(5);

    fn state_ev(n: u32, ty: &str, key: &str, content: serde_json::Value) -> serde_json::Value {
        serde_json::json!({
            "type": ty, "state_key": key, "sender": "@alice:localhost", "room_id": SPACE,
            "event_id": format!("$c{n}"), "origin_server_ts": 1_700_000_000_000u64 + n as u64,
            "content": content,
        })
    }

    fn child(n: u32, id: &str) -> serde_json::Value {
        state_ev(n, "m.space.child", id, serde_json::json!({ "via": ["localhost"] }))
    }

    fn space_state() -> Vec<serde_json::Value> {
        vec![
            state_ev(1, "m.room.create", "", serde_json::json!({ "room_version": "10", "creator": "@alice:localhost", "type": "m.space" })),
            state_ev(2, "m.room.member", "@alice:localhost", serde_json::json!({ "membership": "join" })),
            child(3, "!one:localhost"),
        ]
    }

    /// `/state` answers at once with the synced children until `slow` is set;
    /// then it takes [`SLOW`] and lists one more child.
    async fn serve(listener: TcpListener, slow: Arc<AtomicBool>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let slow = slow.clone();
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
                        serde_json::json!({ "next_batch": "s1", "rooms": { "join": { SPACE: {
                            "state": { "events": space_state() },
                            "timeline": { "events": [], "limited": false },
                        } } } }).to_string()
                    } else if path.split('?').next().is_some_and(|p| p.ends_with("/state")) {
                        let mut events = space_state();
                        if slow.load(Ordering::SeqCst) {
                            tokio::time::sleep(SLOW).await;
                            events.push(child(4, "!two:localhost"));
                        }
                        serde_json::Value::Array(events).to_string()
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

    fn take(p: *mut std::os::raw::c_char) -> String {
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
        barechat_free_string(p);
        s
    }

    async fn call<T: Send + 'static>(f: impl FnOnce() -> T + Send + 'static) -> T {
        tokio::task::spawn_blocking(f).await.unwrap()
    }

    async fn start(store: &str) -> usize {
        let s = store.to_owned();
        let addr = call(move || {
            let db = CString::new(s).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await;
        assert!(addr != 0, "barechat_init must succeed");
        addr
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn saved_room_list_does_not_wait_for_the_server() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let slow = Arc::new(AtomicBool::new(false));
        let server = tokio::spawn(serve(listener, slow.clone()));
        let dir = std::env::temp_dir().join(format!("bc_cold_list_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let store = dir.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "COLD".into() },
            tokens: SessionTokens { access_token: "tok_cold".to_owned(), refresh_token: None },
        };
        save_session(&store, &url, &session, None);

        let first = start(&store).await;
        call(move || take(barechat_sync(first as *mut BareChatClient, std::ptr::null()))).await;
        call(move || barechat_destroy(first as *mut BareChatClient)).await;

        slow.store(true, Ordering::SeqCst);
        let second = start(&store).await;
        let t0 = Instant::now();
        let listed = call(move || take(barechat_get_rooms(second as *const BareChatClient))).await;
        let took = t0.elapsed();
        assert!(took < SLOW / 2, "the saved list waited for the server: {took:?}");
        let rooms: serde_json::Value = serde_json::from_str(&listed).unwrap();
        assert_eq!(rooms[0]["id"], SPACE, "{listed}");
        assert_eq!(rooms[0]["space_children"], serde_json::json!(["!one:localhost"]), "{listed}");

        let end = Instant::now() + SLOW * 3;
        loop {
            let update = call(move || {
                let p = barechat_sync_poll(second as *mut BareChatClient);
                if p.is_null() { String::new() } else { take(p) }
            }).await;
            if update.contains("!two:localhost") { break; }
            assert!(Instant::now() < end, "the server's answer never followed the list: {update}");
            tokio::time::sleep(Duration::from_millis(100)).await;
        }

        call(move || barechat_destroy(second as *mut BareChatClient)).await;
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
    }
}
