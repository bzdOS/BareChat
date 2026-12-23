// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_MULTI_ACCOUNT_TWO_SERVERS_TESTS
// purpose: REQ-AUTH-032 (accounts on two genuinely different homeservers work
//   independently), proven with the real core FFI against two local mock
//   homeservers on different 127.0.0.1 ports. Two core handles live in one
//   process: each gets only its own server's messages, each server sees only
//   its own access token, using handle A then B then A again does not stop
//   either one from syncing, and destroying B leaves A syncing.
#[cfg(test)]
mod multi_account_two_servers_tests {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use std::ffi::{CStr, CString};
    use std::sync::Mutex as StdMutex;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// One mock homeserver: one user, one token, one joined room, a queue of
    /// message events the next /sync delivers, and every Authorization header seen.
    struct Mock {
        user: &'static str,
        room: &'static str,
        token: &'static str,
        pending: StdMutex<Vec<serde_json::Value>>,
        auth_seen: StdMutex<Vec<String>>,
        batch: std::sync::atomic::AtomicU64,
        sent_room: std::sync::atomic::AtomicBool,
        /// While true, /sync answers 400 M_UNKNOWN (never 5xx: matrix-sdk retries those forever).
        fail_sync: std::sync::atomic::AtomicBool,
    }

    impl Mock {
        fn new(user: &'static str, room: &'static str, token: &'static str) -> Arc<Mock> {
            Arc::new(Mock {
                user, room, token,
                pending: StdMutex::new(Vec::new()),
                auth_seen: StdMutex::new(Vec::new()),
                batch: std::sync::atomic::AtomicU64::new(0),
                sent_room: std::sync::atomic::AtomicBool::new(false),
                fail_sync: std::sync::atomic::AtomicBool::new(false),
            })
        }
        fn queue(&self, body: &str) {
            let n = self.batch.fetch_add(1, Ordering::SeqCst) + 100;
            self.pending.lock().unwrap().push(serde_json::json!({
                "content": {"msgtype": "m.text", "body": body},
                "event_id": format!("${}{n}:{}", body.replace('-', ""), self.room.split(':').nth(1).unwrap()),
                "origin_server_ts": 1_700_000_000_000u64 + n, "sender": self.user, "type": "m.room.message",
            }));
        }
        fn state(&self) -> Vec<serde_json::Value> {
            let mk = |ty: &str, key: &str, content: serde_json::Value, n: u64| serde_json::json!({
                "content": content, "event_id": format!("$st{n}{}", self.token),
                "origin_server_ts": 1_699_999_000_000u64 + n, "sender": self.user, "state_key": key, "type": ty,
            });
            vec![
                mk("m.room.create", "", serde_json::json!({"creator": self.user, "room_version": "10"}), 1),
                mk("m.room.member", self.user, serde_json::json!({"membership": "join", "displayname": "Me"}), 2),
            ]
        }
        async fn sync_body(&self) -> String {
            let events: Vec<serde_json::Value> = std::mem::take(&mut *self.pending.lock().unwrap());
            let first = !self.sent_room.swap(true, Ordering::SeqCst);
            let next = format!("s{}", self.batch.fetch_add(1, Ordering::SeqCst));
            if events.is_empty() && !first {
                tokio::time::sleep(Duration::from_millis(150)).await;
                return serde_json::json!({"next_batch": next}).to_string();
            }
            let state = if first { self.state() } else { vec![] };
            serde_json::json!({"next_batch": next, "rooms": {"join": {
                self.room: {"timeline": {"events": events, "limited": false}, "state": {"events": state}}
            }}}).to_string()
        }
    }

    async fn serve(listener: TcpListener, m: Arc<Mock>) {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let m = m.clone();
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
                    if let Some(a) = headers.lines().find(|l| l.to_lowercase().starts_with("authorization:")) {
                        m.auth_seen.lock().unwrap().push(a.split_once(':').unwrap().1.trim().to_owned());
                    }
                    let path = headers.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
                    let mut status = "200 OK";
                    let body = if path.starts_with("/_matrix/client/v3/sync") && m.fail_sync.load(Ordering::SeqCst) {
                        status = "400 Bad Request";
                        "{\"errcode\":\"M_UNKNOWN\",\"error\":\"sync broken on purpose\"}".to_string()
                    } else if path.starts_with("/_matrix/client/v3/sync") {
                        m.sync_body().await
                    } else if path.contains("/state/") || path.contains("/account_data/") || path.contains("/messages") {
                        status = "400 Bad Request";
                        "{\"errcode\":\"M_UNKNOWN\",\"error\":\"not served\"}".to_string()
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

    /// Starts a mock server and a core handle (own store directory) restored to its session; sync is started.
    async fn account(m: &Arc<Mock>, device: &str) -> (usize, tokio::task::JoinHandle<()>, String) {
        account_at(m, device, None, false).await
    }

    /// Like `account`, with an optional existing store directory (None: a fresh one). `reuse_session`: keep the
    /// session already saved in that store (its homeserver URL points at a still-running mock) and start no server.
    async fn account_at(m: &Arc<Mock>, device: &str, at: Option<String>, reuse_session: bool) -> (usize, tokio::task::JoinHandle<()>, String) {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let server = if reuse_session { drop(listener); tokio::spawn(async {}) } else { tokio::spawn(serve(listener, m.clone())) };
        let store = at.unwrap_or_else(|| fresh_dir(device));
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse(m.user).unwrap(), device_id: device.into() },
            tokens: SessionTokens { access_token: m.token.to_owned(), refresh_token: None },
        };
        if !reuse_session { save_session(&store, &hs_url, &session, None); }
        let s = store.clone();
        let addr = tokio::task::spawn_blocking(move || {
            let db = CString::new(s.as_str()).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(addr != 0, "barechat_init must succeed for {}", m.user);
        let rc = tokio::task::spawn_blocking(move || barechat_sync_start(addr as *mut BareChatClient, std::ptr::null())).await.unwrap();
        assert_eq!(rc, 0, "sync start");
        (addr, server, store)
    }

    fn fresh_dir(tag: &str) -> String {
        let d = std::env::temp_dir().join(format!("bc_multi2_{tag}_{}", std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&d).unwrap();
        d.to_str().unwrap().to_owned()
    }

    async fn state(addr: usize) -> String {
        tokio::task::spawn_blocking(move || take(barechat_sync_state(addr as *mut BareChatClient))).await.unwrap()
    }

    /// Polls the sync state JSON until it contains `needle`, up to `secs`.
    /// Bound of every wait here: none of them is about speed, it only keeps a
    /// broken run from hanging. A recovery waits out the sync loop's backoff step
    /// (up to 60 s; 20 s after three failures), so a 25 s bound was missed on a
    /// loaded machine with the loop working.
    const HANG_GUARD: Duration = Duration::from_secs(120);

    async fn wait_state(addr: usize, needle: &str, tag: &str) -> String {
        let end = std::time::Instant::now() + HANG_GUARD;
        loop {
            let st = state(addr).await;
            if st.contains(needle) { return st; }
            if std::time::Instant::now() > end { panic!("{tag}: sync state never contained {needle}; last: {st}"); }
            tokio::time::sleep(Duration::from_millis(200)).await;
        }
    }

    fn take(p: *mut std::os::raw::c_char) -> String {
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
        barechat_free_string(p);
        s
    }

    /// Room list JSON of a handle (the real barechat_get_rooms).
    async fn rooms(addr: usize) -> String {
        tokio::task::spawn_blocking(move || take(barechat_get_rooms(addr as *const BareChatClient))).await.unwrap()
    }

    /// Timeline events of the room as the core's event cache holds them, via the real cached-messages job.
    async fn timeline(addr: usize, room: &'static str, op: String) -> String {
        tokio::task::spawn_blocking(move || {
            let (r, o) = (CString::new(room).unwrap(), CString::new(op.as_str()).unwrap());
            assert_eq!(barechat_get_cached_messages(addr as *mut BareChatClient, r.as_ptr(), 50, o.as_ptr()), 0);
            // Poll until the job completes (result != "{}"). Budget: 60s (240*250ms),
            // >=4x the old 5s budget that flaked under full-suite contention (~189s run).
            let mut last = String::from("{}");
            for _ in 0..240 {
                let v = take(barechat_job_poll(addr as *mut BareChatClient, o.as_ptr()));
                if v != "{}" { return v; }
                last = v;
                std::thread::sleep(Duration::from_millis(250));
            }
            panic!(
                "cached messages job never finished; op={op} room={room} polls=240 budget_ms=60000 last_state={last}"
            );
        }).await.unwrap()
    }

    /// Polls the handle's timeline until it contains `needle`.
    async fn wait_for(addr: usize, room: &'static str, needle: &str, tag: &str) -> String {
        let end = std::time::Instant::now() + HANG_GUARD;
        let mut last = String::new();
        let mut i = 0;
        while std::time::Instant::now() < end {
            last = timeline(addr, room, format!("tl:{tag}{i}")).await;
            if last.contains(needle) { return last; }
            tokio::time::sleep(Duration::from_millis(250)).await;
            i += 1;
        }
        panic!("{needle} never reached its handle ({tag}); last timeline: {last}");
    }

    async fn destroy(addr: usize) {
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(addr as *mut BareChatClient)).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn two_accounts_on_two_servers_stay_independent_and_keep_syncing() {
        init_logging();
        let a = Mock::new("@alice:server-a", "!rooma:server-a", "tok_alice_a");
        let b = Mock::new("@bob:server-b", "!roomb:server-b", "tok_bob_b");
        a.queue("from-a");
        b.queue("from-b");
        let (ha, srv_a, store_a) = account(&a, "DEVA").await;
        let (hb, srv_b, store_b) = account(&b, "DEVB").await;

        // 1. each handle sees only its own message and its own room.
        let tl_a = wait_for(ha, a.room, "from-a", "a1").await;
        let tl_b = wait_for(hb, b.room, "from-b", "b1").await;
        assert!(!tl_a.contains("from-b"), "A saw B's message: {tl_a}");
        assert!(!tl_b.contains("from-a"), "B saw A's message: {tl_b}");
        let (ra, rb) = (rooms(ha).await, rooms(hb).await);
        assert!(ra.contains(a.room) && !ra.contains(b.room), "A room list: {ra}");
        assert!(rb.contains(b.room) && !rb.contains(a.room), "B room list: {rb}");

        // 3. switching: A queues a-2, B is driven, then A is read: a-2 arrives without re-init.
        a.queue("a-2");
        let _ = rooms(hb).await;
        let _ = timeline(hb, b.room, "tl:switch-b".into()).await;
        let tl_a = wait_for(ha, a.room, "a-2", "a2").await;
        assert!(tl_a.contains("from-a") && !tl_a.contains("from-b"), "{tl_a}");
        b.queue("b-2");
        let _ = rooms(ha).await;
        let tl_b = wait_for(hb, b.room, "b-2", "b2").await;
        assert!(tl_b.contains("from-b") && !tl_b.contains("a-2"), "{tl_b}");

        // 2. every authorized request on each server carried only that server's token.
        for (m, other) in [(&a, &b), (&b, &a)] {
            let seen = m.auth_seen.lock().unwrap().clone();
            assert!(!seen.is_empty(), "{} saw no authorized request", m.user);
            let own = format!("Bearer {}", m.token);
            assert!(seen.iter().all(|h| *h == own),
                "server of {} saw a foreign token, headers: {:?}", m.user, seen);
            assert!(!seen.iter().any(|h| h.contains(other.token)), "{} token leaked", other.user);
        }

        // 4. destroying B does not stop A.
        destroy(hb).await;
        a.queue("a-3");
        let tl_a = wait_for(ha, a.room, "a-3", "a3").await;
        assert!(!tl_a.contains("b-2") && !tl_a.contains("from-b"), "{tl_a}");
        let st = tokio::task::spawn_blocking(move || take(barechat_sync_state(ha as *mut BareChatClient))).await.unwrap();
        assert!(st.contains("\"synced\""), "A must still report synced: {st}");

        destroy(ha).await;
        srv_a.abort();
        srv_b.abort();
        let _ = std::fs::remove_dir_all(&store_a);
        let _ = std::fs::remove_dir_all(&store_b);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn three_accounts_on_three_servers_each_get_only_their_own() {
        init_logging();
        let a = Mock::new("@alice:server-a", "!rooma:server-a", "tok_alice_a");
        let b = Mock::new("@bob:server-b", "!roomb:server-b", "tok_bob_b");
        let c = Mock::new("@carol:server-c", "!roomc:server-c", "tok_carol_c");
        a.queue("from-a");
        b.queue("from-b");
        c.queue("from-c");
        let (ha, sa, st_a) = account(&a, "DEVA").await;
        let (hb, sb, st_b) = account(&b, "DEVB").await;
        let (hc, sc, st_c) = account(&c, "DEVC").await;
        let all = ["from-a", "from-b", "from-c"];
        for (h, m, own, tag) in [(ha, &a, "from-a", "a"), (hb, &b, "from-b", "b"), (hc, &c, "from-c", "c")] {
            let tl = wait_for(h, m.room, own, tag).await;
            for other in all.iter().filter(|o| **o != own) {
                assert!(!tl.contains(other), "{} saw foreign message {other}: {tl}", m.user);
            }
            let r = rooms(h).await;
            for o in [&a, &b, &c] {
                assert_eq!(r.contains(o.room), o.room == m.room, "{} room list: {r}", m.user);
            }
        }
        // a second round, all three at once.
        a.queue("a-2"); b.queue("b-2"); c.queue("c-2");
        for (h, m, own, tag) in [(ha, &a, "a-2", "a2"), (hb, &b, "b-2", "b2"), (hc, &c, "c-2", "c2")] {
            let tl = wait_for(h, m.room, own, tag).await;
            for foreign in ["a-2", "b-2", "c-2", "from-a", "from-b", "from-c"] {
                let mine = foreign == own || foreign == format!("from-{}", &own[..1]);
                assert_eq!(tl.contains(foreign), mine, "{} timeline vs {foreign}: {tl}", m.user);
            }
        }
        for m in [&a, &b, &c] {
            let seen = m.auth_seen.lock().unwrap().clone();
            let own = format!("Bearer {}", m.token);
            assert!(!seen.is_empty() && seen.iter().all(|h| *h == own),
                "server of {} saw a foreign or no token: {:?}", m.user, seen);
        }
        for h in [ha, hb, hc] { destroy(h).await; }
        for s in [sa, sb, sc] { s.abort(); }
        for s in [st_a, st_b, st_c] { let _ = std::fs::remove_dir_all(&s); }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn one_server_failing_does_not_disturb_the_other_and_recovers() {
        init_logging();
        let a = Mock::new("@alice:server-a", "!rooma:server-a", "tok_alice_a");
        let b = Mock::new("@bob:server-b", "!roomb:server-b", "tok_bob_b");
        a.queue("from-a");
        b.queue("from-b");
        let (ha, sa, st_a) = account(&a, "DEVA").await;
        let (hb, sb, st_b) = account(&b, "DEVB").await;
        wait_for(ha, a.room, "from-a", "a1").await;
        wait_for(hb, b.room, "from-b", "b1").await;
        wait_state(hb, "\"synced\"", "b initially").await;

        // B's /sync starts answering 400 M_UNKNOWN; A's mock stays healthy.
        b.fail_sync.store(true, Ordering::SeqCst);
        b.queue("b-2");
        let stb = wait_state(hb, "\"failing\"", "b failing").await;
        assert!(!stb.contains("\"phase\":\"synced\""), "B must not report synced while failing: {stb}");
        a.queue("a-2");
        let tl_a = wait_for(ha, a.room, "a-2", "a2").await;
        assert!(!tl_a.contains("b-2"), "{tl_a}");
        let sta = state(ha).await;
        assert!(sta.contains("\"phase\":\"synced\"") && sta.contains("\"consecutive_failures\":0"),
            "A must stay healthy while B fails: {sta}");
        let tl_b = timeline(hb, b.room, "tl:b-during".into()).await;
        assert!(!tl_b.contains("b-2"), "b-2 must not arrive while B's /sync fails: {tl_b}");

        // B's server recovers: the same handle (no re-init) receives b-2 and reports synced again.
        b.fail_sync.store(false, Ordering::SeqCst);
        let tl_b = {
            let end = std::time::Instant::now() + HANG_GUARD;
            loop {
                let t = timeline(hb, b.room, "tl:b-rec".into()).await;
                if t.contains("b-2") { break t; }
                assert!(std::time::Instant::now() < end, "b-2 never arrived after recovery; state: {}", state(hb).await);
                tokio::time::sleep(Duration::from_millis(300)).await;
            }
        };
        assert!(!tl_b.contains("a-2"), "{tl_b}");
        wait_state(hb, "\"phase\":\"synced\"", "b recovered").await;

        for h in [ha, hb] { destroy(h).await; }
        sa.abort(); sb.abort();
        let _ = std::fs::remove_dir_all(&st_a);
        let _ = std::fs::remove_dir_all(&st_b);
    }

    /// The stale-dbPath edge case at the core level. The app re-points the core at a fresh,
    /// never-used store directory before an "Add account" login (the registry itself is Dart:
    /// account_manager.dart keeps the account's recorded store on re-login). What the core must
    /// guarantee: a handle opened on a fresh directory shares nothing with the registered
    /// account's store (no session, no rooms, no requests with its token), leaves that store
    /// untouched, and the registered store restores its own session afterwards.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn fresh_store_handle_does_not_reuse_registered_accounts_store() {
        init_logging();
        let a = Mock::new("@alice:server-a", "!rooma:server-a", "tok_alice_a");
        a.queue("from-a");
        let (ha, sa, store_a) = account(&a, "DEVA").await;
        wait_for(ha, a.room, "from-a", "a1").await;
        destroy(ha).await;
        let session_before = std::fs::read(session_file(&store_a)).expect("registered store holds a session");
        let seen_before = a.auth_seen.lock().unwrap().len();

        // A fresh store path (what beginAddAccount hands the core): nothing to restore.
        let fresh = fresh_dir("fresh");
        let f = fresh.clone();
        let hf = tokio::task::spawn_blocking(move || {
            let db = CString::new(f.as_str()).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        if hf != 0 {
            let r = rooms(hf).await;
            assert!(!r.contains(a.room), "fresh handle shows the registered account's room: {r}");
            let rc = tokio::task::spawn_blocking(move || barechat_sync_start(hf as *mut BareChatClient, std::ptr::null())).await.unwrap();
            assert_ne!(rc, 0, "sync must not start on a store with no session");
            destroy(hf).await;
        }
        assert!(!session_file(&fresh).exists(), "no session may appear in the fresh store");
        assert_eq!(std::fs::read(session_file(&store_a)).unwrap(), session_before,
            "registered store's session was modified by the fresh handle");
        assert_eq!(a.auth_seen.lock().unwrap().len(), seen_before, "fresh handle sent authorized requests");

        // The registered store still restores its own session (no re-login needed).
        a.queue("a-2");
        let (ha2, sa2, _) = account_at(&a, "DEVA", Some(store_a.clone()), true).await;
        wait_for(ha2, a.room, "a-2", "a2").await;
        destroy(ha2).await;
        sa.abort(); sa2.abort();
        let _ = std::fs::remove_dir_all(&store_a);
        let _ = std::fs::remove_dir_all(&fresh);
    }
}
// END_MULTI_ACCOUNT_TWO_SERVERS_TESTS
