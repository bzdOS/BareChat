// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// The send guard's second chance: when the device refresh before the count
// failed, timed out or was skipped, a zero count is not final — one forced
// refresh with a longer budget runs first. Offline against a mock
// homeserver that serves one encrypted room with the sender and one peer,
// and answers /keys/query from a script.
#[cfg(test)]
mod zero_recipient_retry {
    use super::*;
    use crate::e2ee_guard::{guard_recipient_devices, guard_recipient_devices_with, RECIPIENT_FORCED_REFRESH_BUDGET};
    use std::collections::VecDeque;
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    #[derive(Clone, Copy, Debug)]
    enum Answer {
        /// 200 with no devices for anyone.
        Empty,
        /// 400 error (a 5xx would be retried inside the HTTP client and never reach the guard).
        Error,
        /// Wait this many ms, then the peer's device.
        SlowPeer(u64),
        /// 200 with the peer's device.
        Peer,
    }

    struct Hs {
        room_id: String,
        alice: String,
        bob: String,
        bob_device: String,
        bob_device_keys: serde_json::Value,
        /// Optional second peer whose /keys/query always answers at once with its device.
        carol: Option<(String, String, serde_json::Value)>,
        script: Mutex<VecDeque<Answer>>,
        peer_queries: Mutex<usize>,
        synced: Mutex<bool>,
    }

    fn respond(status: &str, body: &str) -> String {
        format!(
            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
            body.len()
        )
    }

    fn sync_body(hs: &Hs) -> String {
        let ev = |ty: &str, state_key: &str, sender: &str, n: u32, content: serde_json::Value| {
            serde_json::json!({"type": ty, "state_key": state_key, "sender": sender,
                "event_id": format!("$ev{n}:localhost"), "origin_server_ts": 1000 + n, "content": content})
        };
        let mut events = vec![
            ev("m.room.create", "", &hs.alice, 1, serde_json::json!({"creator": hs.alice, "room_version": "10"})),
            ev("m.room.member", &hs.alice, &hs.alice, 2, serde_json::json!({"membership": "join"})),
            ev("m.room.member", &hs.bob, &hs.bob, 3, serde_json::json!({"membership": "join"})),
            ev("m.room.encryption", "", &hs.alice, 4, serde_json::json!({"algorithm": "m.megolm.v1.aes-sha2"})),
        ];
        if let Some((c, _, _)) = &hs.carol {
            events.push(ev("m.room.member", c, c, 5, serde_json::json!({"membership": "join"})));
        }
        serde_json::json!({"next_batch": "s1", "rooms": {"join": {hs.room_id.clone(): {
            "state": {"events": events}, "timeline": {"events": [], "limited": false}}}}})
        .to_string()
    }

    async fn conn(mut socket: tokio::net::TcpStream, hs: Arc<Hs>) {
        let mut buf = vec![0u8; 16384];
        let mut pending: Vec<u8> = Vec::new();
        loop {
            let header_end = loop {
                if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                match socket.read(&mut buf).await {
                    Ok(0) | Err(_) => return,
                    Ok(n) => pending.extend_from_slice(&buf[..n]),
                }
            };
            let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
            let len: usize = head.lines()
                .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                .and_then(|v| v.parse().ok()).unwrap_or(0);
            while pending.len() < header_end + len {
                match socket.read(&mut buf).await {
                    Ok(0) | Err(_) => return,
                    Ok(n) => pending.extend_from_slice(&buf[..n]),
                }
            }
            let body = String::from_utf8_lossy(&pending[header_end..header_end + len]).to_string();
            pending.drain(..header_end + len);
            let path = head.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
            let out = if path.contains("/keys/upload") {
                respond("200 OK", "{\"one_time_key_counts\":{\"signed_curve25519\":50}}")
            } else if path.contains("/keys/query") {
                if body.contains(&hs.bob) {
                    *hs.peer_queries.lock().unwrap() += 1;
                    let answer = hs.script.lock().unwrap().pop_front().unwrap_or(Answer::Empty);
                    let peer = serde_json::json!({"device_keys": {hs.bob.clone(): {hs.bob_device.clone(): hs.bob_device_keys}}, "failures": {}}).to_string();
                    match answer {
                        Answer::Empty => respond("200 OK", "{\"device_keys\":{},\"failures\":{}}"),
                        Answer::Error => respond("400 Bad Request", "{\"errcode\":\"M_UNKNOWN\",\"error\":\"boom\"}"),
                        Answer::Peer => respond("200 OK", &peer),
                        Answer::SlowPeer(ms) => {
                            tokio::time::sleep(Duration::from_millis(ms)).await;
                            respond("200 OK", &peer)
                        }
                    }
                } else if let Some((c, cd, ck)) = hs.carol.as_ref().filter(|(c, _, _)| body.contains(c.as_str())) {
                    respond("200 OK", &serde_json::json!({"device_keys": {c.clone(): {cd.clone(): ck}}, "failures": {}}).to_string())
                } else {
                    respond("200 OK", "{\"device_keys\":{},\"failures\":{}}")
                }
            } else if path.contains("/sync") {
                let mut s = hs.synced.lock().unwrap();
                if *s {
                    respond("200 OK", "{\"next_batch\":\"s2\",\"rooms\":{\"join\":{}}}")
                } else {
                    *s = true;
                    respond("200 OK", &sync_body(&hs))
                }
            } else if path.contains("/account_data/") && head.starts_with("GET") {
                respond("404 Not Found", "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"none\"}")
            } else {
                respond("200 OK", "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}")
            };
            if socket.write_all(out.as_bytes()).await.is_err() { return; }
            let _ = socket.flush().await;
        }
    }

    /// The peer's real, self-signed device keys, produced by a second
    /// OlmMachine so the machine under test accepts them.
    async fn peer_device_keys(user: &str, device: &str) -> serde_json::Value {
        let machine = matrix_sdk_crypto::OlmMachine::new(
            &UserId::parse(user).unwrap(), device.try_into().unwrap()).await;
        for r in machine.outgoing_requests().await.unwrap() {
            if let matrix_sdk_crypto::types::requests::AnyOutgoingRequest::KeysUpload(u) = r.request() {
                let keys = u.device_keys.as_ref().expect("device keys in upload");
                return serde_json::from_str(keys.json().get()).unwrap();
            }
        }
        panic!("no keys upload request");
    }

    struct Fixture {
        hs: Arc<Hs>,
        room: Room,
        server: tokio::task::JoinHandle<()>,
        dir: std::path::PathBuf,
        _client: matrix_sdk::Client,
    }

    impl Drop for Fixture {
        fn drop(&mut self) {
            self.server.abort();
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    async fn fixture(label: &str) -> Fixture { fixture_with(label, false).await }

    async fn fixture_with(label: &str, with_carol: bool) -> Fixture {
        let alice = format!("@zr_alice_{label}:localhost");
        let bob = format!("@zr_bob_{label}:localhost");
        let bob_device = format!("ZRBOB{label}").to_uppercase();
        let hs = Arc::new(Hs {
            room_id: format!("!zr_{label}:localhost"),
            alice: alice.clone(),
            bob: bob.clone(),
            bob_device: bob_device.clone(),
            bob_device_keys: peer_device_keys(&bob, &bob_device).await,
            carol: if with_carol {
                let c = format!("@zr_carol_{label}:localhost");
                let d = format!("ZRCAROL{label}").to_uppercase();
                let k = peer_device_keys(&c, &d).await;
                Some((c, d, k))
            } else { None },
            script: Mutex::new(VecDeque::new()),
            peer_queries: Mutex::new(0),
            synced: Mutex::new(false),
        });
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let url = format!("http://{}", listener.local_addr().unwrap());
        let h2 = hs.clone();
        let server = tokio::spawn(async move {
            loop {
                let (socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
                tokio::spawn(conn(socket, h2.clone()));
            }
        });
        let dir = std::env::temp_dir().join(format!("bc_zero_recipient_retry_{label}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = matrix_sdk::Client::builder()
            .homeserver_url(&url)
            .sqlite_store(&dir, None)
            .build().await.expect("client builds offline");
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse(&alice).unwrap(),
                device_id: format!("ZRALICE{label}").to_uppercase().into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok".into(), refresh_token: None },
        }).await.expect("restore session");
        tokio::time::timeout(Duration::from_secs(30),
            client.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))))
            .await.expect("sync in time").expect("sync ok");
        let room_id = RoomId::parse(&hs.room_id).unwrap();
        let room = client.get_room(&room_id).expect("room synced");
        assert!(room.encryption_state().is_encrypted(), "mock room must be encrypted");
        Fixture { hs, room, server, dir, _client: client }
    }

    #[derive(Clone, Default)]
    struct Capture(Arc<Mutex<Vec<u8>>>);
    impl std::io::Write for Capture {
        fn write(&mut self, d: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().extend_from_slice(d);
            Ok(d.len())
        }
        fn flush(&mut self) -> std::io::Result<()> { Ok(()) }
    }
    impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for Capture {
        type Writer = Capture;
        fn make_writer(&'a self) -> Capture { self.clone() }
    }

    fn capture_logs() -> (Capture, tracing::subscriber::DefaultGuard) {
        let cap = Capture::default();
        let sub = tracing_subscriber::fmt().with_ansi(false).with_writer(cap.clone())
            .with_max_level(tracing::Level::WARN).finish();
        (cap, tracing::subscriber::set_default(sub))
    }

    fn logged(cap: &Capture) -> String {
        String::from_utf8_lossy(&cap.0.lock().unwrap()).to_string()
    }

    /// Case 1: the first query errors, the second answers with the peer's
    /// device: the guard must let the send through.
    #[tokio::test]
    async fn first_query_error_then_peer_device_is_not_zero_recipients() {
        let st = AccountState::shared();
        let (cap, _g) = capture_logs();
        let f = fixture("err").await;
        let before = *f.hs.peer_queries.lock().unwrap();
        *f.hs.script.lock().unwrap() = VecDeque::from([Answer::Error, Answer::Peer]);
        let check = guard_recipient_devices(&st, &f.room).await;
        let asked = *f.hs.peer_queries.lock().unwrap() - before;
        assert_eq!(check, RecipientDeviceCheck::HasRecipients, "log: {}", logged(&cap));
        assert_eq!(asked, 2, "one failed query and one forced retry, no loop");
        assert!(!logged(&cap).contains("zero_recipient_devices"), "no diagnostic on success");
    }

    /// Case 1, slow variant: the first query outlasts the first budget (cut
    /// short here to keep the test quick), the forced one answers.
    #[tokio::test]
    async fn first_query_timeout_then_peer_device_is_not_zero_recipients() {
        let st = AccountState::shared();
        let f = fixture("slow").await;
        *f.hs.script.lock().unwrap() = VecDeque::from([Answer::SlowPeer(3000), Answer::Peer]);
        let check = guard_recipient_devices_with(&st, &f.room, Duration::from_millis(800), RECIPIENT_FORCED_REFRESH_BUDGET).await;
        assert_eq!(check, RecipientDeviceCheck::HasRecipients);
    }

    /// Case 2: the server never knows a device. First pass answered (so no
    /// retry), the second send finds the member fresh and retries once; both
    /// end in ZeroRecipients, bounded, with one counts-only warn line.
    #[tokio::test]
    async fn always_empty_is_zero_recipients_with_one_diagnostic_line() {
        let st = AccountState::shared();
        let (cap, _g) = capture_logs();
        let f = fixture("empty").await;
        let t = std::time::Instant::now();
        assert_eq!(guard_recipient_devices(&st, &f.room).await, RecipientDeviceCheck::ZeroRecipients);
        let q1 = *f.hs.peer_queries.lock().unwrap();
        assert_eq!(guard_recipient_devices(&st, &f.room).await, RecipientDeviceCheck::ZeroRecipients);
        let q2 = *f.hs.peer_queries.lock().unwrap();
        assert_eq!(q2 - q1, 1, "second guard: member fresh, exactly one forced query");
        assert!(t.elapsed() < Duration::from_secs(20), "bounded wait");
        let text = logged(&cap);
        let lines: Vec<&str> = text.lines().filter(|l| l.contains("zero_recipient_devices")).collect();
        assert_eq!(lines.len(), 2, "one line per guard call: {text}");
        assert!(lines[0].contains("WARN"), "{}", lines[0]);
        assert!(lines[0].contains("members=1 devices=[0] first_refresh=[ok]"), "{}", lines[0]);
        assert!(lines[0].contains("forced_refresh=none"), "{}", lines[0]);
        assert!(lines[1].contains("first_refresh=[fresh]"), "{}", lines[1]);
        assert!(lines[1].contains("forced_refresh=[ok]"), "{}", lines[1]);
        assert!(lines[1].contains("elapsed_ms="), "{}", lines[1]);
        assert!(!text.contains(&f.hs.bob) && !text.contains(&f.hs.bob_device) && !text.contains(&f.hs.alice),
            "no identifiers in the line: {text}");
    }

    /// Two members: one with devices already known, the other (bob) whose
    /// first /keys/query outlasts the first budget. Total known devices is
    /// non-zero, yet bob could not decrypt: the forced refresh must run and
    /// bob's device must be known when the guard returns.
    #[tokio::test]
    async fn member_without_devices_after_timeout_gets_forced_refresh_despite_other_devices() {
        let st = AccountState::shared();
        let f = fixture_with("two", true).await;
        let carol = UserId::parse(&f.hs.carol.as_ref().unwrap().0).unwrap();
        let bob = UserId::parse(&f.hs.bob).unwrap();
        // Carol's device is known beforehand (an earlier shared room), Bob's is not.
        f.room.client().encryption().request_user_identity(&carol).await.expect("carol query");
        *f.hs.script.lock().unwrap() = VecDeque::from([Answer::SlowPeer(3000), Answer::Peer]);
        let check = guard_recipient_devices_with(&st, &f.room, Duration::from_millis(800), RECIPIENT_FORCED_REFRESH_BUDGET).await;
        assert_eq!(check, RecipientDeviceCheck::HasRecipients);
        assert!(*f.hs.peer_queries.lock().unwrap() >= 2, "slow first query and a forced retry");
        let bob_devices = f.room.client().encryption().get_user_devices(&bob).await.unwrap().devices().count();
        assert_eq!(bob_devices, 1, "second member's device must be known before the send proceeds");
    }
}
