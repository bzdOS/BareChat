// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_CONSOLE_ROOMS_TESTS
// purpose: `bc_console rooms` (console_rooms_json) against a local mock
//   homeserver: per-room requests run concurrently, output order is the
//   joined_rooms order, and a failed /state or /messages is reported instead
//   of looking like an empty room.
#[cfg(test)]
mod console_rooms_tests {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use std::ffi::CString;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const DELAY_MS: u64 = 150;

    fn rid(i: usize) -> String { format!("!r{i:02}:localhost") }

    fn ev(ty: &str, state_key: Option<&str>, content: serde_json::Value, n: u64, sender: &str) -> serde_json::Value {
        let mut v = serde_json::json!({
            "content": content, "event_id": format!("${ty}{n}:localhost").replace('.', "_"),
            "origin_server_ts": 1_700_000_000_000u64 + n, "sender": sender, "type": ty,
        });
        if let Some(k) = state_key { v["state_key"] = k.into(); }
        v
    }

    fn room_state() -> Vec<serde_json::Value> {
        vec![
            ev("m.room.create", Some(""), serde_json::json!({"creator": "@alice:localhost", "room_version": "10"}), 1, "@alice:localhost"),
            ev("m.room.member", Some("@alice:localhost"), serde_json::json!({"membership": "join", "displayname": "Alice"}), 2, "@alice:localhost"),
        ]
    }

    fn sync_body(n: usize) -> String {
        let mut join = serde_json::Map::new();
        for i in 0..n {
            join.insert(rid(i), serde_json::json!({
                "timeline": {"events": [], "limited": false},
                "state": {"events": room_state()},
            }));
        }
        serde_json::json!({"next_batch": "s1", "rooms": {"join": join}}).to_string()
    }

    /// `fail_state`: rooms whose index makes /state answer 500 (`fail_messages` likewise for /messages).
    async fn serve(listener: TcpListener, n: usize, fail_state: Arc<dyn Fn(usize) -> bool + Send + Sync>,
                   fail_messages: Arc<dyn Fn(usize) -> bool + Send + Sync>) {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let (fs, fm) = (fail_state.clone(), fail_messages.clone());
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let mut pending = String::new();
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.find("\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(k) => pending.push_str(&String::from_utf8_lossy(&buf[..k])),
                        }
                    };
                    let headers = pending[..header_end].to_string();
                    let clen: usize = headers.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(k) => pending.push_str(&String::from_utf8_lossy(&buf[..k])),
                        }
                    }
                    pending.drain(..header_end + clen);
                    let path = headers.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
                    // room index from "...rooms/%21rNN:localhost/..."
                    let idx = path.find("r").and_then(|_| {
                        let p = path.split("rooms/").nth(1)?;
                        let p = p.trim_start_matches("%21").trim_start_matches('!');
                        p.strip_prefix('r')?.get(..2)?.parse::<usize>().ok()
                    });
                    let is_state_all = path.split('?').next().unwrap_or("").ends_with("/state");
                    let mut status = "200 OK";
                    let body = if path.starts_with("/_matrix/client/v3/sync") {
                        sync_body(n)
                    } else if let (true, Some(i)) = (is_state_all, idx) {
                        tokio::time::sleep(Duration::from_millis(DELAY_MS)).await;
                        if fs(i) {
                            status = "400 Bad Request";
                            "{\"errcode\":\"M_UNKNOWN\",\"error\":\"boom\"}".to_string()
                        } else { serde_json::Value::Array(room_state()).to_string() }
                    } else if let (true, Some(i)) = (path.contains("/messages"), idx) {
                        tokio::time::sleep(Duration::from_millis(DELAY_MS)).await;
                        if fm(i) {
                            status = "400 Bad Request";
                            "{\"errcode\":\"M_UNKNOWN\",\"error\":\"boom\"}".to_string()
                        } else {
                            serde_json::json!({"chunk": [{
                                "content": {"msgtype": "m.text", "body": "hi"}, "event_id": format!("$m{i}:localhost"),
                                "origin_server_ts": 1_700_000_001_000u64, "sender": "@alice:localhost",
                                "type": "m.room.message", "room_id": rid(i),
                            }], "start": "t1", "end": "t0"}).to_string()
                        }
                    } else if path.contains("/state/") || path.contains("/account_data/") {
                        status = "404 Not Found";
                        "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_string()
                    } else if path.contains("/keys/upload") {
                        "{\"one_time_key_counts\":{}}".to_string()
                    } else if path.contains("/keys/query") {
                        "{\"device_keys\":{}}".to_string()
                    } else if path.contains("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    } else { "{}".to_string() };
                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
                        body.len());
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    /// Runs console_rooms_json over `n` synced rooms; returns (result, wall ms, joined_rooms order).
    async fn run(tag: &str, n: usize, fs: impl Fn(usize) -> bool + Send + Sync + 'static,
                 fm: impl Fn(usize) -> bool + Send + Sync + 'static) -> (serde_json::Value, u128, Vec<String>) {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve(listener, n, Arc::new(fs), Arc::new(fm)));
        let store = std::env::temp_dir().join(format!("bc_conrooms_{tag}_{}", std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "CRDEVICE".into() },
            tokens: SessionTokens { access_token: "tok_cr".to_owned(), refresh_token: None },
        };
        save_session(&store, &hs_url, &session, None);
        let s = store.clone();
        let addr = tokio::task::spawn_blocking(move || {
            let db = CString::new(s.as_str()).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(addr != 0, "barechat_init must succeed");
        let out = tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            bc.rt.block_on(async {
                c.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))).await.expect("sync");
                let order: Vec<String> = c.joined_rooms().iter().map(|r| r.room_id().to_string()).collect();
                let t = std::time::Instant::now();
                let v = console_rooms_json(&c, 50).await.expect("console_rooms_json");
                (v, t.elapsed().as_millis(), order)
            })
        }).await.unwrap();
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        out
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn rooms_run_concurrently_and_keep_joined_order() {
        let (v, ms, order) = run("speed", 16, |_| false, |_| false).await;
        assert_eq!(order.len(), 16, "all rooms synced");
        let got: Vec<String> = v["rooms"].as_array().unwrap().iter().map(|r| r["room_id"].as_str().unwrap().to_owned()).collect();
        assert_eq!(got, order, "output order must equal joined_rooms order");
        assert_eq!(v["ok"], true, "{v}");
        assert!(ms < 3200, "16 rooms x 2 x {DELAY_MS} ms sequentially is 4800 ms, 8 at a time is about 600 ms; the bound leaves room for a loaded host; took {ms} ms");
        assert_eq!(v["failed_rooms"], 0, "{v}");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn failed_state_is_reported_for_that_room_only() {
        let (v, _ms, _o) = run("onefail", 5, |i| i == 2, |_| false).await;
        assert_eq!(v["ok"], true, "{v}");
        assert_eq!(v["failed_rooms"], 1, "{v}");
        for r in v["rooms"].as_array().unwrap() {
            if r["room_id"] == rid(2).as_str() {
                let e = r["errors"].as_array().unwrap_or_else(|| panic!("failed room has errors: {r}"));
                assert!(e[0].as_str().unwrap().starts_with("state:"), "{r}");
            } else {
                assert!(r.get("errors").is_none(), "healthy room must carry no errors: {r}");
            }
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn failed_messages_is_reported() {
        let (v, _ms, _o) = run("msgfail", 3, |_| false, |i| i == 1).await;
        assert_eq!(v["ok"], true, "{v}");
        assert_eq!(v["failed_rooms"], 1, "{v}");
        let r = v["rooms"].as_array().unwrap().iter().find(|r| r["room_id"] == rid(1).as_str()).unwrap();
        assert!(r["errors"][0].as_str().unwrap().starts_with("messages:"), "{r}");
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn all_states_failing_is_not_ok() {
        let (v, _ms, _o) = run("allfail", 4, |_| true, |_| false).await;
        assert_eq!(v["ok"], false, "{v}");
        assert!(v["error"].as_str().is_some_and(|e| !e.is_empty()), "{v}");
        assert_eq!(v["failed_rooms"], 4, "{v}");
    }
}
// END_CONSOLE_ROOMS_TESTS
