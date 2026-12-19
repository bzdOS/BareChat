// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// A user accepts an invite to an encrypted room. The sync that carries the
// join puts the room under `rooms.join` (so the SDK marks its state as fully
// synced) but delivers no `m.room.encryption` event yet: the server sends it
// in a later sync. The server still answers a state read for the event with
// the event. In that window no room row may say `is_encrypted: false`: the
// absence of the event in the local store is not the server saying the room
// is plain. A field that is absent is fine; `true` is fine.
#[cfg(test)]
mod join_without_encryption_event {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use serde_json::Value;
    use std::sync::atomic::{AtomicU32, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Which interleaving a run exercises.
    #[derive(Clone, Copy, Default)]
    struct Mode {
        /// the join sync lists the room with the state events minus
        /// `m.room.encryption` in the timeline instead of the `state` block
        state_in_timeline: bool,
        /// the join sync carries no state or timeline events at all
        bare_join: bool,
    }

    const ROOM: &str = "!joinnoenc:localhost";

    fn ev(ty: &str, sk: Option<&str>, sender: &str, n: u32, c: Value) -> Value {
        let mut e = serde_json::json!({"type": ty, "sender": sender, "event_id": format!("$nev{n}:localhost"),
            "origin_server_ts": 1_700_000_000_000i64 + n as i64, "content": c});
        if let Some(s) = sk { e["state_key"] = s.into(); }
        e
    }

    fn enc_content() -> Value { serde_json::json!({"algorithm": "m.megolm.v1.aes-sha2"}) }

    /// Sync number `n` (0 invite, 1 join without the encryption event,
    /// 2 the encryption event arrives).
    fn sync_body(n: u32, m: Mode) -> String {
        let alice = "@alice:localhost";
        let bob = "@bob:localhost";
        let base = || vec![
            ev("m.room.create", Some(""), bob, 1, serde_json::json!({"creator": bob, "room_version": "10"})),
            ev("m.room.member", Some(bob), bob, 2, serde_json::json!({"membership": "join"})),
            ev("m.room.member", Some(alice), bob, 3, serde_json::json!({"membership": "join"})),
        ];
        match n {
            0 => serde_json::json!({"next_batch": "s_jn_0", "rooms": {"invite": {ROOM: {"invite_state": {"events": [
                {"type": "m.room.create", "state_key": "", "sender": bob, "content": {"creator": bob, "room_version": "10"}},
                {"type": "m.room.member", "state_key": alice, "sender": bob, "content": {"membership": "invite"}},
            ]}}}}}).to_string(),
            1 if m.bare_join => serde_json::json!({"next_batch": "s_jn_1", "rooms": {"join": {ROOM: {
                "summary": {"m.joined_member_count": 2},
            }}}}).to_string(),
            1 if m.state_in_timeline => serde_json::json!({"next_batch": "s_jn_1", "rooms": {"join": {ROOM: {
                "state": {"events": []},
                "timeline": {"limited": false, "events": base()},
                "summary": {"m.joined_member_count": 2},
            }}}}).to_string(),
            1 => serde_json::json!({"next_batch": "s_jn_1", "rooms": {"join": {ROOM: {
                "state": {"events": base()},
                "timeline": {"limited": false, "events": []},
                "summary": {"m.joined_member_count": 2},
            }}}}).to_string(),
            _ => serde_json::json!({"next_batch": "s_jn_2", "rooms": {"join": {ROOM: {
                "timeline": {"limited": false, "events": [
                    ev("m.room.encryption", Some(""), bob, 4, enc_content()),
                ]},
            }}}}).to_string(),
        }
    }

    /// The homeserver: the state read for the encryption event always answers
    /// with the event, as the server of an encrypted room does.
    async fn serve(listener: TcpListener, syncs: Arc<AtomicU32>, m: Mode) {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let syncs = syncs.clone();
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
                    let mut it = head.lines().next().unwrap_or("").split_whitespace();
                    let method = it.next().unwrap_or("").to_string();
                    let path = it.next().unwrap_or("").to_string();
                    let mut status = "200 OK";
                    let body = if path.starts_with("/_matrix/client/v3/sync") {
                        let n = syncs.fetch_add(1, Ordering::SeqCst);
                        sync_body(n, m)
                    } else if method == "POST" && path.contains("/join") {
                        serde_json::json!({"room_id": ROOM}).to_string()
                    } else if method == "GET" && path.contains("/state/m.room.encryption") {
                        enc_content().to_string()
                    } else if method == "GET" && (path.contains("/state/") || path.contains("/account_data/")) {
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

    async fn probes_idle(st: &Arc<AccountState>) {
        for _ in 0..100 {
            if st.room_probes_in_flight.lock().unwrap_or_else(|p| p.into_inner()).is_empty() { return; }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("room probe never finished");
    }

    /// No row of the window may say the room is plain.
    fn assert_not_plain(tag: &str, what: &str, j: &Value) {
        assert_ne!(j.get("is_encrypted"), Some(&serde_json::json!(false)),
            "{tag}: {what}: row says is_encrypted:false for a room the server holds encrypted: {j}");
    }

    async fn run(tag: &str, m: Mode) {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let syncs = Arc::new(AtomicU32::new(0));
        let server = tokio::spawn(serve(listener, syncs.clone(), m));
        let dir = std::env::temp_dir().join(format!("bc_joinnoenc_{tag}_{}",
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&dir).unwrap();
        let client = Client::builder().homeserver_url(&hs_url).sqlite_store(&dir, None).handle_refresh_tokens().build().await.unwrap();
        client.restore_session(MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "JOINNOENCDEV".into() },
            tokens: SessionTokens { access_token: "tok_jn".into(), refresh_token: None },
        }).await.unwrap();
        if let Some(ec) = client.event_cache() { let _ = ec.subscribe_to_room_generic_updates(); }
        let st = AccountState::shared();
        register_probe_invalidation_handler(&client, st.clone());
        let id = RoomId::parse(ROOM).unwrap();
        let sync = |c: Client| async move {
            tokio::time::timeout(Duration::from_secs(30),
                c.sync_once(SyncSettings::default().timeout(Duration::from_secs(0)))).await.expect("sync timeout").expect("sync")
        };

        sync(client.clone()).await;
        client.join_room_by_id(&id).await.expect("join");

        // The join sync: the room is listed, its encryption event is not.
        let before = member_count_snapshot(&client);
        let resp = sync(client.clone()).await;
        let update = resp.rooms.joined.get(&id).expect("room in the join sync");
        let room = client.get_room(&id).expect("room");
        // Every row drawn in the window, before and after the background
        // probe has finished, plain rooms included.
        for round in 0..3 {
            let j = joined_room_json_async(&st, &client, &room, update, before.get(&id).copied()).await;
            assert_not_plain(tag, &format!("join sync row, round {round}"), &j);
            let j = room_to_json_async(&st, &client, &room).await;
            assert_not_plain(tag, &format!("room list row, round {round}"), &j);
            probes_idle(&st).await;
        }

        // The sync that brings the encryption event: the row now says true.
        let before = member_count_snapshot(&client);
        let resp = sync(client.clone()).await;
        let update = resp.rooms.joined.get(&id).expect("room in the encryption sync");
        let _ = joined_room_json_async(&st, &client, &room, update, before.get(&id).copied()).await;
        probes_idle(&st).await;
        let j = joined_room_json_async(&st, &client, &room, update, before.get(&id).copied()).await;
        assert_eq!(j.get("is_encrypted"), Some(&serde_json::json!(true)), "{tag}: row after the encryption sync lacks is_encrypted: {j}");

        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn join_sync_without_encryption_event_state_block() { run("state", Mode::default()).await; }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn join_sync_without_encryption_event_timeline_state() {
        run("tl", Mode { state_in_timeline: true, ..Default::default() }).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn bare_join_sync() { run("bare", Mode { bare_join: true, ..Default::default() }).await; }
}
