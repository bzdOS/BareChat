// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_ROOM_PROBE_STORE_TESTS
// purpose: The per-room background probe of a joined room whose state came by
//   /sync is answered from the local store: the space marker with no request,
//   the encryption flag with no request when the store holds the event and one
//   read of it otherwise (absence in the store is not "plain"). Counted against a local mock server.
#[cfg(test)]
mod room_probe_store_tests {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use std::ffi::CString;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const MARK: &str = "!markroom:localhost";
    const ENC: &str = "!encroom:localhost";
    const PLAIN: &str = "!plainroom:localhost";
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

    async fn serve(listener: TcpListener, log: Log) {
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
                    let mut status = "200 OK";
                    let body = if path.starts_with("/_matrix/client/v3/sync") {
                        serde_json::json!({"next_batch": "s1", "rooms": {"join": {
                            MARK: room_json(true, false), ENC: room_json(false, true), PLAIN: room_json(false, false)}}}).to_string()
                    } else if method == "GET" && path.contains("/state/") {
                        status = "404 Not Found";
                        "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_string()
                    } else if path.contains("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    } else { "{}".to_string() };
                    let resp = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}", body.len());
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    /// Joined rooms synced by /sync: marker and encryption right, no state GET.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn probe_of_synced_rooms_reads_the_store_and_makes_no_request() {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let log: Log = Arc::new(std::sync::Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, log.clone()));
        let store = std::env::temp_dir().join(format!("bc_probe_store_{}", std::time::SystemTime::now()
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
        let lg = log.clone();
        let out = tokio::task::spawn_blocking(move || {
            let bc = unsafe { &mut *(addr as *mut BareChatClient) };
            let c = bc.client.clone().unwrap();
            bc.rt.block_on(async {
                c.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))).await.expect("sync");
                lg.lock().unwrap().clear();
                let acct = Arc::new(AccountState::default());
                let mut res = Vec::new();
                for id in [MARK, ENC, PLAIN] {
                    let room = c.get_room(&RoomId::parse(id).unwrap()).expect("room");
                    schedule_room_probe(&acct, &c, &room);
                    for _ in 0..100 {
                        if room_probe_cached(&acct, &room).is_some() { break; }
                        tokio::time::sleep(Duration::from_millis(50)).await;
                    }
                    let p = room_probe_cached(&acct, &room).expect("probe finished");
                    res.push((id, p.space_marker, p.encrypted, encryption_state_flag(room.encryption_state())));
                }
                (res, lg.lock().unwrap().clone())
            })
        }).await.unwrap();
        let (res, requests) = out;
        // The room that holds the event is answered from the store with no
        // request. A room whose store has no event is not taken as plain on
        // that evidence: one read of the encryption event per such room, and
        // only the server's 404 makes it plain. The space marker is never asked.
        let probe_gets: Vec<_> = requests.iter().filter(|r| r.contains("/state/")).collect();
        let enc_reads = |room: &str| probe_gets.iter().filter(|r| r.contains(room.trim_start_matches('!').split(':').next().unwrap()) && r.contains("m.room.encryption")).count();
        assert_eq!(probe_gets.len(), 2, "probe requests: {probe_gets:?}");
        assert_eq!(enc_reads(ENC), 0, "{probe_gets:?}");
        assert_eq!(enc_reads(MARK), 1, "{probe_gets:?}");
        assert_eq!(enc_reads(PLAIN), 1, "{probe_gets:?}");
        assert_eq!(res[0], (MARK, true, Some(false), Some(false)));
        assert_eq!(res[1], (ENC, false, Some(true), Some(true)));
        // The server's 404 is what makes the plain rooms plain, and the read
        // also settles the SDK's own flag for them; the encrypted room's flag
        // came from its synced event.
        assert_eq!(res[2], (PLAIN, false, Some(false), Some(false)));
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
    }
}
// END_ROOM_PROBE_STORE_TESTS
