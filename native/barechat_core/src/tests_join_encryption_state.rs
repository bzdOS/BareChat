// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// A user accepts an invite to an encrypted room and opens the chat at once,
// before the sync that carries the join has arrived. The chat must still
// learn that the room is encrypted: from its open-time read of the room's
// encryption state, and from the room JSON of the sync ticks that follow.
// The fake homeserver sends the room first as an invite (stripped state with
// `m.room.encryption`, as a server does by default), then answers the join,
// then serves a join sync and a sync with a timeline message.
#[cfg(test)]
mod join_encryption_state {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use serde_json::Value;
    use std::sync::atomic::{AtomicU32, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Which interleaving a run exercises.
    #[derive(Clone, Copy, Default)]
    struct Mode {
        /// the state read answers 403 until the join sync was served
        refuse_until_join_sync: bool,
        /// the invite's stripped state lacks `m.room.encryption`
        no_invite_enc: bool,
        /// the join sync carries the room's state events in the timeline
        /// (empty `state` block), as a server does for an unlimited timeline
        state_in_timeline: bool,
    }

    const ROOM: &str = "!joinenc:localhost";

    fn ev(ty: &str, sk: Option<&str>, sender: &str, n: u32, c: Value) -> Value {
        let mut e = serde_json::json!({"type": ty, "sender": sender, "event_id": format!("$ev{n}:localhost"),
            "origin_server_ts": 1_700_000_000_000i64 + n as i64, "content": c});
        if let Some(s) = sk { e["state_key"] = s.into(); }
        e
    }

    fn enc_content() -> Value { serde_json::json!({"algorithm": "m.megolm.v1.aes-sha2"}) }

    /// Sync number `n` (0 invite, 1 join, 2 message).
    fn sync_body(n: u32, m: Mode) -> String {
        let alice = "@alice:localhost";
        let bob = "@bob:localhost";
        let state = || vec![
            ev("m.room.create", Some(""), bob, 1, serde_json::json!({"creator": bob, "room_version": "10"})),
            ev("m.room.member", Some(bob), bob, 2, serde_json::json!({"membership": "join"})),
            ev("m.room.member", Some(alice), bob, 3, serde_json::json!({"membership": "join"})),
            ev("m.room.encryption", Some(""), bob, 4, enc_content()),
        ];
        match n {
            0 => {
                let mut stripped: Vec<Value> = vec![
                    serde_json::json!({"type": "m.room.create", "state_key": "", "sender": bob, "content": {"creator": bob, "room_version": "10"}}),
                    serde_json::json!({"type": "m.room.encryption", "state_key": "", "sender": bob, "content": enc_content()}),
                    serde_json::json!({"type": "m.room.member", "state_key": alice, "sender": bob, "content": {"membership": "invite"}}),
                ];
                if m.no_invite_enc { stripped.retain(|e| e["type"] != "m.room.encryption"); }
                serde_json::json!({"next_batch": "s_je_0", "rooms": {"invite": {ROOM: {"invite_state": {"events": stripped}}}}}).to_string()
            }
            1 if m.state_in_timeline => serde_json::json!({"next_batch": "s_je_1", "rooms": {"join": {ROOM: {
                "state": {"events": []},
                "timeline": {"limited": false, "events": state()},
                "summary": {"m.joined_member_count": 2},
            }}}}).to_string(),
            1 => serde_json::json!({"next_batch": "s_je_1", "rooms": {"join": {ROOM: {
                "state": {"events": state()},
                "timeline": {"limited": false, "events": []},
                "summary": {"m.joined_member_count": 2},
            }}}}).to_string(),
            _ => serde_json::json!({"next_batch": "s_je_2", "rooms": {"join": {ROOM: {
                "timeline": {"limited": false, "events": [
                    ev("m.room.message", None, bob, 9, serde_json::json!({"msgtype": "m.text", "body": "hello"})),
                ]},
            }}}}).to_string(),
        }
    }

    /// `refuse_while_invited`: the state read answers 403 until the join sync
    /// has been served (a server may refuse it for a non-member).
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
                        if m.refuse_until_join_sync && syncs.load(Ordering::SeqCst) < 2 {
                            status = "403 Forbidden";
                            "{\"errcode\":\"M_FORBIDDEN\",\"error\":\"not in room\"}".to_string()
                        } else { enc_content().to_string() }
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

    /// Wait until no probe of the account is running.
    async fn probes_idle(st: &Arc<AccountState>) {
        for _ in 0..100 {
            if st.room_probes_in_flight.lock().unwrap_or_else(|p| p.into_inner()).is_empty() { return; }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("room probe never finished");
    }

    async fn run(tag: &str, m: Mode) {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let syncs = Arc::new(AtomicU32::new(0));
        let server = tokio::spawn(serve(listener, syncs.clone(), m));
        let dir = std::env::temp_dir().join(format!("bc_joinenc_{tag}_{}",
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&dir).unwrap();
        let client = Client::builder().homeserver_url(&hs_url).sqlite_store(&dir, None).handle_refresh_tokens().build().await.unwrap();
        client.restore_session(MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "JOINENCDEV".into() },
            tokens: SessionTokens { access_token: "tok_je".into(), refresh_token: None },
        }).await.unwrap();
        if let Some(ec) = client.event_cache() { let _ = ec.subscribe_to_room_generic_updates(); }
        let st = AccountState::shared();
        register_probe_invalidation_handler(&client, st.clone());
        let id = RoomId::parse(ROOM).unwrap();
        let sync = |c: Client| async move {
            tokio::time::timeout(Duration::from_secs(30),
                c.sync_once(SyncSettings::default().timeout(Duration::from_secs(0)))).await.expect("sync timeout").expect("sync")
        };

        // The room arrives as an invite; the room list is drawn meanwhile.
        sync(client.clone()).await;
        let room = client.get_room(&id).expect("invited room");
        let _ = room_to_json_async(&st, &client, &room).await;
        probes_idle(&st).await;

        // The invite is accepted and the chat is opened at once.
        client.join_room_by_id(&id).await.expect("join");
        let room = client.get_room(&id).expect("joined room");
        let opened = tokio::time::timeout(Duration::from_secs(20), state_event_json(&room, "m.room.encryption")).await.expect("open read").expect("state");
        let opened: Value = serde_json::from_str(&opened).unwrap();
        if !m.refuse_until_join_sync && !m.no_invite_enc {
            assert!(opened["algorithm"].is_string(), "{tag}: open-time encryption read before the join sync has no algorithm: {opened}");
        }
        // The room list is drawn before the join sync too.
        let _ = room_to_json_async(&st, &client, &room).await;
        probes_idle(&st).await;

        // The join sync.
        let before = member_count_snapshot(&client);
        let resp = sync(client.clone()).await;
        let update = resp.rooms.joined.get(&id).expect("room in the join sync");
        let room = client.get_room(&id).expect("room");
        let _ = joined_room_json_async(&st, &client, &room, update, before.get(&id).copied()).await;
        probes_idle(&st).await;
        let j = joined_room_json_async(&st, &client, &room, update, before.get(&id).copied()).await;
        assert_eq!(j.get("is_encrypted"), Some(&serde_json::json!(true)), "{tag}: room JSON after the join sync lacks is_encrypted: {j}");
        let opened = state_event_json(&room, "m.room.encryption").await.expect("state");
        let opened: Value = serde_json::from_str(&opened).unwrap();
        assert!(opened["algorithm"].is_string(), "{tag}: encryption read after the join sync has no algorithm: {opened}");

        // The sync with the peer's message.
        let before = member_count_snapshot(&client);
        let resp = sync(client.clone()).await;
        let update = resp.rooms.joined.get(&id).expect("room in the message sync");
        let _ = joined_room_json_async(&st, &client, &room, update, before.get(&id).copied()).await;
        probes_idle(&st).await;
        let j = joined_room_json_async(&st, &client, &room, update, before.get(&id).copied()).await;
        assert_eq!(j.get("is_encrypted"), Some(&serde_json::json!(true)), "{tag}: room JSON on the message tick lacks is_encrypted: {j}");

        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn chat_opened_before_join_sync_learns_encryption() { run("open", Mode::default()).await; }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn chat_opened_before_join_sync_learns_encryption_when_server_refuses_while_invited() {
        run("refuse", Mode { refuse_until_join_sync: true, ..Default::default() }).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn invite_without_stripped_encryption() {
        run("noinv", Mode { no_invite_enc: true, ..Default::default() }).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn join_sync_state_in_timeline() {
        run("tl", Mode { state_in_timeline: true, ..Default::default() }).await;
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn invite_without_encryption_and_state_in_timeline() {
        run("noinv_tl", Mode { no_invite_enc: true, state_in_timeline: true, ..Default::default() }).await;
    }
}
