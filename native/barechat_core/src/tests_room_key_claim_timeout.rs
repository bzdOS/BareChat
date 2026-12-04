// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// START_ROOM_KEY_CLAIM_TIMEOUT_TESTS
// purpose: Pin what an encrypted send does when the /keys/claim for the peer's
//   device times out (first call) and the next call answers normally or with no
//   one-time key. The mock homeserver logs every request in order; the
//   assertion is that no m.room.encrypted event is PUT to /rooms/{id}/send
//   before the peer's device was given the room key by a to-device message.
// input: none (offline mock homeserver on 127.0.0.1, short client timeout).
// output: pass/fail per case.
// sideEffects: a temp sqlite store per test, removed on drop.
#[cfg(test)]
mod room_key_claim_timeout {
    use super::*;
    use matrix_sdk::config::RequestConfig;
    use std::collections::VecDeque;
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    #[derive(Clone, Copy, Debug)]
    enum Claim {
        /// Never answers within the client's request timeout.
        Hang,
        /// 200 with the peer's one-time key.
        Otk,
        /// 200 with no one-time keys at all (the server consumed it earlier).
        Empty,
    }

    struct Hs {
        room_id: String,
        alice: String,
        bob: String,
        bob_device: String,
        bob_device_keys: serde_json::Value,
        bob_otk: serde_json::Value,
        /// The client's own device keys, answered to its own /keys/query like a
        /// real server does (otherwise every claim waits for a pending query).
        alice_device_keys: Mutex<Option<serde_json::Value>>,
        claims: Mutex<VecDeque<Claim>>,
        /// "METHOD path" in arrival order; sendToDevice lines end with
        /// " ->peer" when the body names the peer's device.
        log: Mutex<Vec<String>>,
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
        let events = vec![
            ev("m.room.create", "", &hs.alice, 1, serde_json::json!({"creator": hs.alice, "room_version": "10"})),
            ev("m.room.member", &hs.alice, &hs.alice, 2, serde_json::json!({"membership": "join"})),
            ev("m.room.member", &hs.bob, &hs.bob, 3, serde_json::json!({"membership": "join"})),
            ev("m.room.encryption", "", &hs.alice, 4, serde_json::json!({"algorithm": "m.megolm.v1.aes-sha2"})),
        ];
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
            let mut it = head.lines().next().unwrap_or("").split_whitespace();
            let method = it.next().unwrap_or("").to_string();
            let path = it.next().unwrap_or("").to_string();
            let mut line = format!("{method} {path}");
            if path.contains("/sendToDevice/") && body.contains(&hs.bob_device) { line.push_str(" ->peer"); }
            hs.log.lock().unwrap().push(line);
            let out = if path.contains("/keys/upload") {
                respond("200 OK", "{\"one_time_key_counts\":{\"signed_curve25519\":50}}")
            } else if path.contains("/keys/claim") {
                let c = hs.claims.lock().unwrap().pop_front().unwrap_or(Claim::Empty);
                match c {
                    Claim::Hang => { tokio::time::sleep(Duration::from_secs(20)).await; return; }
                    Claim::Otk => respond("200 OK", &serde_json::json!({"failures": {},
                        "one_time_keys": {hs.bob.clone(): {hs.bob_device.clone(): hs.bob_otk}}}).to_string()),
                    Claim::Empty => respond("200 OK", "{\"failures\":{},\"one_time_keys\":{}}"),
                }
            } else if path.contains("/keys/query") {
                // Answer every requested user that has a device, like a server.
                let mut dk = serde_json::Map::new();
                if body.contains(&hs.bob) {
                    dk.insert(hs.bob.clone(), serde_json::json!({hs.bob_device.clone(): hs.bob_device_keys}));
                }
                if body.contains(&hs.alice) {
                    if let Some(own) = hs.alice_device_keys.lock().unwrap().clone() {
                        let dev = own["device_id"].as_str().unwrap_or_default().to_owned();
                        dk.insert(hs.alice.clone(), serde_json::json!({dev: own}));
                    }
                }
                respond("200 OK", &serde_json::json!({"device_keys": dk, "failures": {}}).to_string())
            } else if path.contains("/members") {
                let m = |u: &str, n: u32| serde_json::json!({"content": {"membership": "join"},
                    "event_id": format!("$mm{n}:localhost"), "origin_server_ts": 1000 + n, "sender": u,
                    "state_key": u, "type": "m.room.member", "room_id": hs.room_id});
                respond("200 OK", &serde_json::json!({"chunk": [m(&hs.alice, 2), m(&hs.bob, 3)]}).to_string())
            } else if path.contains("/sendToDevice/") {
                respond("200 OK", "{}")
            } else if method == "PUT" && path.contains("/send/") {
                respond("200 OK", "{\"event_id\":\"$sent1:localhost\"}")
            } else if path.contains("/sync") {
                let mut s = hs.synced.lock().unwrap();
                if *s {
                    respond("200 OK", "{\"next_batch\":\"s2\",\"rooms\":{\"join\":{}}}")
                } else {
                    *s = true;
                    respond("200 OK", &sync_body(&hs))
                }
            } else if path.contains("/account_data/") && method == "GET" {
                respond("404 Not Found", "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"none\"}")
            } else {
                respond("200 OK", "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}")
            };
            if socket.write_all(out.as_bytes()).await.is_err() { return; }
            let _ = socket.flush().await;
        }
    }

    /// The peer's real self-signed device keys and one real signed one-time
    /// key, both produced by a second OlmMachine so the machine under test
    /// accepts them.
    async fn peer_keys(user: &str, device: &str) -> (serde_json::Value, serde_json::Value) {
        let machine = matrix_sdk_crypto::OlmMachine::new(
            &UserId::parse(user).unwrap(), device.try_into().unwrap()).await;
        for r in machine.outgoing_requests().await.unwrap() {
            if let matrix_sdk_crypto::types::requests::AnyOutgoingRequest::KeysUpload(u) = r.request() {
                let keys = u.device_keys.as_ref().expect("device keys in upload");
                let dk: serde_json::Value = serde_json::from_str(keys.json().get()).unwrap();
                let (id, otk) = u.one_time_keys.iter().next().expect("one-time key in first upload");
                let otk: serde_json::Value = serde_json::from_str(otk.json().get()).unwrap();
                return (dk, serde_json::json!({ id.to_string(): otk }));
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

    async fn fixture(label: &str, claims: Vec<Claim>) -> Fixture {
        let alice = format!("@ck_alice_{label}:localhost");
        let bob = format!("@ck_bob_{label}:localhost");
        let bob_device = format!("CKBOB{label}").to_uppercase();
        let (dk, otk) = peer_keys(&bob, &bob_device).await;
        let hs = Arc::new(Hs {
            room_id: format!("!ck_{label}:localhost"),
            alice: alice.clone(),
            bob,
            bob_device,
            bob_device_keys: dk,
            bob_otk: otk,
            alice_device_keys: Mutex::new(None),
            claims: Mutex::new(VecDeque::from(claims)),
            log: Mutex::new(Vec::new()),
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
        let dir = std::env::temp_dir().join(format!("bc_room_key_claim_timeout_{label}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = matrix_sdk::Client::builder()
            .homeserver_url(&url)
            .sqlite_store(&dir, None)
            .request_config(RequestConfig::new().timeout(Duration::from_secs(2)).disable_retry())
            .build().await.expect("client builds offline");
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse(&alice).unwrap(),
                device_id: format!("CKALICE{label}").to_uppercase().into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok".into(), refresh_token: None },
        }).await.expect("restore session");
        tokio::time::timeout(Duration::from_secs(10),
            client.sync_once(SyncSettings::default().timeout(Duration::from_secs(1))))
            .await.expect("sync in time").expect("sync ok");
        {
            let m = client.olm_machine().await;
            let own = m.as_ref().expect("olm machine").store().get_own_device().await.expect("own device");
            *hs.alice_device_keys.lock().unwrap() = Some(serde_json::to_value(own.as_device_keys()).unwrap());
        }
        // The sync loop flushes the machine's pending requests (own user's
        // /keys/query); without it every claim waits 5 s for that query.
        tokio::time::timeout(Duration::from_secs(10), client.send_outgoing_requests())
            .await.expect("flush in time").expect("flush ok");
        let room = client.get_room(&RoomId::parse(&hs.room_id).unwrap()).expect("room synced");
        assert!(room.encryption_state().is_encrypted(), "mock room must be encrypted");
        Fixture { hs, room, server, dir, _client: client }
    }

    fn msg() -> serde_json::Value {
        serde_json::json!({"msgtype": "m.text", "body": "hello"})
    }

    /// One send as the send queue does it (Room::send_raw), bounded in time.
    async fn send_once(f: &Fixture) -> Result<(), String> {
        let r = tokio::time::timeout(Duration::from_secs(25), f.room.send_raw("m.room.message", msg())).await
            .map_err(|_| "send hung".to_string())?;
        r.map(|_| ()).map_err(|e| e.to_string())
    }

    fn log(f: &Fixture) -> Vec<String> { f.hs.log.lock().unwrap().clone() }

    /// The request lines of one scenario, from the first /keys/claim on,
    /// without the sync and account-data noise.
    fn interesting(l: &[String]) -> Vec<String> {
        l.iter().filter(|x| x.contains("/keys/") || x.contains("/sendToDevice/") || x.contains("/send/"))
            .cloned().collect()
    }

    /// Desired invariant: an encrypted event is PUT only after a to-device
    /// message that gives the peer's device the room key (m.room.encrypted,
    /// not m.room_key.withheld). Returns a violation text or None.
    fn key_before_event_violation(l: &[String]) -> Option<String> {
        for (i, x) in l.iter().enumerate() {
            if x.starts_with("PUT ") && x.contains("/send/m.room.encrypted/") {
                let shared = l[..i].iter().any(|y| y.contains("/sendToDevice/m.room.encrypted/") && y.ends_with("->peer"));
                if !shared {
                    return Some(format!("encrypted event PUT at #{i} with no room key to-device to the peer before it: {:#?}", interesting(l)));
                }
            }
        }
        None
    }

    /// Case 1: first claim times out, second answers with the peer's key.
    /// The first send fails with no event PUT; the retry shares the key
    /// to the peer's device first and only then PUTs the event.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn claim_timeout_then_ok_event_goes_out_only_after_peer_got_the_key() {
        let f = fixture("ok", vec![Claim::Hang, Claim::Otk]).await;
        let t = std::time::Instant::now();
        let first = send_once(&f).await;
        assert!(first.is_err(), "send with a timed-out claim must fail, got {first:?}");
        assert!(log(&f).iter().any(|x| x.contains("/keys/claim")), "the claim was attempted: {:#?}", log(&f));
        assert!(!log(&f).iter().any(|x| x.contains("/send/m.room.encrypted/")),
            "no event may go out after the timed-out claim: {:#?}", interesting(&log(&f)));
        let second = send_once(&f).await;
        let l = log(&f);
        assert!(second.is_ok(), "retry must succeed: {second:?}\n{:#?}", interesting(&l));
        assert!(l.iter().any(|x| x.starts_with("PUT ") && x.contains("/send/m.room.encrypted/")),
            "the retry must PUT the encrypted event: {:#?}", interesting(&l));
        assert_eq!(key_before_event_violation(&l), None);
        assert!(t.elapsed() < Duration::from_secs(25), "wall time");
    }

    fn claim_count(l: &[String]) -> usize { l.iter().filter(|x| x.contains("/keys/claim")).count() }

    /// Case 2, variant A: claim #1 times out (the server consumed the key),
    /// claim #2 answers empty, claim #3 answers with the peer's key. The
    /// second send retries the claim inside the send, shares the room key
    /// to the peer's device and only then PUTs the event.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn claim_timeout_then_empty_then_key_shares_room_key_before_event() {
        let f = fixture("va", vec![Claim::Hang, Claim::Empty, Claim::Otk]).await;
        let t = std::time::Instant::now();
        let first = send_once(&f).await;
        assert!(first.is_err(), "first send must fail, got {first:?}");
        let second = send_once(&f).await;
        let l = log(&f);
        assert!(second.is_ok(), "second send: {second:?}\n{:#?}", interesting(&l));
        assert_eq!(claim_count(&l), 3, "{:#?}", interesting(&l));
        assert!(l.iter().any(|x| x.starts_with("PUT ") && x.contains("/send/m.room.encrypted/")),
            "the event must be sent: {:#?}", interesting(&l));
        assert_eq!(key_before_event_violation(&l), None);
        assert!(t.elapsed() < Duration::from_secs(25), "wall time");
    }

    /// Case 2, variant B: every claim answers empty (a device that truly has
    /// no one-time key). After the bounded retries (3 claims in one send) the
    /// event IS sent, with m.room_key.withheld to the peer, so a keyless
    /// device never freezes the room.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn always_empty_claim_retries_three_times_then_withholds_and_sends() {
        let f = fixture("vb", vec![Claim::Empty, Claim::Empty, Claim::Empty]).await;
        let t = std::time::Instant::now();
        let r = send_once(&f).await;
        let l = log(&f);
        eprintln!("[case2b] result {r:?} sequence: {:#?}", interesting(&l));
        assert!(r.is_ok(), "{r:?}");
        assert_eq!(claim_count(&l), 3, "{:#?}", interesting(&l));
        assert!(l.iter().any(|x| x.contains("/sendToDevice/m.room_key.withheld/") && x.ends_with("->peer")),
            "peer gets m.no_olm withheld: {:#?}", interesting(&l));
        assert!(l.iter().any(|x| x.starts_with("PUT ") && x.contains("/send/m.room.encrypted/")),
            "event is sent after the last attempt: {:#?}", interesting(&l));
        assert!(t.elapsed() < Duration::from_secs(15), "wall time {:?}", t.elapsed());
    }
}
// END_ROOM_KEY_CLAIM_TIMEOUT_TESTS
