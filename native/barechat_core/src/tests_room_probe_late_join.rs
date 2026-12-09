// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_ROOM_PROBE_LATE_JOIN_TESTS
// purpose: The per-room probe stays right for rooms that do not come with the
//   first sync: a room joined in an incremental sync, a marker state event
//   that arrives later for a known room, and a room whose join sync has a
//   limited timeline. Counted against a local mock server whose n-th /sync
//   answer is scripted.
#[cfg(test)]
mod room_probe_late_join_tests {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use std::ffi::CString;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const LATE: &str = "!lateroom:localhost";
    const MARK: &str = "!markroom:localhost";
    const PLAIN: &str = "!plainroom:localhost";
    static INV_JOINED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    // INV_JOINED is one process-wide switch of the mock server; the tests that
    // depend on it hold this lock so parallel tests do not flip it under each other.
    static INV_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    type Log = Arc<std::sync::Mutex<Vec<String>>>;

    fn ev(ty: &str, key: &str, sender: &str, content: serde_json::Value, n: u32) -> serde_json::Value {
        serde_json::json!({"content": content, "event_id": format!("$s{n}:localhost"),
            "origin_server_ts": 1_700_000_000_000i64 + n as i64, "sender": sender,
            "state_key": key, "type": ty})
    }

    fn room_json(marker: bool, encrypted: bool) -> serde_json::Value {
        let mut v = vec![
            ev("m.room.create", "", "@alice:localhost", serde_json::json!({"creator": "@alice:localhost", "room_version": "10"}), 1),
            ev("m.room.member", "@alice:localhost", "@alice:localhost", serde_json::json!({"membership": "join"}), 2),
            ev("m.room.power_levels", "", "@alice:localhost", serde_json::json!({"users": {"@alice:localhost": 100}}), 4),
        ];
        if marker { v.push(ev(SPACE_ROOM_MARKER_TYPE, "", "@alice:localhost", serde_json::json!({"x": 1}), 5)); }
        if encrypted { v.push(ev("m.room.encryption", "", "@alice:localhost", serde_json::json!({"algorithm": "m.megolm.v1.aes-sha2"}), 6)); }
        serde_json::json!({"timeline": {"events": [], "limited": false}, "state": {"events": v}})
    }

    async fn serve(listener: TcpListener, log: Log, syncs: Arc<Vec<serde_json::Value>>) {
        let n_sync = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let (log, syncs, n_sync) = (log.clone(), syncs.clone(), n_sync.clone());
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
                    let mut status = "200 OK";
                    let body = if path.starts_with("/_matrix/client/v3/sync") {
                        let i = n_sync.fetch_add(1, std::sync::atomic::Ordering::SeqCst).min(syncs.len() - 1);
                        let mut v = syncs[i].clone();
                        v["next_batch"] = serde_json::json!(format!("s{i}"));
                        v.to_string()
                    } else if method == "GET" && path.contains("/state/") && path.contains("invroom") {
                        // The server refuses state reads to a user who is only
                        // invited, and answers once the user has joined.
                        if INV_JOINED.load(std::sync::atomic::Ordering::SeqCst) {
                            "{\"algorithm\":\"m.megolm.v1.aes-sha2\"}".to_string()
                        } else {
                            status = "403 Forbidden";
                            "{\"errcode\":\"M_FORBIDDEN\",\"error\":\"not in room\"}".to_string()
                        }
                    } else if method == "GET" && path.contains("/state/") {
                        // The server knows nothing: a fallback GET gets 404.
                        status = "404 Not Found";
                        "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_string()
                    } else if method == "POST" && path.contains("/join") {
                        "{\"room_id\":\"!invroom:localhost\"}".to_string()
                    } else if path.contains("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    } else { "{}".to_string() };
                    let resp = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}", body.len());
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    /// Start the mock, init a client on it, run `f` with the client on its runtime.
    /// The server answers the n-th /sync with `syncs[n]` (the last one repeats).
    async fn with_client<T: Send + 'static>(
        syncs: Vec<serde_json::Value>,
        f: impl FnOnce(Client, Log, Arc<AccountState>) -> std::pin::Pin<Box<dyn std::future::Future<Output = T> + Send>> + Send + 'static,
    ) -> T {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let log: Log = Arc::new(std::sync::Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, log.clone(), Arc::new(syncs)));
        let store = std::env::temp_dir().join(format!("bc_probe_late_{}", std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "PROBEDEV".into() },
            tokens: SessionTokens { access_token: "tok".to_owned(), refresh_token: None },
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
            let acct = bc.account.clone();
            bc.rt.block_on(f(c, log, acct))
        }).await.unwrap();
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        out
    }

    async fn sync(c: &Client) {
        c.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))).await.expect("sync");
    }

    /// Run the scheduled probe of `id` on a fresh cache; (marker, encrypted, state GETs it made).
    async fn probe(c: &Client, log: &Log, id: &str) -> (bool, Option<bool>, usize) {
        let room = c.get_room(&RoomId::parse(id).unwrap()).expect("room");
        log.lock().unwrap().clear();
        let acct = Arc::new(AccountState::default());
        schedule_room_probe(&acct, c, &room);
        for _ in 0..100 {
            if room_probe_cached(&acct, &room).is_some() { break; }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let p = room_probe_cached(&acct, &room).expect("probe finished");
        let gets = log.lock().unwrap().iter().filter(|r| r.contains("/state/")).count();
        (p.space_marker, p.encrypted, gets)
    }

    fn sync_with(rooms: serde_json::Value) -> serde_json::Value {
        serde_json::json!({"rooms": {"join": rooms}})
    }

    /// A1: a room that first appears (marker and encryption) in the 2nd, incremental sync.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn room_joined_in_an_incremental_sync_probes_right() {
        let syncs = vec![sync_with(serde_json::json!({PLAIN: room_json(false, false)})),
            sync_with(serde_json::json!({LATE: room_json(true, true)}))];
        let (res, flag) = with_client(syncs, |c, log, _acct| Box::pin(async move {
            sync(&c).await;
            sync(&c).await;
            let r = probe(&c, &log, LATE).await;
            let room = c.get_room(&RoomId::parse(LATE).unwrap()).unwrap();
            (r, encryption_state_flag(room.encryption_state()))
        })).await;
        assert_eq!((res.0, res.1), (true, Some(true)), "marker and encryption of a late-joined room");
        assert_eq!(res.2, 0, "a joined room with synced state is answered from the store, no GET");
        assert_eq!(flag, Some(true));
    }

    /// A2: a known plain room gets its marker state event in a later sync's `state`
    /// block, and another in a later sync's timeline (as a state event).
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn marker_arriving_in_a_later_sync_is_seen() {
        let marker_ev = ev(SPACE_ROOM_MARKER_TYPE, "", "@alice:localhost", serde_json::json!({"x": 1}), 50);
        let syncs = vec![
            sync_with(serde_json::json!({PLAIN: room_json(false, false), MARK: room_json(false, false)})),
            sync_with(serde_json::json!({PLAIN: {"timeline": {"events": [], "limited": false}, "state": {"events": [marker_ev.clone()]}}})),
            sync_with(serde_json::json!({MARK: {"timeline": {"events": [marker_ev.clone()], "limited": false}}})),
        ];
        let (before, via_state, via_timeline) = with_client(syncs, |c, log, _acct| Box::pin(async move {
            sync(&c).await;
            let before = probe(&c, &log, PLAIN).await;
            sync(&c).await;
            let via_state = probe(&c, &log, PLAIN).await;
            sync(&c).await;
            let via_timeline = probe(&c, &log, MARK).await;
            (before, via_state, via_timeline)
        })).await;
        assert_eq!(before.0, false, "no marker yet");
        assert_eq!(via_state.0, true, "marker delivered in a later sync's state block");
        assert_eq!(via_timeline.0, true, "marker delivered in a later sync's timeline");
    }

    /// A2b: the probe cache answers once per room, so a probe that finished before
    /// the marker arrived must be dropped when the marker event syncs in.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn cached_probe_follows_a_marker_that_arrives_later() {
        let marker_ev = ev(SPACE_ROOM_MARKER_TYPE, "", "@alice:localhost", serde_json::json!({"x": 1}), 50);
        let syncs = vec![
            sync_with(serde_json::json!({PLAIN: room_json(false, false)})),
            sync_with(serde_json::json!({PLAIN: {"timeline": {"events": [], "limited": false}, "state": {"events": [marker_ev]}}})),
        ];
        let (stale, fresh) = with_client(syncs, |c, log, acct| Box::pin(async move {
            sync(&c).await;
            let room = c.get_room(&RoomId::parse(PLAIN).unwrap()).unwrap();
            schedule_room_probe(&acct, &c, &room);
            for _ in 0..100 { if room_probe_cached(&acct, &room).is_some() { break; } tokio::time::sleep(Duration::from_millis(50)).await; }
            sync(&c).await;
            schedule_room_probe(&acct, &c, &room);
            tokio::time::sleep(Duration::from_millis(200)).await;
            let stale = room_probe_cached(&acct, &room).unwrap().space_marker;
            let fresh = probe(&c, &log, PLAIN).await.0;
            (stale, fresh)
        })).await;
        assert_eq!(fresh, true, "the store has the marker");
        assert_eq!(stale, true, "the cached probe must follow the later marker");
    }

    /// A3: a joined room whose join sync has a limited timeline.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn room_joined_with_a_limited_timeline_probes_right() {
        let mut limited = room_json(true, true);
        limited["timeline"] = serde_json::json!({"events": [ev("m.room.message", "", "@alice:localhost", serde_json::json!({"msgtype": "m.text", "body": "hi"}), 60)
            .as_object().map(|o| { let mut o = o.clone(); o.remove("state_key"); serde_json::Value::Object(o) }).unwrap()],
            "limited": true, "prev_batch": "p0"});
        let syncs = vec![sync_with(serde_json::json!({PLAIN: room_json(false, false)})),
            sync_with(serde_json::json!({LATE: limited}))];
        let (marker, enc, gets) = with_client(syncs, |c, log, _acct| Box::pin(async move {
            sync(&c).await;
            sync(&c).await;
            probe(&c, &log, LATE).await
        })).await;
        assert_eq!((marker, enc), (true, Some(true)), "marker and encryption of a limited-timeline join");
        // Either path is right; the count documents which one runs.
        eprintln!("limited-timeline join: state GETs = {gets}");
    }

    const INV: &str = "!invroom:localhost";

    fn invite_sync() -> serde_json::Value {
        let stripped = |ty: &str, key: &str, content: serde_json::Value| serde_json::json!(
            {"type": ty, "state_key": key, "sender": "@bob:localhost", "content": content});
        serde_json::json!({"rooms": {"invite": {INV: {"invite_state": {"events": [
            stripped("m.room.create", "", serde_json::json!({"creator": "@bob:localhost", "room_version": "10"})),
            stripped("m.room.member", "@alice:localhost", serde_json::json!({"membership": "invite"})),
        ]}}}}})
    }

    fn join_sync_encrypted() -> serde_json::Value {
        sync_with(serde_json::json!({INV: room_json(false, true)}))
    }

    async fn wait_probe(acct: &Arc<AccountState>, room: &Room) {
        for _ in 0..100 {
            if room_probe_cached(acct, room).is_some() { return; }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }

    /// B1: a probe that finished while the room was only INVITED (server said
    /// "no encryption event": 404) must not survive the join whose sync
    /// delivers m.room.encryption.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn probe_cached_at_invite_time_does_not_hide_encryption_after_join() {
        let _inv = INV_LOCK.lock().await;
        let syncs = vec![invite_sync(), join_sync_encrypted()];
        let (at_invite_cached, after_join) = with_client(syncs, |c, _log, acct| Box::pin(async move {
            register_probe_invalidation_handler(&c, acct.clone());
            sync(&c).await;
            let room = c.get_room(&RoomId::parse(INV).unwrap()).expect("invited room");
            let first = room_encrypted_nonblocking(&acct, &c, &room);
            wait_probe(&acct, &room).await;
            let cached = room_probe_cached(&acct, &room).map(|p| p.encrypted);
            sync(&c).await;
            let room = c.get_room(&RoomId::parse(INV).unwrap()).expect("joined room");
            let after = room_encrypted_nonblocking(&acct, &c, &room);
            tokio::time::sleep(Duration::from_millis(300)).await;
            let after2 = room_encrypted_nonblocking(&acct, &c, &room);
            ((first, cached), (after, after2, encryption_state_flag(room.encryption_state())))
        })).await;
        eprintln!("B1 invite-time: {at_invite_cached:?} after join: {after_join:?}");
        assert_eq!(after_join.0.or(after_join.1), Some(true), "joined encrypted room reports is_encrypted=true");
    }

    /// B3: the app accepts the invite (join request answered, room now joined
    /// locally) and renders the room BEFORE the sync that carries its state;
    /// that sync then delivers m.room.encryption.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn render_between_join_call_and_join_sync_does_not_hide_encryption() {
        let _inv = INV_LOCK.lock().await;
        INV_JOINED.store(true, std::sync::atomic::Ordering::SeqCst);
        let syncs = vec![invite_sync(), join_sync_encrypted()];
        let (pre, rows) = with_client(syncs, |c, _log, acct| Box::pin(async move {
            register_probe_invalidation_handler(&c, acct.clone());
            sync(&c).await;
            let id = RoomId::parse(INV).unwrap();
            c.join_room_by_id(&id).await.expect("join");
            let room = c.get_room(&id).expect("room");
            let st = (room.state(), room.is_state_fully_synced(), encryption_state_flag(room.encryption_state()));
            let first = room_encrypted_nonblocking(&acct, &c, &room);
            wait_probe(&acct, &room).await;
            let cached = room_probe_cached(&acct, &room).map(|p| p.encrypted);
            sync(&c).await;
            let room = c.get_room(&id).expect("room");
            let mut rows = Vec::new();
            for _ in 0..10 {
                rows.push(room_encrypted_nonblocking(&acct, &c, &room));
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
            ((format!("{st:?}"), first, cached), rows)
        })).await;
        eprintln!("B3 before join sync: {pre:?}; rows after: {rows:?}");
        assert!(rows.contains(&Some(true)), "{rows:?}");
    }

    /// B4: the invite is listed (a probe runs while only invited; the server
    /// refuses the state read, so the answer is unknown), the app accepts it
    /// (room joined locally, its state not synced yet) and the room is
    /// rendered again before the sync that carries its state. The server now
    /// answers: the room must report is_encrypted=true, not keep the
    /// invite-time unknown answer.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn invite_time_probe_is_not_reused_for_the_joined_room() {
        let _inv = INV_LOCK.lock().await;
        INV_JOINED.store(false, std::sync::atomic::Ordering::SeqCst);
        let syncs = vec![invite_sync(), join_sync_encrypted()];
        let (at_invite, rows) = with_client(syncs, |c, _log, acct| Box::pin(async move {
            register_probe_invalidation_handler(&c, acct.clone());
            sync(&c).await;
            let id = RoomId::parse(INV).unwrap();
            let room = c.get_room(&id).expect("invited room");
            let _ = room_encrypted_nonblocking(&acct, &c, &room);
            wait_probe(&acct, &room).await;
            let at_invite = room_probe_cached(&acct, &room).map(|p| p.encrypted);
            INV_JOINED.store(true, std::sync::atomic::Ordering::SeqCst);
            c.join_room_by_id(&id).await.expect("join");
            let room = c.get_room(&id).expect("room");
            let mut rows = Vec::new();
            for _ in 0..20 {
                rows.push(room_encrypted_nonblocking(&acct, &c, &room));
                tokio::time::sleep(Duration::from_millis(50)).await;
            }
            (at_invite, rows)
        })).await;
        eprintln!("B4 at invite: {at_invite:?}; rows after local join: {rows:?}");
        assert_eq!(at_invite, Some(None), "the invite-time probe was refused");
        assert!(rows.contains(&Some(true)), "joined encrypted room kept the invite-time answer: {rows:?}");
    }
}
// END_ROOM_PROBE_LATE_JOIN_TESTS
