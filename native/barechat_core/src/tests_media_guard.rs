// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// A media send into an encrypted room must run the same e2ee guards as the
// text send: a room whose other member has zero known devices fails with the
// zero-recipient error before anything is queued. Offline, against a mock
// homeserver that serves one room and answers /keys/query with no devices.
#[cfg(test)]
mod media_guard {
    use super::*;
    use crate::e2ee_guard::ZERO_RECIPIENT_DEVICES_ERROR;
    use crate::media_send::{run_media_send, MediaSendArgs, MediaSendOutcome};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    fn respond(body: &str) -> String {
        format!("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}", body.len())
    }

    fn sync_body(room_id: &str, alice: &str, bob: Option<&str>, encrypted: bool) -> String {
        let ev = |ty: &str, sk: &str, sender: &str, n: u32, c: serde_json::Value| serde_json::json!({
            "type": ty, "state_key": sk, "sender": sender, "event_id": format!("$ev{n}:localhost"),
            "origin_server_ts": 1000 + n, "content": c});
        let mut events = vec![
            ev("m.room.create", "", alice, 1, serde_json::json!({"creator": alice, "room_version": "10"})),
            ev("m.room.member", alice, alice, 2, serde_json::json!({"membership": "join"})),
        ];
        if let Some(b) = bob { events.push(ev("m.room.member", b, b, 3, serde_json::json!({"membership": "join"}))); }
        if encrypted { events.push(ev("m.room.encryption", "", alice, 4, serde_json::json!({"algorithm": "m.megolm.v1.aes-sha2"}))); }
        serde_json::json!({"next_batch": "s1", "rooms": {"join": {room_id: {
            "state": {"events": events}, "timeline": {"events": [], "limited": false}}}}}).to_string()
    }

    async fn conn(mut socket: tokio::net::TcpStream, first_sync: String, uploads: Arc<std::sync::atomic::AtomicUsize>, synced: Arc<std::sync::atomic::AtomicBool>) {
        let mut buf = vec![0u8; 16384];
        let mut pending: Vec<u8> = Vec::new();
        loop {
            let header_end = loop {
                if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
            };
            let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
            let len: usize = head.lines()
                .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                .and_then(|v| v.parse().ok()).unwrap_or(0);
            while pending.len() < header_end + len {
                match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
            }
            pending.drain(..header_end + len);
            let path = head.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
            let out = if path.contains("/keys/upload") {
                respond("{\"one_time_key_counts\":{\"signed_curve25519\":50}}")
            } else if path.contains("/keys/query") {
                respond("{\"device_keys\":{},\"failures\":{}}")
            } else if path.contains("/media/") && path.contains("upload") {
                uploads.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                respond("{\"content_uri\":\"mxc://localhost/abc\"}")
            } else if path.contains("/sync") {
                if synced.load(std::sync::atomic::Ordering::SeqCst) { respond("{\"next_batch\":\"s2\",\"rooms\":{\"join\":{}}}") }
                else { synced.store(true, std::sync::atomic::Ordering::SeqCst); respond(&first_sync) }
            } else if path.contains("/account_data/") && head.starts_with("GET") {
                {
                let b = "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"none\"}";
                format!("HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{b}", b.len())
            }
            } else {
                respond("{\"versions\":[\"v1.1\"],\"unstable_features\":{}}")
            };
            if socket.write_all(out.as_bytes()).await.is_err() { return; }
            let _ = socket.flush().await;
        }
    }

    struct Fixture {
        room: Room,
        uploads: Arc<std::sync::atomic::AtomicUsize>,
        server: tokio::task::JoinHandle<()>,
        dir: std::path::PathBuf,
        _client: matrix_sdk::Client,
    }
    impl Drop for Fixture {
        fn drop(&mut self) { self.server.abort(); let _ = std::fs::remove_dir_all(&self.dir); }
    }

    async fn fixture(label: &str, with_bob: bool, encrypted: bool) -> Fixture {
        let alice = format!("@mg_alice_{label}:localhost");
        let bob = format!("@mg_bob_{label}:localhost");
        let room_id = format!("!mg_{label}:localhost");
        let body = sync_body(&room_id, &alice, with_bob.then_some(bob.as_str()), encrypted);
        let uploads = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let url = format!("http://{}", listener.local_addr().unwrap());
        let up = uploads.clone();
        let synced = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let server = tokio::spawn(async move {
            loop {
                let (socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
                tokio::spawn(conn(socket, body.clone(), up.clone(), synced.clone()));
            }
        });
        let dir = std::env::temp_dir().join(format!("bc_media_guard_{label}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = matrix_sdk::Client::builder().homeserver_url(&url).sqlite_store(&dir, None)
            .build().await.expect("client builds offline");
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse(&alice).unwrap(),
                device_id: format!("MGALICE{label}").to_uppercase().into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok".into(), refresh_token: None },
        }).await.expect("restore session");
        tokio::time::timeout(Duration::from_secs(30),
            client.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))))
            .await.expect("sync in time").expect("sync ok");
        let room = client.get_room(&RoomId::parse(&room_id).unwrap()).expect("room synced");
        assert_eq!(room.encryption_state().is_encrypted(), encrypted);
        Fixture { room, uploads, server, dir, _client: client }
    }

    fn args() -> MediaSendArgs {
        MediaSendArgs {
            fname: "a.txt".into(),
            mime: "text/plain".parse().unwrap(),
            data: b"hello".to_vec(),
            config: matrix_sdk::attachment::AttachmentConfig::new(),
            note: None,
            send_token: None,
        }
    }

    async fn queued_count(room: &Room) -> usize {
        let (local, _rx) = room.send_queue().subscribe().await.expect("subscribe");
        local.len()
    }

    /// (a) The other member has zero known devices: the send fails with the
    /// zero-recipient error, nothing is uploaded and nothing is queued.
    #[tokio::test]
    async fn zero_recipient_devices_blocks_media_send_before_upload_or_queue() {
        let st = AccountState::shared();
        let f = fixture("zero", true, true).await;
        let r = run_media_send(st, f.room.clone(), args(), Duration::from_secs(20), Duration::ZERO).await;
        match r {
            Err(e) => assert!(e.contains("zero_recipient_devices"), "wrong error: {e}"),
            Ok(o) => panic!("expected zero_recipient_devices error, got Ok({})", match o {
                MediaSendOutcome::Sent(..) => "Sent", MediaSendOutcome::Queued(_) => "Queued", MediaSendOutcome::Cancelled => "Cancelled" }),
        }
        assert_eq!(f.uploads.load(std::sync::atomic::Ordering::SeqCst), 0, "nothing uploaded");
        assert_eq!(queued_count(&f.room).await, 0, "nothing queued");
        assert!(ZERO_RECIPIENT_DEVICES_ERROR.contains("zero_recipient_devices"));
    }

    /// (b) A plain room and an encrypted room with nobody else in it: the
    /// guard does not fire; whatever the send does, it is not that error.
    #[tokio::test]
    async fn plain_room_and_alone_room_have_no_guard_error() {
        for (label, with_bob, enc) in [("plain", true, false), ("alone", false, true)] {
            let st = AccountState::shared();
            let f = fixture(label, with_bob, enc).await;
            let r = run_media_send(st, f.room.clone(), args(), Duration::from_millis(1500), Duration::ZERO).await;
            if let Err(e) = r {
                assert!(!e.contains("zero_recipient_devices") && !e.contains("no_olm"), "{label}: guard fired: {e}");
            }
            assert_eq!(queued_count(&f.room).await.min(1), 1, "{label}: send reached the queue");
        }
    }
}
