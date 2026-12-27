// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_ROOM_OPEN_REQUESTS_TESTS
// purpose: Count the HTTP requests each read made on room open costs, against a
//   local mock homeserver (every response delayed by DELAY_MS). Data that the
//   /sync response already carried must cost no request at all.
#[cfg(test)]
mod room_open_request_tests {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use std::ffi::CString;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ENC: &str = "!encroom:localhost";
    const PLAIN: &str = "!plainroom:localhost";
    const DELAY_MS: u64 = 150;

    type Log = Arc<std::sync::Mutex<Vec<String>>>;

    fn member(user: &str, name: &str, n: u32) -> serde_json::Value {
        serde_json::json!({
            "content": {"membership": "join", "displayname": name},
            "event_id": format!("$m{n}{}:localhost", &user[1..3]),
            "origin_server_ts": 1_700_000_000_000i64 + n as i64,
            "sender": user, "state_key": user, "type": "m.room.member",
        })
    }

    fn state_ev(ty: &str, content: serde_json::Value, n: u32) -> serde_json::Value {
        serde_json::json!({
            "content": content, "event_id": format!("$s{n}:localhost"),
            "origin_server_ts": 1_700_000_000_000i64 + n as i64,
            "sender": "@alice:localhost", "state_key": "", "type": ty,
        })
    }

    fn room_state(encrypted: bool) -> Vec<serde_json::Value> {
        let mut v = vec![
            state_ev("m.room.create", serde_json::json!({"creator": "@alice:localhost", "room_version": "10"}), 1),
            member("@alice:localhost", "Alice", 2),
            member("@bob:localhost", "Bob", 3),
            state_ev("m.room.power_levels", serde_json::json!({"users": {"@alice:localhost": 100}, "users_default": 0}), 4),
        ];
        if encrypted {
            v.push(state_ev("m.room.encryption", serde_json::json!({"algorithm": "m.megolm.v1.aes-sha2"}), 5));
        }
        v
    }

    fn sync_body(ignored: bool) -> String {
        let msg = serde_json::json!({
            "content": {"msgtype": "m.text", "body": "hi"}, "event_id": "$msg1:localhost",
            "origin_server_ts": 1_700_000_001_000i64, "sender": "@bob:localhost", "type": "m.room.message",
        });
        let room = |enc: bool| serde_json::json!({
            "timeline": {"events": [msg.clone()], "limited": false},
            "state": {"events": room_state(enc)},
        });
        serde_json::json!({
            "next_batch": "s_open_1",
            "account_data": {"events": if ignored {
                vec![serde_json::json!({"type": "m.ignored_user_list",
                    "content": {"ignored_users": {"@spam:localhost": {}}}})]
            } else { Vec::new() }},
            "rooms": {"join": {ENC: room(true), PLAIN: room(false)}},
        }).to_string()
    }

    /// Homeserver that logs `METHOD path` of every request and answers each one
    /// after DELAY_MS.
    async fn serve(listener: TcpListener, log: Log, ignored: bool) {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let log = log.clone();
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
                    log.lock().unwrap().push(format!("{method} {path}"));
                    tokio::time::sleep(Duration::from_millis(DELAY_MS)).await;
                    let mut status = "200 OK";
                    let not_found = "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_string();
                    let body = if path.starts_with("/_matrix/client/v3/sync") {
                        sync_body(ignored)
                    } else if path.contains("/members") {
                        let in_room = |mut m: serde_json::Value| { m["room_id"] = ENC.into(); m };
                        serde_json::json!({"chunk": [
                            in_room(member("@alice:localhost", "Alice", 2)),
                            in_room(member("@bob:localhost", "Bob", 3)),
                        ]}).to_string()
                    } else if path.contains("/messages") {
                        serde_json::json!({"chunk": [{
                            "content": {"msgtype": "m.text", "body": "hi"}, "event_id": "$msg1:localhost",
                            "origin_server_ts": 1_700_000_001_000i64, "sender": "@bob:localhost",
                            "type": "m.room.message", "room_id": ENC,
                        }], "start": "t1", "end": "t0"}).to_string()
                    } else if method == "GET" && path.contains("/account_data/m.ignored_user_list") {
                        "{\"ignored_users\":{\"@spam:localhost\":{}}}".to_string()
                    } else if method == "GET" && (path.contains("/state/") || path.contains("/account_data/")) {
                        status = "404 Not Found";
                        not_found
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

    /// Real client restored from a saved session that has done one /sync.
    async fn setup(tag: &str, ignored: bool, do_sync: bool) -> (usize, String, tokio::task::JoinHandle<()>, Log) {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let log: Log = Arc::new(std::sync::Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, log.clone(), ignored));
        let store = std::env::temp_dir()
            .join(format!("bc_open_{tag}_{}", std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: "OPENDEVICE".into(),
            },
            tokens: SessionTokens { access_token: "tok_open".to_owned(), refresh_token: None },
        };
        save_session(&store, &hs_url, &session, None);
        let s = store.clone();
        let addr = tokio::task::spawn_blocking(move || {
            let db = CString::new(s.as_str()).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(addr != 0, "barechat_init must succeed");
        if do_sync { tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            bc.rt.block_on(async {
                c.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))).await.expect("sync");
            });
        }).await.unwrap(); }
        (addr, store, server, log)
    }

    async fn teardown(addr: usize, store: String, server: tokio::task::JoinHandle<()>) {
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }

    /// What one read cost: the requests it made before it returned, the
    /// requests that appeared in the 600 ms after (background work it started),
    /// and its wall time in ms.
    #[derive(Debug)]
    struct Cost { awaited: Vec<String>, background: Vec<String>, ms: u128 }

    impl Cost {
        fn line(&self, name: &str) -> String {
            format!("| {name} | {} | {} | {} ms | {:?} | {:?} |",
                self.awaited.len(), self.awaited.len() + self.background.len(), self.ms, self.awaited, self.background)
        }
    }

    /// Runs `f` (one entry point's inner async function) and reports its cost.
    async fn cost<F: std::future::Future>(log: &Log, f: F) -> (F::Output, Cost) {
        tokio::time::sleep(Duration::from_millis(600)).await;
        log.lock().unwrap().clear();
        let t = std::time::Instant::now();
        let out = f.await;
        let ms = t.elapsed().as_millis();
        let awaited = log.lock().unwrap().clone();
        tokio::time::sleep(Duration::from_millis(600)).await;
        let all = log.lock().unwrap().clone();
        let background = all[awaited.len()..].to_vec();
        (out, Cost { awaited, background, ms })
    }

    /// Runs the body on the client's own runtime (as the FFI jobs do).
    async fn on_client<T: Send + 'static>(
        addr: usize,
        body: impl FnOnce(Client, &'static Runtime) -> T + Send + 'static,
    ) -> T {
        tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            let rt: &'static Runtime = unsafe { &*(&bc.rt as *const Runtime) };
            body(c, rt)
        }).await.unwrap()
    }

    /// Measures every room-open read once per room, prints the table, and
    /// asserts that data the /sync response carried costs no request.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn room_open_reads_cost_table_and_synced_data_costs_nothing() {
        init_logging();
        let (addr, store, server, log) = setup("table", true, true).await;
        let lg = log.clone();
        let rows = on_client(addr, move |c, rt| rt.block_on(async {
            let mut rows: Vec<(String, Cost)> = Vec::new();
            let acct = Arc::new(AccountState::default());
            let enc = c.get_room(&RoomId::parse(ENC).unwrap()).expect("enc room");
            let plain = c.get_room(&RoomId::parse(PLAIN).unwrap()).expect("plain room");
            let (j, k) = cost(&lg, single_room_json(&acct, &c, &enc)).await;
            assert_eq!(j["is_encrypted"], true, "encryption comes from the synced state: {j}");
            rows.push(("get_room_start (encrypted room)".into(), k));
            let (m, k) = cost(&lg, async { room_members_json(&enc, true).await }).await;
            assert_eq!(state_content(&m.unwrap()).as_array().map(|a| a.len()), Some(2), "both synced members");
            rows.push(("get_members_start local_only=1".into(), k));
            let (_, k) = cost(&lg, async { room_members_json(&enc, false).await }).await;
            rows.push(("get_members_start local_only=0, first".into(), k));
            let (_, k) = cost(&lg, async { room_members_json(&enc, false).await }).await;
            rows.push(("get_members_start local_only=0, second".into(), k));
            for (what, et) in [("tombstone", "m.room.tombstone"), ("power_levels", "m.room.power_levels"),
                               ("room_emotes", "im.ponies.room_emotes"), ("encryption (in sync)", "m.room.encryption")] {
                let (_, k) = cost(&lg, state_event_json(&enc, et)).await;
                rows.push((format!("get_state_event_start {what}"), k));
            }
            let (_, k) = cost(&lg, state_event_json(&plain, "m.room.encryption")).await;
            rows.push(("get_state_event_start encryption (plain room, first)".into(), k));
            let (_, k) = cost(&lg, state_event_json(&plain, "m.room.encryption")).await;
            rows.push(("get_state_event_start encryption (plain room, second)".into(), k));
            let (ids, k) = cost(&lg, ignored_user_ids(&acct, &c)).await;
            assert_eq!(ids, vec!["@spam:localhost".to_owned()]);
            rows.push(("get_ignored_users_start".into(), k));
            let (_, k) = cost(&lg, messages_page_json(&c, enc.room_id(), String::new(), 30)).await;
            rows.push(("get_messages_start first page".into(), k));
            rows
        })).await;
        println!("| entry point | awaited requests | all requests | wall | awaited paths | background paths |");
        for (n, k) in &rows { println!("{}", k.line(n)); }
        let by = |n: &str| rows.iter().find(|(m, _)| m == n).map(|(_, k)| k).unwrap();
        let total = |n: &str| { let k = by(n); k.awaited.len() + k.background.len() };
        // Every request the server answers takes DELAY_MS, so "did not wait on the
        // network" is "made no request before returning", not a wall-time bound.
        assert!(by("get_room_start (encrypted room)").awaited.is_empty(),
            "get_room waited on the network: {:?}", by("get_room_start (encrypted room)").awaited);
        assert_eq!(total("get_members_start local_only=1"), 0);
        assert_eq!(total("get_members_start local_only=0, second"), 0, "after one full read the list is synced");
        for what in ["tombstone", "power_levels", "room_emotes", "encryption (in sync)"] {
            assert_eq!(total(&format!("get_state_event_start {what}")), 0, "{what} was in the sync");
        }
        assert_eq!(total("get_state_event_start encryption (plain room, second)"), 0);
        assert_eq!(total("get_ignored_users_start"), 0, "ignored list was in the synced account data");
        assert_eq!(total("get_messages_start first page"), 1, "one /messages request, no more");
        teardown(addr, store, server).await;
    }

    /// After a sync that carried no `m.ignored_user_list` the answer is `[]`
    /// without asking the server.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn absent_ignored_list_after_sync_costs_nothing() {
        init_logging();
        let (addr, store, server, log) = setup("noign", false, true).await;
        let lg = log.clone();
        let (ids, k) = on_client(addr, move |c, rt| rt.block_on(async {
            cost(&lg, ignored_user_ids(&AccountState::default(), &c)).await
        })).await;
        assert!(ids.is_empty(), "{ids:?}");
        assert_eq!(k.awaited.len() + k.background.len(), 0, "{k:?}");
        teardown(addr, store, server).await;
    }

    /// A handle that never synced has nothing local to read: it asks once.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn ignored_list_before_any_sync_asks_the_server_once() {
        init_logging();
        let (addr, store, server, log) = setup("nosync", true, false).await;
        let lg = log.clone();
        let (ids, k) = on_client(addr, move |c, rt| rt.block_on(async {
            cost(&lg, ignored_user_ids(&AccountState::default(), &c)).await
        })).await;
        assert_eq!(ids, vec!["@spam:localhost".to_owned()]);
        let asked = k.awaited.iter().filter(|p| p.contains("m.ignored_user_list")).count();
        assert_eq!(asked, 1, "{k:?}");
        teardown(addr, store, server).await;
    }

    /// Ignore, then read at once (before any /sync echoes the write): the read
    /// sees the new entry and still makes no request.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn own_ignore_write_is_visible_to_the_next_read_without_a_request() {
        init_logging();
        let (addr, store, server, log) = setup("write", true, true).await;
        let lg = log.clone();
        let (ids, k) = tokio::task::spawn_blocking(move || {
            let uid = CString::new("@new:localhost").unwrap();
            assert_eq!(barechat_ignore_user(addr as *mut BareChatClient, uid.as_ptr()), 0);
            let bc = unsafe { &mut *(addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            let account = bc.account.clone();
            let rt: &'static Runtime = unsafe { &*(&bc.rt as *const Runtime) };
            rt.block_on(cost(&lg, ignored_user_ids(&account, &c)))
        }).await.unwrap();
        assert_eq!(ids, vec!["@new:localhost".to_owned(), "@spam:localhost".to_owned()]);
        assert_eq!(k.awaited.len() + k.background.len(), 0, "{k:?}");
        teardown(addr, store, server).await;
    }

    /// The room probe asks the server once for the encryption state of a plain
    /// room whose synced state says nothing about it (a missing event is
    /// unconfirmed: only the server's 404 makes a room plain), and the answer
    /// is the SDK's own flag from then on: opening the room and reading the
    /// state again cost nothing.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn encryption_read_after_the_list_probe_asks_once_then_nothing() {
        init_logging();
        let (addr, store, server, log) = setup("probe", true, true).await;
        let lg = log.clone();
        let (probe, first, second) = on_client(addr, move |c, rt| rt.block_on(async {
            let acct = Arc::new(AccountState::default());
            let plain = c.get_room(&RoomId::parse(PLAIN).unwrap()).expect("plain room");
            let (_, probe) = cost(&lg, async {
                let _ = single_room_json(&acct, &c, &plain).await; // the list build starts the probe
                for _ in 0..100 {
                    if room_probe_cached(&acct, &plain).is_some() { break; }
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                assert!(room_probe_cached(&acct, &plain).is_some(), "the probe finished");
            }).await;
            let (json, first) = cost(&lg, state_event_json(&plain, "m.room.encryption")).await;
            assert_eq!(state_content(&json.expect("state")), serde_json::json!({"unencrypted": true}));
            let (_, second) = cost(&lg, state_event_json(&plain, "m.room.encryption")).await;
            (probe, first, second)
        })).await;
        let asked = probe.awaited.iter().chain(&probe.background).filter(|p| p.contains("m.room.encryption")).count();
        assert_eq!(asked, 1, "the probe asks the server for the encryption state once: {probe:?}");
        assert_eq!(first.awaited.len() + first.background.len(), 0, "opening the room asks nothing more: {first:?}");
        assert_eq!(second.awaited.len() + second.background.len(), 0, "{second:?}");
        teardown(addr, store, server).await;
    }

    fn state_content(json: &str) -> serde_json::Value {
        serde_json::from_str(json).unwrap()
    }
}
// END_ROOM_OPEN_REQUESTS_TESTS
