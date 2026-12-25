// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// Scenario media_offline_send: the homeserver is stopped (connection REFUSED,
// not a dead link), a text and a file are queued, the server returns; both
// must reach the room without any user action. Driven through the same FFI the
// app calls (barechat_init, barechat_sync_start, barechat_send_message_start,
// barechat_send_media_start) against a local mock homeserver on a fixed port
// that is really closed and re-bound. "Reached the room" is read from the
// server's own request log (PUT /send/ with the body, the upload, the file
// event), never from local state.
#[cfg(test)]
mod send_queue_resume_tests {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use serde_json::{json, Value};
    use std::ffi::{CStr, CString};
    use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Bound of a wait that is not the property under test (a control step, a
    /// state the test needs before it goes on, the queued events arriving after
    /// the server returns): the property is that it happens, and the bound only
    /// keeps a broken run from hanging, so it is far above what a loaded machine
    /// takes (a 30 s bound was missed with the queue working, load 50).
    const HANG_GUARD_S: u64 = 120;
    /// What "never woke" looks like, not how fast a wake is: the queue is woken
    /// at the end of a successful sync round, and an idle round is a whole long
    /// poll. A worker request still hanging when the link returns costs up to
    /// the read timeout, and each delay past a round's end another round
    /// (measured with the delays injected: 50 s undisturbed, 105 s with one
    /// more request left hanging).
    const DEAD_LINK_RESUME_BOUND_S: u64 = crate::client_build::HTTP_READ_TIMEOUT.as_secs()
        + 4 * crate::sync_loop::SYNC_LONG_POLL.as_secs();
    const ROOM: &str = "!resume:localhost";
    const ROOM2: &str = "!joined:localhost";
    const ME: &str = "@me:localhost";
    const PEER: &str = "@peer:localhost";

    static T0: std::sync::OnceLock<std::time::Instant> = std::sync::OnceLock::new();

    #[derive(Default)]
    struct Hs {
        /// (method, path-without-query, body) of every answered request.
        log: Mutex<Vec<(String, String, String)>>,
        synced: AtomicBool,
        /// While set, a /sync is not answered at all.
        sync_closed: AtomicBool,
        sync_rounds: AtomicUsize,
        /// Media uploads whose body began to arrive.
        uploads: AtomicUsize,
        /// The pause after each read of an upload body: a slow link.
        upload_pause_ms: AtomicUsize,
        /// The first upload's body stops being read: its connection is stuck.
        first_upload_stuck: AtomicBool,
        encrypted: AtomicBool,
        /// How long a token /sync is held before it answers, as a real
        /// homeserver holds the long poll (SYNC_LONG_POLL) when nothing happens.
        hold_ms: AtomicUsize,
        /// How long a /keys/query for the peer is held (a stalled server).
        keys_query_hold_ms: AtomicUsize,
        /// While set, a /keys/query for the peer is not answered at all.
        peer_query_closed: AtomicBool,
        /// The next sync names the peer in device_lists.changed, once.
        devices_changed: AtomicBool,
        /// While set, a /keys/claim is not answered; `claims_asked` counts them.
        claim_closed: AtomicBool,
        claims_asked: AtomicUsize,
        /// /keys/query answers that named the peer's second device.
        listed2_answers: AtomicUsize,
        /// A second, encrypted room that the next token-less sync delivers.
        second_room: AtomicBool,
        /// The second room has no encryption.
        second_room_plain: AtomicBool,
        /// Members of the room besides the peer; the server has no device of theirs.
        extra_members: Mutex<Vec<String>>,
        /// How long every /keys/query takes (a server a long way off).
        query_delay_ms: AtomicUsize,
        /// A /keys/query naming this user is never answered.
        silent_user: Mutex<Option<String>>,
        /// A /keys/query naming this user is held 10 s, then answered with the
        /// user's server in `failures` (a dead federation peer).
        dead_user: Mutex<Option<String>>,
        /// Peer's device as /keys/query and /keys/claim answer: (id, keys, one-time key).
        peer_dev: Mutex<Option<(String, Value, Option<(String, Value)>)>>,
        /// A second device of the peer, listed by /keys/query only once `listed2` is set.
        peer_dev2: Mutex<Option<(String, Value, Option<(String, Value)>)>>,
        listed2: AtomicBool,
        /// This many message /send requests are answered 500 first, and how
        /// many were answered with an event id.
        send_errors_left: AtomicUsize,
        sends_accepted: AtomicUsize,
        /// Status the server answers a message /send with (0 = 200): 403 wedges the request.
        send_status: AtomicUsize,
        /// While set, a request that arrives is read and NEVER answered (a dead
        /// link that still accepts: packets vanish), and is not logged.
        blackhole: AtomicBool,
        /// While set, the device-key query, the one-time-key claim and the
        /// to-device send answer 500 (not logged: nothing was delivered); the rest works.
        fail_e2ee: AtomicBool,
        /// Like `fail_e2ee` but only the to-device send (keys/query and claim work).
        fail_to_device: AtomicBool,
        /// While set, /keys/query answers an EMPTY device list for the peer
        /// (a server that has not yet got the peer's devices, a lagging replica).
        empty_peer_query: AtomicBool,
        /// How many requests `fail_e2ee` refused, how many to-device sends were
        /// refused, and how many peer queries were answered empty: the fault
        /// windows close on these, not on a clock.
        failed_e2ee: AtomicUsize,
        failed_to_device: AtomicUsize,
        empty_answers: AtomicUsize,
        /// Long-poll /sync requests answered after their hold (not aborted by the client).
        sync_held_answered: AtomicUsize,
        /// While set, a long poll whose hold has run out stays open and
        /// unanswered (the connection kept alive, so no read timeout ends it).
        keep_long_polls: AtomicBool,
        /// Long polls the client dropped before they were answered.
        sync_held_dropped: AtomicUsize,
        /// Connections accepted so far; those numbered below `dead_below` are
        /// swallowed like a blackhole (the address they were made from is
        /// gone), later ones are served.
        conns: AtomicUsize,
        dead_below: AtomicUsize,
        /// How long the answer to a message /send is held.
        send_hold_ms: AtomicUsize,
        /// Requests swallowed by a dead link.
        swallowed: AtomicUsize,
    }

    impl Hs {
        fn count(&self, pred: impl Fn(&str, &str, &str) -> bool) -> usize {
            self.log.lock().unwrap().iter().filter(|(m, p, b)| pred(m, p, b)).count()
        }
    }

    fn sync_body(encrypted: bool, second_room: bool, plain2: bool, extra_members: &[String]) -> String {
        let ev = |ty: &str, sk: &str, sender: &str, n: u32, c: Value| json!({
            "type": ty, "sender": sender, "event_id": format!("$st{n}:localhost"), "state_key": sk,
            "origin_server_ts": 1_700_000_000_000i64 + n as i64, "content": c});
        let mut state = vec![
            ev("m.room.create", "", ME, 1, json!({"creator": ME, "room_version": "10"})),
            ev("m.room.member", ME, ME, 2, json!({"membership": "join"})),
            ev("m.room.member", PEER, PEER, 3, json!({"membership": "join"})),
        ];
        for (i, user) in extra_members.iter().enumerate() {
            state.push(ev("m.room.member", user, user, 100 + i as u32, json!({"membership": "join"})));
        }
        if encrypted {
            state.push(ev("m.room.encryption", "", ME, 4, json!({"algorithm": "m.megolm.v1.aes-sha2"})));
        }
        let mut joined = json!({ROOM: {
            "state": {"events": state}, "timeline": {"limited": false, "events": []},
        }});
        if second_room {
            let mut st2 = vec![
                ev("m.room.create", "", PEER, 11, json!({"creator": PEER, "room_version": "10"})),
                ev("m.room.member", PEER, PEER, 12, json!({"membership": "join"})),
                ev("m.room.member", ME, ME, 13, json!({"membership": "join"})),
                ev("m.room.encryption", "", PEER, 14, json!({"algorithm": "m.megolm.v1.aes-sha2"})),
            ];
            if plain2 { st2.pop(); }
            joined[ROOM2] = json!({"state": {"events": st2}, "timeline": {"limited": false, "events": [json!({"type": "m.room.message", "sender": PEER, "event_id": "$m15:localhost", "origin_server_ts": 1_700_000_001_000i64, "content": {"msgtype": "m.text", "body": "hi"}})]}});
        }
        json!({"next_batch": if second_room { "s_full2" } else { "s_1" }, "rooms": {"join": joined}}).to_string()
    }

    /// Keeps a long poll unanswered while `keep_long_polls` is set, sending a
    /// blank of the chunked body now and then so the client does not take the
    /// connection for dead, then answers `out`. False when the client went away.
    async fn keep_open(socket: &mut tokio::net::TcpStream, hs: &Hs, out: &str) -> bool {
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nTransfer-Encoding: chunked\r\nConnection: keep-alive\r\n\r\n";
        let mut alive = socket.write_all(head.as_bytes()).await.is_ok();
        let mut probe = [0u8; 1];
        let mut ticks = 0u32;
        while alive && hs.keep_long_polls.load(Ordering::SeqCst) {
            alive = tokio::select! {
                _ = tokio::time::sleep(Duration::from_millis(100)) => true,
                r = socket.read(&mut probe) => !matches!(r, Ok(0) | Err(_)),
            };
            ticks += 1;
            if alive && ticks % 20 == 0 { alive = socket.write_all(b"1\r\n \r\n").await.is_ok(); }
        }
        if !alive {
            hs.sync_held_dropped.fetch_add(1, Ordering::SeqCst);
            return false;
        }
        hs.sync_held_answered.fetch_add(1, Ordering::SeqCst);
        socket.write_all(format!("{:x}\r\n{out}\r\n0\r\n\r\n", out.len()).as_bytes()).await.is_ok()
    }

    async fn handle(mut socket: tokio::net::TcpStream, hs: Arc<Hs>) {
        let mut buf = vec![0u8; 65536];
        let mut pending: Vec<u8> = Vec::new();
        let conn = hs.conns.fetch_add(1, Ordering::SeqCst);
        loop {
            let header_end = loop {
                if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                match socket.read(&mut buf).await {
                    Ok(0) | Err(_) => return,
                    Ok(n) => pending.extend_from_slice(&buf[..n]),
                }
            };
            let headers = String::from_utf8_lossy(&pending[..header_end]).to_string();
            let len: usize = headers.lines()
                .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                .and_then(|v| v.parse().ok()).unwrap_or(0);
            let request_line = headers.lines().next().unwrap_or("");
            let upload = request_line.contains("/upload") && !request_line.contains("/keys/");
            let nth = if upload { hs.uploads.fetch_add(1, Ordering::SeqCst) } else { 0 };
            while pending.len() < header_end + len {
                if upload {
                    if nth == 0 && hs.first_upload_stuck.load(Ordering::SeqCst) {
                        tokio::time::sleep(Duration::from_secs(3600)).await;
                        return;
                    }
                    tokio::time::sleep(Duration::from_millis(hs.upload_pause_ms.load(Ordering::SeqCst) as u64)).await;
                }
                match socket.read(&mut buf).await {
                    Ok(0) | Err(_) => return,
                    Ok(n) => pending.extend_from_slice(&buf[..n]),
                }
            }
            let body_bytes = pending[header_end..header_end + len].to_vec();
            let body = if headers.to_lowercase().contains("content-type: application/json") {
                String::from_utf8_lossy(&body_bytes).to_string()
            } else { format!("<{} bytes>", body_bytes.len()) };
            pending.drain(..header_end + len);
            let mut first = headers.lines().next().unwrap_or("").split_whitespace();
            let method = first.next().unwrap_or("").to_owned();
            let full = first.next().unwrap_or("").to_owned();
            let path = full.split('?').next().unwrap_or("").to_owned();
            // like a homeserver: a /sync with `timeout=N` is held up to N ms when nothing happens
            let asked_ms: u64 = full.split('?').nth(1).unwrap_or("").split('&')
                .find_map(|kv| kv.strip_prefix("timeout=")).and_then(|v| v.parse().ok()).unwrap_or(0);
            if hs.blackhole.load(Ordering::SeqCst) || conn < hs.dead_below.load(Ordering::SeqCst) {
                eprintln!("[blackholed] {method} {path}");
                hs.swallowed.fetch_add(1, Ordering::SeqCst);
                tokio::time::sleep(Duration::from_secs(3600)).await;
                return;
            }
            if (hs.fail_e2ee.load(Ordering::SeqCst)
                && (path.ends_with("/keys/query") || path.ends_with("/keys/claim") || path.contains("/sendToDevice/")))
                || (hs.fail_to_device.load(Ordering::SeqCst) && path.contains("/sendToDevice/")) {
                eprintln!("[fail_e2ee] {method} {path}");
                if path.contains("/sendToDevice/") { hs.failed_to_device.fetch_add(1, Ordering::SeqCst); }
                else { hs.failed_e2ee.fetch_add(1, Ordering::SeqCst); }
                let out = json!({"errcode": "M_UNKNOWN", "error": "boom"}).to_string();
                let resp = format!("HTTP/1.1 500 Internal Server Error\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{out}", out.len());
                if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                continue;
            }
            // shown by libtest for a failing test only: what was asked and in which order
            eprintln!("[t={:?}] {method} {path}", T0.get_or_init(std::time::Instant::now).elapsed());
            hs.log.lock().unwrap().push((method.clone(), path.clone(), body.clone()));
            let mut status = "200 OK";
            let out: String = if path.ends_with("/sync") {
                hs.sync_rounds.fetch_add(1, Ordering::SeqCst);
                while hs.sync_closed.load(Ordering::SeqCst) {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                if !hs.synced.swap(true, Ordering::SeqCst) { sync_body(hs.encrypted.load(Ordering::SeqCst), hs.second_room.load(Ordering::SeqCst), hs.second_room_plain.load(Ordering::SeqCst), &hs.extra_members.lock().unwrap()) }
                else {
                    let hold = (hs.hold_ms.load(Ordering::SeqCst) as u64).min(asked_ms);
                    // held like a homeserver; a client that gives up (closes the
                    // connection) while it is held is seen and not counted
                    let mut probe = [0u8; 1];
                    let client_gave_up = tokio::select! {
                        _ = tokio::time::sleep(Duration::from_millis(hold)) => false,
                        r = socket.read(&mut probe) => matches!(r, Ok(0) | Err(_)),
                    };
                    let long = hold >= 25_000;
                    if client_gave_up {
                        if long { hs.sync_held_dropped.fetch_add(1, Ordering::SeqCst); }
                        return;
                    }
                    let out = if hs.devices_changed.swap(false, Ordering::SeqCst) {
                        // a token of its own: the client skips a response whose token it has seen
                        json!({"next_batch": "s_changed", "device_lists": {"changed": [PEER]}}).to_string()
                    } else {
                        json!({"next_batch": "s_2"}).to_string()
                    };
                    if long && hs.keep_long_polls.load(Ordering::SeqCst) {
                        if !keep_open(&mut socket, &hs, &out).await { return; }
                        continue;
                    }
                    if long { hs.sync_held_answered.fetch_add(1, Ordering::SeqCst); }
                    out
                }
            } else if path.ends_with("/keys/upload") {
                json!({"one_time_key_counts": {"signed_curve25519": 50}}).to_string()
            } else if path.ends_with("/keys/query") {
                let asked: Value = serde_json::from_str(&body).unwrap_or(json!({}));
                let mut dk = json!({});
                // Like a homeserver: every asked user is in the answer. A user
                // left out stays "being queried" and every key claim waits 5 s.
                for user in asked["device_keys"].as_object().into_iter().flatten().map(|(u, _)| u) {
                    if user != PEER { dk[user.as_str()] = json!({}); }
                }
                if asked["device_keys"].get(PEER).is_some() {
                    let mut m = serde_json::Map::new();
                    if !hs.empty_peer_query.load(Ordering::SeqCst) {
                        if let Some((id, keys, _)) = hs.peer_dev.lock().unwrap().as_ref() { m.insert(id.clone(), keys.clone()); }
                    }
                    if hs.listed2.load(Ordering::SeqCst) {
                        if let Some((id, keys, _)) = hs.peer_dev2.lock().unwrap().as_ref() { m.insert(id.clone(), keys.clone()); }
                        hs.listed2_answers.fetch_add(1, Ordering::SeqCst);
                    }
                    if hs.empty_peer_query.load(Ordering::SeqCst) { hs.empty_answers.fetch_add(1, Ordering::SeqCst); }
                    dk[PEER] = Value::Object(m);
                }
                while hs.peer_query_closed.load(Ordering::SeqCst) && asked["device_keys"].get(PEER).is_some() {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                let hold = hs.keys_query_hold_ms.load(Ordering::SeqCst) as u64;
                if hold > 0 && asked["device_keys"].get(PEER).is_some() { tokio::time::sleep(Duration::from_millis(hold)).await; }
                let delay = hs.query_delay_ms.load(Ordering::SeqCst) as u64;
                if delay > 0 { tokio::time::sleep(Duration::from_millis(delay)).await; }
                let named = |slot: &Mutex<Option<String>>| slot.lock().unwrap().clone()
                    .filter(|u| asked["device_keys"].get(u.as_str()).is_some());
                while named(&hs.silent_user).is_some() {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                let mut failures = json!({});
                if let Some(user) = named(&hs.dead_user) {
                    tokio::time::sleep(Duration::from_secs(10)).await;
                    if let Some(m) = dk.as_object_mut() { m.remove(&user); }
                    failures[user.split_once(':').expect("server name").1] = json!({});
                }
                json!({"device_keys": dk, "failures": failures}).to_string()
            } else if path.ends_with("/keys/claim") {
                // Like a homeserver: a one-time key is spent only on the device
                // that was asked for.
                let asked: Value = serde_json::from_str(&body).unwrap_or(json!({}));
                hs.claims_asked.fetch_add(1, Ordering::SeqCst);
                while hs.claim_closed.load(Ordering::SeqCst) {
                    tokio::time::sleep(Duration::from_millis(50)).await;
                }
                let mut m = serde_json::Map::new();
                for slot in [&hs.peer_dev, &hs.peer_dev2] {
                    if std::ptr::eq(slot, &hs.peer_dev2) && !hs.listed2.load(Ordering::SeqCst) { continue; }
                    if let Some((id, _, otk)) = slot.lock().unwrap().as_mut() {
                        if asked["one_time_keys"][PEER].get(id.as_str()).is_none() { continue; }
                        if let Some((kid, k)) = otk.take() { m.insert(id.clone(), json!({kid: k})); }
                    }
                }
                let mut otks = json!({});
                if !m.is_empty() { otks[PEER] = Value::Object(m); }
                eprintln!("[claim t={:?}] asked={body} given={:?}", T0.get_or_init(std::time::Instant::now).elapsed(), otks[PEER].as_object().map(|m| m.keys().cloned().collect::<Vec<_>>()));
                json!({"one_time_keys": otks, "failures": {}}).to_string()
            } else if path.contains("/sendToDevice/") {
                let v: Value = serde_json::from_str(&body).unwrap_or(Value::Null);
                eprintln!("[todev t={:?}] {path} to={:?}", T0.get_or_init(std::time::Instant::now).elapsed(), v["messages"][PEER].as_object().map(|m| m.keys().cloned().collect::<Vec<_>>()));
                "{}".to_string()
            } else if path.ends_with("/media/config") {
                json!({"m.upload.size": 100_000_000}).to_string()
            } else if path.contains("/media/") && path.ends_with("/upload") {
                json!({"content_uri": format!("mxc://localhost/up{}", hs.count(|_, p, _| p.ends_with("/upload")))}).to_string()
            } else if method == "PUT" && path.contains("/send/") && hs.send_status.load(Ordering::SeqCst) == 403 {
                status = "403 Forbidden";
                json!({"errcode": "M_FORBIDDEN", "error": "no"}).to_string()
            } else if method == "PUT" && path.contains("/send/")
                && hs.send_errors_left.fetch_update(Ordering::SeqCst, Ordering::SeqCst, |n| n.checked_sub(1)).is_ok() {
                status = "500 Internal Server Error";
                json!({"errcode": "M_UNKNOWN", "error": "boom"}).to_string()
            } else if method == "PUT" && path.contains("/send/") {
                hs.sends_accepted.fetch_add(1, Ordering::SeqCst);
                tokio::time::sleep(Duration::from_millis(hs.send_hold_ms.load(Ordering::SeqCst) as u64)).await;
                let txn = path.rsplit('/').next().unwrap_or("x");
                json!({"event_id": format!("$sent_{txn}:localhost")}).to_string()
            } else if method == "GET" && (path.contains("/state/") || path.contains("/account_data/")) {
                status = "404 Not Found";
                json!({"errcode": "M_NOT_FOUND", "error": "not found"}).to_string()
            } else if path.ends_with("/members") || path.ends_with("/messages") {
                json!({"chunk": [], "start": "s", "end": "e"}).to_string()
            } else if path.ends_with("/versions") {
                json!({"versions": ["v1.11"]}).to_string()
            } else { "{}".to_string() };
            let resp = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{out}", out.len());
            if socket.write_all(resp.as_bytes()).await.is_err() { return; }
        }
    }

    /// A server that can really be stopped (listener closed, every open
    /// connection dropped: the next connect is REFUSED) and started again on
    /// the same port.
    struct Server {
        port: u16,
        hs: Arc<Hs>,
        tasks: Arc<Mutex<Vec<tokio::task::JoinHandle<()>>>>,
    }

    impl Server {
        async fn start(hs: Arc<Hs>) -> Server {
            let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = l.local_addr().unwrap().port();
            let s = Server { port, hs, tasks: Default::default() };
            s.run(l);
            s
        }
        fn run(&self, l: TcpListener) {
            let (hs, tasks) = (self.hs.clone(), self.tasks.clone());
            let accept = tokio::spawn(async move {
                loop {
                    let Ok((sock, _)) = l.accept().await else { return };
                    let h = tokio::spawn(handle(sock, hs.clone()));
                    tasks.lock().unwrap().push(h);
                }
            });
            self.tasks.lock().unwrap().push(accept);
        }
        fn stop(&self) {
            for t in self.tasks.lock().unwrap().drain(..) { t.abort(); }
        }
        async fn restart(&self) {
            let l = loop {
                match TcpListener::bind(("127.0.0.1", self.port)).await {
                    Ok(l) => break l,
                    Err(_) => tokio::time::sleep(Duration::from_millis(50)).await,
                }
            };
            self.run(l);
        }
    }

    /// Peer's own device from a real OlmMachine, so an encrypted send has a recipient.
    async fn give_peer_a_device(hs: &Hs) {
        use matrix_sdk_crypto::{types::requests::AnyOutgoingRequest, DecryptionSettings, EncryptionSyncChanges, OlmMachine, TrustRequirement};
        let bob = OlmMachine::new(ruma::user_id!("@peer:localhost"), "PEERDEV".into()).await;
        let counts = std::collections::BTreeMap::new();
        bob.receive_sync_changes(
            EncryptionSyncChanges { to_device_events: vec![], changed_devices: &Default::default(),
                one_time_keys_counts: &counts, unused_fallback_keys: None, next_batch_token: None },
            &DecryptionSettings { sender_device_trust_requirement: TrustRequirement::Untrusted },
        ).await.unwrap();
        for req in bob.outgoing_requests().await.unwrap() {
            if let AnyOutgoingRequest::KeysUpload(up) = req.request() {
                let dk = up.device_keys.as_ref().expect("device keys");
                let (id, k) = up.one_time_keys.iter().next().expect("one-time key");
                *hs.peer_dev.lock().unwrap() = Some(("PEERDEV".to_owned(),
                    serde_json::from_str(dk.json().get()).unwrap(),
                    Some((id.to_string(), serde_json::from_str(k.json().get()).unwrap()))));
            }
        }
    }

    fn fresh_dir(tag: &str) -> String {
        let d = std::env::temp_dir().join(format!("bc_resume_{tag}_{}", std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&d).unwrap();
        d.to_str().unwrap().to_owned()
    }

    static LAST_STORE: Mutex<Option<String>> = Mutex::new(None);

    async fn open(srv: &Server) -> usize { open_in_store(srv).await.0 }

    /// `open`, also returning the store directory, for a test that restarts the
    /// app on its OWN store (LAST_STORE is shared by the tests running together).
    async fn open_in_store(srv: &Server) -> (usize, String) {
        let store = fresh_dir("s");
        *LAST_STORE.lock().unwrap() = Some(store.clone());
        let own = store.clone();
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse(ME).unwrap(), device_id: "MEDEV".into() },
            tokens: SessionTokens { access_token: "tok_me".into(), refresh_token: None },
        };
        save_session(&store, &format!("http://127.0.0.1:{}", srv.port), &session, None);
        let h = tokio::task::spawn_blocking(move || {
            let db = CString::new(store).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "barechat_init must restore the session");
        let rc = tokio::task::spawn_blocking(move || barechat_sync_start(h as *mut BareChatClient, std::ptr::null())).await.unwrap();
        assert_eq!(rc, 0, "sync start");
        (h, own)
    }

    async fn destroy(h: usize) {
        tokio::task::spawn_blocking(move || { barechat_destroy(h as *mut BareChatClient); }).await.unwrap();
    }

    /// A new session on the store the last `open` made (same account, same server).
    async fn open_again(srv: &Server) -> usize {
        let store = LAST_STORE.lock().unwrap().clone().expect("a store");
        reopen(srv, store).await
    }

    async fn reopen(srv: &Server, store: String) -> usize {
        let _ = srv;
        let h = tokio::task::spawn_blocking(move || {
            let db = CString::new(store).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "barechat_init must restore the saved session");
        let rc = tokio::task::spawn_blocking(move || barechat_sync_start(h as *mut BareChatClient, std::ptr::null())).await.unwrap();
        assert_eq!(rc, 0, "sync start");
        h
    }

    fn start_text(h: usize, op: &str, body: &str) -> i32 {
        let room = CString::new(ROOM).unwrap();
        let op = CString::new(op).unwrap();
        let j = CString::new(json!({"msgtype": "m.text", "body": body}).to_string()).unwrap();
        barechat_send_message_start(h as *mut BareChatClient, room.as_ptr(), j.as_ptr(), op.as_ptr())
    }

    fn start_media(h: usize, op: &str, name: &str, data: &[u8]) -> i32 {
        let room = CString::new(ROOM).unwrap();
        let op = CString::new(op).unwrap();
        let name = CString::new(name).unwrap();
        let mime = CString::new("application/pdf").unwrap();
        let empty = CString::new("").unwrap();
        let info = CString::new(json!({"send_token": format!("tok-{op:?}")}).to_string()).unwrap();
        barechat_send_media_start(
            h as *mut BareChatClient, room.as_ptr(), data.as_ptr(), data.len() as i32,
            mime.as_ptr(), name.as_ptr(), empty.as_ptr(), empty.as_ptr(), info.as_ptr(),
            std::ptr::null(), 0, empty.as_ptr(), op.as_ptr(),
        )
    }

    fn poll(h: usize, op: &str) -> Value {
        let op = CString::new(op).unwrap();
        let p = barechat_job_poll(h as *mut BareChatClient, op.as_ptr());
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
        barechat_free_string(p);
        serde_json::from_str(&s).unwrap_or(Value::Null)
    }

    /// From here on no long poll is answered. Returns the number the client has
    /// dropped so far: what the queue sends must arrive while that number
    /// stands, i.e. without any long poll having ended first. A queue that waits
    /// for one gets nothing until the client gives the poll up, and that shows.
    fn keep_long_polls(hs: &Hs) -> usize {
        hs.keep_long_polls.store(true, Ordering::SeqCst);
        hs.sync_held_dropped.load(Ordering::SeqCst)
    }
    fn long_polls_dropped(hs: &Hs) -> usize { hs.sync_held_dropped.load(Ordering::SeqCst) }

    async fn wait_until(secs: u64, mut cond: impl FnMut() -> bool) -> bool {
        let end = std::time::Instant::now() + Duration::from_secs(secs);
        while !cond() {
            if std::time::Instant::now() >= end { return false; }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        true
    }

    /// Message events the server holds from this account (plain or encrypted
    /// room: the wire type differs, the PUT is the same).
    fn message_puts(hs: &Hs) -> usize {
        hs.count(|m, p, _| m == "PUT" && (p.contains("/send/m.room.message/") || p.contains("/send/m.room.encrypted/")))
    }
    /// The room holds a message and the queue has had the server's answer for
    /// it. A server stopped between the two gets the same message again when
    /// it returns, under the same transaction id, and the harness, unlike a
    /// homeserver, would count it twice.
    async fn confirmed(h: usize, hs: &Hs) -> bool {
        let client = unsafe { &*(h as *const BareChatClient) }.client.clone().expect("client");
        let end = std::time::Instant::now() + Duration::from_secs(HANG_GUARD_S);
        while std::time::Instant::now() < end {
            let waiting = client.state_store().load_rooms_with_unsent_requests().await.expect("store");
            if message_puts(hs) >= 1 && waiting.is_empty() { return true; }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        false
    }

    fn uploads(hs: &Hs) -> usize { hs.count(|m, p, _| m == "POST" && p.ends_with("/upload")) }

    /// The scenario sequence: server up and synced, a first file is sent while
    /// it is up, the server is stopped (refused), a text and a file are
    /// queued, the server returns. Both must reach the room within 60 s
    /// (the scenario's window) with no action but the sync loop's own.
    async fn run(encrypted: bool) { run_with_ui(encrypted, None).await; }

    /// `ui_poll_ms`: the UI takes finished sync rounds (barechat_sync_poll, the
    /// call the Flutter app uses) every that many ms for the whole test, outage
    /// included; None = nobody takes rounds (the loop waits its 5 s slot limit).
    async fn run_with_ui(encrypted: bool, ui_poll_ms: Option<u64>) {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(encrypted, Ordering::SeqCst);
        if encrypted { give_peer_a_device(&hs).await; }
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        let ui_stop = Arc::new(AtomicBool::new(false));
        if let Some(ms) = ui_poll_ms {
            let stop = ui_stop.clone();
            tokio::spawn(async move {
                while !stop.load(Ordering::SeqCst) {
                    let _ = tokio::task::spawn_blocking(move || {
                        let p = barechat_sync_poll(h as *mut BareChatClient);
                        barechat_free_string(p);
                    }).await;
                    tokio::time::sleep(Duration::from_millis(ms)).await;
                }
            });
        }
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await, "the loop must sync twice while the server is up");
        // control: online media send reaches the room
        let big = vec![7u8; 200_000];
        assert_eq!(start_media(h, "m_online", "online.pdf", &big), 0);
        let ctl = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await;
        if !ctl { for (m, p, b) in hs.log.lock().unwrap().iter().filter(|(_, p, _)| !p.ends_with("/sync")) { eprintln!("[req] {m} {p} {}", b.chars().take(120).collect::<String>()); } eprintln!("[poll] {}", poll(h, "m_online")); }
        assert!(ctl, "control: a file sent while the server is up must reach the room");

        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        // refused, not a dead link
        assert!(std::net::TcpStream::connect(("127.0.0.1", srv.port)).is_err(), "the server must refuse connections");
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &big), 0);
        // let the queue try and fail against the refused port, and the sync loop fail a round or two
        tokio::time::sleep(Duration::from_secs(8)).await;
        assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the server is down");

        let dropped_before = keep_long_polls(&hs);
        srv.restart().await;
        let t0 = std::time::Instant::now();
        let ok_text = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 2).await;
        let ok_file = wait_until(if ok_text { HANG_GUARD_S } else { 1 }, || message_puts(&hs) >= 3 && uploads(&hs) >= 2).await;
        let dropped = long_polls_dropped(&hs);
        let took = t0.elapsed();
        if !(ok_text && ok_file) {
            for (m, p, _) in hs.log.lock().unwrap().iter() { eprintln!("[req] {m} {p}"); }
            eprintln!("[poll] text={} file={}", poll(h, "t_off"), poll(h, "m_off"));
        }
        ui_stop.store(true, Ordering::SeqCst);
        destroy(h).await;
        srv.stop();
        assert!(ok_text, "first queued item never reached the room within {HANG_GUARD_S} s of the server returning (waited {took:?})");
        assert!(ok_file, "second queued item never reached the room within {HANG_GUARD_S} s of the server returning (waited {took:?})");
        assert_eq!(dropped, dropped_before, "the queue waited for a long poll to end (waited {took:?})");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn text_and_file_queued_while_refused_reach_the_room_plain_room() {
        run(false).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn text_and_file_queued_while_refused_reach_the_room_encrypted_room() {
        run(true).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn queued_items_reach_the_room_while_the_ui_takes_rounds_plain_room() {
        run_with_ui(false, Some(100)).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn queued_items_reach_the_room_while_the_ui_takes_rounds_encrypted_room() {
        run_with_ui(true, Some(100)).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn queued_items_reach_the_room_while_the_ui_takes_rounds_slowly_encrypted_room() {
        run_with_ui(true, Some(3000)).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn queued_items_reach_the_room_while_the_ui_takes_rounds_slowly_plain_room() {
        run_with_ui(false, Some(3000)).await;
    }

    // purpose: wait until the crypto store holds a device of the peer.
    // intent: the client's own state, not the server's count of key queries.
    async fn wait_until_known_device(client: &matrix_sdk::Client) -> bool {
        let peer = ruma::UserId::parse(PEER).expect("peer id");
        let t0 = std::time::Instant::now();
        while t0.elapsed() < Duration::from_secs(HANG_GUARD_S) {
            if client.encryption().get_user_devices(&peer).await.is_ok_and(|d| d.devices().next().is_some()) {
                return true;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        false
    }

    /// A room joined in the very round that also starts the queue resume (an
    /// earlier outage left an unsent request in another encrypted room, and the
    /// server stalls the device query) is handed to the app at once and is
    /// never reported as a plain room: the resume's device refresh must not
    /// hold the round's room list.
    #[tokio::test(flavor = "multi_thread")]
    async fn joined_encrypted_room_is_listed_at_once_and_never_plain_while_the_resume_refresh_stalls() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.encrypted.store(true, Ordering::SeqCst);
        give_peer_a_device(&hs).await;
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 1).await);
        let client = unsafe { &*(h as *const BareChatClient) }.client.clone().expect("client");
        let rid = ruma::RoomId::parse(ROOM).unwrap();
        // the round counter is the server's: wait until the CLIENT has the room
        assert!(wait_until(HANG_GUARD_S, || client.get_room(&rid).is_some_and(|r| r.encryption_state().is_encrypted())).await,
            "the first sync never gave the client the encrypted room");
        let left = client.get_room(&rid).expect("the encrypted room");
        // the send guard refuses a room none of whose peers it knows a device
        // for: the client must have the peer's keys before the link drops
        assert!(wait_until_known_device(&client).await, "the client never learned the peer's device");
        // a request is left unsent in the encrypted room: queued while the server is down
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_left", "left unsent"), 0);
        // the failed send stops the room's queue: only the resume starts it again
        assert!(wait_until(HANG_GUARD_S, || !left.send_queue().is_enabled()).await,
            "the unsent request never stopped the room queue");
        // later: server back, the device query stalls, and the first successful
        // sync also brings the freshly joined encrypted room
        hs.synced.store(false, Ordering::SeqCst);
        hs.second_room.store(true, Ordering::SeqCst);
        hs.keys_query_hold_ms.store(30_000, Ordering::SeqCst);
        srv.restart().await;
        let h2 = h;
        let t0 = std::time::Instant::now();
        let mut seen: Option<Value> = None;
        let mut queue_held = false;
        // the bound only keeps a broken run from hanging
        while t0.elapsed() < Duration::from_secs(60) && seen.is_none() {
            let v = tokio::task::spawn_blocking(move || {
                let p = barechat_sync_poll(h2 as *mut BareChatClient);
                let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
                barechat_free_string(p);
                serde_json::from_str::<Value>(&s).unwrap_or(Value::Null)
            }).await.unwrap();
            if let Some(rooms) = v["rooms"].as_array() {
                if let Some(r) = rooms.iter().find(|r| r["id"] == ROOM2 || r["room_id"] == ROOM2) { seen = Some(r.clone()); queue_held = !left.send_queue().is_enabled(); }
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        drop((left, client));
        destroy(h2).await;
        srv.stop();
        let room = seen.expect("the joined room never reached the room list");
        assert!(room["is_encrypted"] != json!(false), "a joined encrypted room was reported plain: {room}");
        // A round held by the resume publishes its rooms only after the queue
        // is enabled; the resume is still stalled on the key query here.
        assert!(queue_held, "the joined room reached the room list only after the queue resume ended: the resume's device refresh held the round");
    }

    /// A real peer device: its machine, and what the server answers for it.
    async fn make_peer_device(device: &str) -> (matrix_sdk_crypto::OlmMachine, (String, Value, Option<(String, Value)>)) {
        use matrix_sdk_crypto::{types::requests::AnyOutgoingRequest, DecryptionSettings, EncryptionSyncChanges, OlmMachine, TrustRequirement};
        let bob = OlmMachine::new(ruma::user_id!("@peer:localhost"), device.into()).await;
        let counts = std::collections::BTreeMap::new();
        bob.receive_sync_changes(
            EncryptionSyncChanges { to_device_events: vec![], changed_devices: &Default::default(),
                one_time_keys_counts: &counts, unused_fallback_keys: None, next_batch_token: None },
            &DecryptionSettings { sender_device_trust_requirement: TrustRequirement::Untrusted },
        ).await.unwrap();
        for req in bob.outgoing_requests().await.unwrap() {
            if let AnyOutgoingRequest::KeysUpload(up) = req.request() {
                let dk = up.device_keys.as_ref().expect("device keys");
                let (id, k) = up.one_time_keys.iter().next().expect("one-time key");
                let slot = (device.to_owned(), serde_json::from_str(dk.json().get()).unwrap(),
                    Some((id.to_string(), serde_json::from_str(k.json().get()).unwrap())));
                return (bob, slot);
            }
        }
        panic!("no keys upload request");
    }

    /// Feeds the peer device every to-device message the server got for it,
    /// then returns how many of the encrypted events the server holds it can
    /// decrypt (event type, body-or-name).
    async fn readable_events(bob: &matrix_sdk_crypto::OlmMachine, device: &str, hs: &Hs) -> usize {
        use matrix_sdk_crypto::{DecryptionSettings, EncryptionSyncChanges, TrustRequirement};
        let st = DecryptionSettings { sender_device_trust_requirement: TrustRequirement::Untrusted };
        let mut events: Vec<ruma::serde::Raw<ruma::events::AnyToDeviceEvent>> = Vec::new();
        let sends: Vec<(String, String, String)> = hs.log.lock().unwrap().iter().cloned().collect();
        for (m, p, b) in sends.iter() {
            if m != "PUT" || !p.contains("/sendToDevice/m.room.encrypted/") { continue; }
            let v: Value = serde_json::from_str(b).unwrap_or(Value::Null);
            if let Some(c) = v["messages"][PEER][device].as_object() {
                let ev = json!({"type": "m.room.encrypted", "sender": ME, "content": c});
                events.push(ruma::serde::Raw::new(&ev).unwrap().cast_unchecked());
            }
        }
        let counts = std::collections::BTreeMap::new();
        bob.receive_sync_changes(
            EncryptionSyncChanges { to_device_events: events, changed_devices: &Default::default(),
                one_time_keys_counts: &counts, unused_fallback_keys: None, next_batch_token: None }, &st,
        ).await.unwrap();
        let mut n = 0;
        for (m, p, b) in sends.iter() {
            if m != "PUT" || !p.contains("/send/m.room.encrypted/") { continue; }
            let content: Value = serde_json::from_str(b).unwrap_or(Value::Null);
            let txn = p.rsplit('/').next().unwrap();
            let wire = json!({"type": "m.room.encrypted", "event_id": format!("$sent_{txn}:localhost"),
                "sender": ME, "origin_server_ts": 1_700_000_000_000u64, "content": content});
            let raw: ruma::serde::Raw<matrix_sdk_crypto::types::events::room::encrypted::EncryptedEvent> =
                ruma::serde::Raw::new(&wire).unwrap().cast_unchecked();
            if bob.decrypt_room_event(&raw, ruma::room_id!("!resume:localhost"), &st).await.is_ok() { n += 1; }
        }
        n
    }

    /// The scenario media_offline_send through the app's own entries (ffi send
    /// text, ffi send file, the sync loop): A knows B's first device, the
    /// server goes away, a text and a file are queued, B logs in a second
    /// device meanwhile, the server returns. Both events the queue sends must
    /// be readable by BOTH of B's devices.
    #[tokio::test(flavor = "multi_thread")]
    async fn app_text_and_file_queued_offline_are_readable_by_a_device_b_added_meanwhile() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob1, slot1) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot1);
        let (bob2, slot2) = make_peer_device("PEERNEW").await;
        *hs.peer_dev2.lock().unwrap() = Some(slot2);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        let big = vec![7u8; 200_000];
        // online: A learns B's first device and shares a session with it
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &big), 0);
        tokio::time::sleep(Duration::from_secs(8)).await;
        assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the server is down");
        hs.listed2.store(true, Ordering::SeqCst);
        let dropped_before = keep_long_polls(&hs);
        srv.restart().await;
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 3).await;
        let dropped = long_polls_dropped(&hs);
        tokio::time::sleep(Duration::from_secs(1)).await;
        let (r1, r2) = (readable_events(&bob1, "PEERDEV", &hs).await, readable_events(&bob2, "PEERNEW", &hs).await);
        eprintln!("[app path] sent_ok={ok} puts={} readable first device={r1} new device={r2}", message_puts(&hs));
        destroy(h).await;
        srv.stop();
        assert!(ok, "the queued text and file never reached the room after the server returned");
        assert_eq!(dropped, dropped_before, "the queue waited for a long poll to end");
        // events: online text + queued text + file event; the online one predates the new device
        assert_eq!(r1, 3, "B's first device must read all three events");
        assert!(r2 >= 2, "B's second device must read the text and the file queued while offline (read {r2})");
    }

    /// SLOW DEVICE LIST: the server is back but does not answer /keys/query
    /// for longer than the resume's refresh budget, and B has logged in a
    /// second device meanwhile. Nothing queued may be encrypted before the
    /// answer: a key already used for the text cannot reach the new device.
    #[tokio::test(flavor = "multi_thread")]
    async fn nothing_queued_is_encrypted_before_the_device_list_answers() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob1, slot1) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot1);
        let (bob2, slot2) = make_peer_device("PEERNEW").await;
        *hs.peer_dev2.lock().unwrap() = Some(slot2);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        tokio::time::sleep(Duration::from_secs(8)).await;
        hs.listed2.store(true, Ordering::SeqCst);
        hs.peer_query_closed.store(true, Ordering::SeqCst);
        srv.restart().await;
        let early = wait_until(30, || message_puts(&hs) >= 2).await;
        hs.peer_query_closed.store(false, Ordering::SeqCst);
        assert!(!early, "the queued text was sent while the device list was still unanswered");
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 2).await, "the queued text never reached the room after the device list answered");
        tokio::time::sleep(Duration::from_secs(1)).await;
        let (r1, r2) = (readable_events(&bob1, "PEERDEV", &hs).await, readable_events(&bob2, "PEERNEW", &hs).await);
        destroy(h).await;
        srv.stop();
        assert_eq!((r1, r2), (2, 1), "both of B's devices must read the text queued while offline");
    }

    /// Online with B's first device known and sent to, a second device of B
    /// listed from now on; `cut` then breaks the continuity, and the text
    /// typed after it must be read by BOTH devices.
    async fn typed_after(cut: impl AsyncFnOnce(&Arc<Hs>, &Server, usize)) {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob1, slot1) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot1);
        let (bob2, slot2) = make_peer_device("PEERNEW").await;
        *hs.peer_dev2.lock().unwrap() = Some(slot2);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        cut(&hs, &srv, h).await;
        assert_eq!(start_text(h, "t_back", "typed after it"), 0);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 2).await, "the text never reached the room");
        tokio::time::sleep(Duration::from_secs(1)).await;
        let (r1, r2) = (readable_events(&bob1, "PEERDEV", &hs).await, readable_events(&bob2, "PEERNEW", &hs).await);
        hs.sync_closed.store(false, Ordering::SeqCst);
        destroy(h).await;
        srv.stop();
        assert_eq!((r1, r2), (2, 1), "B's new device must read the text typed after the break");
    }

    /// The server is back and no sync round has been answered yet: the list
    /// asked under a minute ago, before the outage, is not trusted.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_text_typed_before_the_first_sync_round_reaches_a_device_added_in_the_outage() {
        typed_after(async |hs, srv, _| {
            srv.stop();
            // the sync round in flight fails
            tokio::time::sleep(Duration::from_secs(2)).await;
            hs.listed2.store(true, Ordering::SeqCst);
            hs.sync_closed.store(true, Ordering::SeqCst);
            srv.restart().await;
        }).await;
    }

    /// A sleep nothing has noticed yet (the watch looks every few seconds)
    /// cancels the list as well.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_text_typed_right_after_a_sleep_reaches_a_device_added_during_it() {
        typed_after(async |hs, _, h| {
            hs.listed2.store(true, Ordering::SeqCst);
            let client = unsafe { &*(h as *const BareChatClient) }.client.clone().expect("client");
            client.test_sleep_since_device_lists(Duration::from_secs(600));
        }).await;
    }

    /// A text queued while the server is away, in a room with `extra` members
    /// besides the peer; `arm` sets how the returned server answers. Returns
    /// how long after the return the text reached the room (None: not within
    /// the hang guard), how many key queries named the peer by then, and how
    /// many of the two messages the peer's device reads.
    async fn queued_in_a_room(extra: Vec<String>, arm: impl FnOnce(&Hs)) -> (Option<Duration>, usize, usize) {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(2_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        *hs.extra_members.lock().unwrap() = extra;
        let (bob, slot) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        tokio::time::sleep(Duration::from_secs(8)).await;
        arm(&hs);
        let peer_queries = |hs: &Hs| hs.count(|_, p, b| p.ends_with("/keys/query") && b.contains(PEER));
        let before = peer_queries(&hs);
        srv.restart().await;
        let t0 = std::time::Instant::now();
        let sent = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 2).await.then(|| t0.elapsed());
        let asked = peer_queries(&hs) - before;
        tokio::time::sleep(Duration::from_secs(1)).await;
        let read = readable_events(&bob, "PEERDEV", &hs).await;
        destroy(h).await;
        srv.stop();
        eprintln!("[queued in a room] sent after {sent:?} peer queries={asked} readable={read}");
        (sent, asked, read)
    }

    /// 60 members, 150 ms per key query: they are asked in one query, the
    /// text goes out long before the hold limit, and the peer, answered with a
    /// device, is not asked again while the members without one are.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_large_room_is_asked_in_one_query_after_an_outage() {
        let extra = (0..59).map(|i| format!("@m{i}:localhost")).collect();
        let (sent, asked, read) = queued_in_a_room(extra, |hs| hs.query_delay_ms.store(150, Ordering::SeqCst)).await;
        let sent = sent.expect("the queued text never reached the room of 60 members");
        assert!(sent < Duration::from_secs(50), "the text waited for the hold limit ({sent:?})");
        assert_eq!(asked, 1, "a member already answered was asked again");
        assert_eq!(read, 2);
    }

    /// One member's server is dead: the query answers after 10 s and names it
    /// in `failures`, which is an answer.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_member_reported_in_failures_does_not_hold_the_queue() {
        let gone = "@gone:dead.example".to_owned();
        let (sent, _, read) = queued_in_a_room(vec![gone.clone()], |hs| *hs.dead_user.lock().unwrap() = Some(gone.clone())).await;
        let sent = sent.expect("a member of a dead server kept the text from the room");
        assert!(sent < Duration::from_secs(50), "the text waited for the hold limit ({sent:?})");
        assert_eq!(read, 2);
    }

    /// One member's device list never arrives while /sync answers: the room
    /// is held up to the limit, then the text goes to the devices known.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_device_list_that_never_arrives_holds_the_queue_no_longer_than_the_limit() {
        let mute = "@mute:localhost".to_owned();
        let (sent, _, read) = queued_in_a_room(vec![mute.clone()], |hs| *hs.silent_user.lock().unwrap() = Some(mute.clone())).await;
        let sent = sent.expect("the text never reached the room");
        assert!(sent >= Duration::from_secs(45), "the text did not wait for the answer ({sent:?})");
        assert_eq!(read, 2);
    }

    /// A room whose upload has gone and whose event is still a dependent
    /// request is woken although another room stays held for its device list.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_dependent_only_room_goes_while_another_room_is_held() {
        use matrix_sdk::attachment::AttachmentConfig;
        use matrix_sdk_base::store::SentRequestKey;
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(2_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        hs.second_room.store(true, Ordering::SeqCst);
        hs.second_room_plain.store(true, Ordering::SeqCst);
        let mute = "@mute:localhost".to_owned();
        *hs.extra_members.lock().unwrap() = vec![mute.clone()];
        let (_bob, slot) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        let client = unsafe { &*(h as *mut BareChatClient) }.client.clone().unwrap();
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        // In the other room: what the queue holds once an upload has gone.
        let plain = client.get_room(&matrix_sdk::ruma::RoomId::parse(ROOM2).unwrap()).expect("room");
        let queue = plain.send_queue();
        queue.set_enabled(false);
        queue.send_attachment("pic.png", mime::IMAGE_PNG, vec![7u8; 64], AttachmentConfig::new())
            .await.expect("queued attachment");
        let db = client.state_store();
        let upload = db.load_send_queue_requests(plain.room_id()).await.unwrap()[0].transaction_id.clone();
        let sent: SentRequestKey = serde_json::from_value(json!({
            "Media": {"file": {"url": "mxc://localhost/uploaded"}, "thumbnail": null}
        })).unwrap();
        db.mark_dependent_queued_requests_as_ready(plain.room_id(), &upload, sent).await.unwrap();
        db.remove_send_queue_request(plain.room_id(), &upload).await.unwrap();
        tokio::time::sleep(Duration::from_secs(8)).await;
        *hs.silent_user.lock().unwrap() = Some(mute);
        srv.restart().await;
        let t0 = std::time::Instant::now();
        let file_event = |hs: &Hs| hs.count(|m, _, b| m == "PUT" && b.contains("pic.png"));
        let went = wait_until(HANG_GUARD_S, || file_event(&hs) >= 1).await.then(|| t0.elapsed());
        drop((plain, client));
        destroy(h).await;
        srv.stop();
        let went = went.expect("the file's event never went");
        assert!(went < Duration::from_secs(40), "the file waited for another room's hold ({went:?})");
    }

    /// A member without any device and a server that takes 6 s per key query:
    /// the retry inside the resume's budget is cut short. Everyone was already
    /// answered, so the text goes out when the budget ends and does not wait
    /// for the hold limit.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_retry_cut_by_the_budget_does_not_unanswer_the_room() {
        let extra = vec!["@nodevice:localhost".to_owned()];
        let (sent, _, read) = queued_in_a_room(extra, |hs| hs.query_delay_ms.store(6_000, Ordering::SeqCst)).await;
        let sent = sent.expect("the queued text never reached the room");
        assert!(sent < Duration::from_secs(45), "the text waited for the hold limit ({sent:?})");
        assert_eq!(read, 2);
    }

    /// A device the server has no one-time key for is normal. The message goes
    /// after the claim retries there already were, without a second round of
    /// claim and share, and the next message claims nothing.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_device_without_one_time_keys_costs_no_extra_claim_round() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob1, slot1) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot1);
        let (_bob2, mut slot2) = make_peer_device("PEERNEW").await;
        slot2.2 = None;
        *hs.peer_dev2.lock().unwrap() = Some(slot2);
        hs.listed2.store(true, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_one", "first"), 0);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await, "the text never reached the room");
        let first = hs.claims_asked.load(Ordering::SeqCst);
        assert_eq!(start_text(h, "t_two", "second"), 0);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 2).await, "the second text never reached the room");
        tokio::time::sleep(Duration::from_secs(1)).await;
        let second = hs.claims_asked.load(Ordering::SeqCst) - first;
        let read = readable_events(&bob1, "PEERDEV", &hs).await;
        destroy(h).await;
        srv.stop();
        eprintln!("[no one-time key] claims: first message={first} second={second}");
        assert!(first <= 3, "claims for the first message: {first}, the retries alone make 3");
        assert_eq!(second, 0, "the second message claimed again");
        assert_eq!(read, 2);
    }

    /// LIVE NETWORK: B adds a device between two messages and the server says
    /// so in a sync. The second message must be readable by both devices.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_message_after_the_server_named_a_new_device_is_readable_by_it() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.encrypted.store(true, Ordering::SeqCst);
        // the syncs come back often, so the change reaches the client at once
        hs.hold_ms.store(200, Ordering::SeqCst);
        let (bob1, slot1) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot1);
        let (bob2, slot2) = make_peer_device("PEERNEW").await;
        *hs.peer_dev2.lock().unwrap() = Some(slot2);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_one", "first"), 0);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await, "control: the first text must reach the room");
        hs.listed2.store(true, Ordering::SeqCst);
        hs.devices_changed.store(true, Ordering::SeqCst);
        // two more rounds: the one that carries the change has been applied
        let round = hs.sync_rounds.load(Ordering::SeqCst);
        assert!(wait_until(HANG_GUARD_S, || !hs.devices_changed.load(Ordering::SeqCst) && hs.sync_rounds.load(Ordering::SeqCst) >= round + 3).await);
        assert_eq!(start_text(h, "t_two", "second"), 0);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 2).await, "the second text never reached the room");
        tokio::time::sleep(Duration::from_secs(1)).await;
        let (r1, r2) = (readable_events(&bob1, "PEERDEV", &hs).await, readable_events(&bob2, "PEERNEW", &hs).await);
        destroy(h).await;
        srv.stop();
        assert_eq!((r1, r2), (2, 1), "the message sent after the change must reach the new device");
    }

    /// LIVE NETWORK: B logs a second device in while the one-time keys of the
    /// first are being claimed for the message being sent, and the client
    /// learns of it (another of its device-list requests answers) before the
    /// claim does. The message must not be encrypted until the new device has
    /// its key too.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_device_learned_during_the_claim_reads_the_message_being_sent() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob1, slot1) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot1);
        let (bob2, slot2) = make_peer_device("PEERNEW").await;
        *hs.peer_dev2.lock().unwrap() = Some(slot2);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        let client = unsafe { &*(h as *const BareChatClient) }.client.clone().expect("client");
        assert!(wait_until_known_device(&client).await, "control: the client knows the first device");
        hs.claim_closed.store(true, Ordering::SeqCst);
        assert_eq!(start_text(h, "t_one", "first"), 0);
        assert!(wait_until(HANG_GUARD_S, || hs.claims_asked.load(Ordering::SeqCst) >= 1).await, "control: keys of the first device are claimed");
        hs.listed2.store(true, Ordering::SeqCst);
        let peer = matrix_sdk::ruma::UserId::parse(PEER).unwrap();
        client.encryption().request_user_identity(&peer).await.expect("device list of the peer");
        assert_eq!(client.encryption().get_user_devices(&peer).await.expect("devices").devices().count(), 2,
            "control: the client learned the new device while the claim was out");
        assert_eq!(message_puts(&hs), 0, "control: nothing is sent while the claim is out");
        hs.claim_closed.store(false, Ordering::SeqCst);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await, "the text never reached the room");
        tokio::time::sleep(Duration::from_secs(1)).await;
        let (r1, r2) = (readable_events(&bob1, "PEERDEV", &hs).await, readable_events(&bob2, "PEERNEW", &hs).await);
        destroy(h).await;
        srv.stop();
        assert_eq!((r1, r2), (1, 1), "both of B's devices must read the message");
    }

    /// RESTORE entry: the app is closed with a text and a file still queued
    /// (sent while the server was down), B logs in a second device meanwhile,
    /// the app starts again (barechat_init restoring the saved session). The
    /// restore must not wake the persisted requests on the old session.
    #[tokio::test(flavor = "multi_thread")]
    async fn restore_does_not_wake_persisted_requests_before_the_recipients_are_refreshed() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob1, slot1) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot1);
        let (bob2, slot2) = make_peer_device("PEERNEW").await;
        *hs.peer_dev2.lock().unwrap() = Some(slot2);
        let srv = Server::start(hs.clone()).await;
        let (h, store) = open_in_store(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &vec![7u8; 200_000]), 0);
        tokio::time::sleep(Duration::from_secs(8)).await;
        assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the server is down");
        destroy(h).await;
        hs.listed2.store(true, Ordering::SeqCst);
        srv.restart().await;
        // the restarted app's syncs answer at once (the room is already in its store)
        hs.hold_ms.store(0, Ordering::SeqCst);
        // the device list answers a little late, as on a busy homeserver
        hs.keys_query_hold_ms.store(1_000, Ordering::SeqCst);
        let h2 = reopen(&srv, store).await;
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 3).await;
        tokio::time::sleep(Duration::from_secs(1)).await;
        let (r1, r2) = (readable_events(&bob1, "PEERDEV", &hs).await, readable_events(&bob2, "PEERNEW", &hs).await);
        eprintln!("[restore] sent_ok={ok} puts={} readable first device={r1} new device={r2}", message_puts(&hs));
        destroy(h2).await;
        srv.stop();
        assert!(ok, "the persisted text and file never reached the room after the restart");
        assert_eq!(r1, 3, "B's first device must read all three events");
        assert!(r2 >= 2, "B's second device must read the text and the file queued before the restart (read {r2})");
    }

    /// APP RETRY entry: a text the server refused (403) wedges its request and
    /// stops the room's queue; B logs in a second device meanwhile; the user
    /// taps retry (barechat_retry_pending_send). The retry wakes the queue, so
    /// it must first give the room a session that B's new device is in.
    #[tokio::test(flavor = "multi_thread")]
    async fn app_retry_of_a_wedged_send_is_readable_by_a_device_b_added_meanwhile() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob1, slot1) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot1);
        let (bob2, slot2) = make_peer_device("PEERNEW").await;
        *hs.peer_dev2.lock().unwrap() = Some(slot2);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        hs.send_status.store(403, Ordering::SeqCst);
        assert_eq!(start_text(h, "t_bad", "refused once"), 0);
        let mut txn = String::new();
        let got = wait_until(HANG_GUARD_S, || {
            let r = poll(h, "t_bad");
            if let Some(id) = r["local_id"].as_str() { txn = id.to_owned(); true } else { false }
        }).await;
        assert!(got, "the refused send must come back with its transaction id");
        hs.listed2.store(true, Ordering::SeqCst);
        hs.send_status.store(0, Ordering::SeqCst);
        let before = message_puts(&hs);
        let dropped_before = keep_long_polls(&hs);
        let (room_c, txn_c) = (CString::new(ROOM).unwrap(), CString::new(txn.clone()).unwrap());
        let answer = tokio::task::spawn_blocking(move || {
            let p = barechat_retry_pending_send(h as *mut BareChatClient, room_c.as_ptr(), txn_c.as_ptr());
            let a = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
            barechat_free_string(p);
            a
        }).await.unwrap();
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) > before).await;
        let dropped = long_polls_dropped(&hs);
        tokio::time::sleep(Duration::from_secs(1)).await;
        let (r1, r2) = (readable_events(&bob1, "PEERDEV", &hs).await, readable_events(&bob2, "PEERNEW", &hs).await);
        eprintln!("[retry] answer={answer} sent_ok={ok} puts={} readable first device={r1} new device={r2}", message_puts(&hs));
        destroy(h).await;
        srv.stop();
        assert!(ok, "the retried send never reached the room: {answer}");
        assert_eq!(dropped, dropped_before, "the retried send waited for a long poll to end");
        assert!(r1 >= 2, "B's first device must read the online text and the retried one (read {r1})");
        assert_eq!(r2, 1, "B's new device must read exactly the retried send (read {r2})");
    }

    /// media_offline_send in an encrypted room with a peer, through the app's
    /// own path (ffi send, the sync loop's resume): the first device query and
    /// the to-device sends fail while the items are queued and for a short
    /// window after the server is back. Both events the queue then sends must
    /// be DECRYPTABLE by the peer, not merely present in the room.
    #[tokio::test(flavor = "multi_thread")]
    async fn app_queued_offline_with_failed_key_query_and_to_device_are_decrypted_by_the_peer() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob, slot) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        hs.fail_e2ee.store(true, Ordering::SeqCst);
        hs.fail_to_device.store(true, Ordering::SeqCst);
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &vec![7u8; 200_000]), 0);
        tokio::time::sleep(Duration::from_secs(8)).await;
        assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the server is down");
        srv.restart().await;
        let hs2 = hs.clone();
        // the key query and claim recover after the resume has been refused and
        // asked again; the to-device send after it has been refused twice
        tokio::spawn(async move {
            wait_until(HANG_GUARD_S, || hs2.failed_e2ee.load(Ordering::SeqCst) >= 2).await;
            hs2.fail_e2ee.store(false, Ordering::SeqCst);
            wait_until(HANG_GUARD_S, || hs2.failed_to_device.load(Ordering::SeqCst) >= 2).await;
            hs2.fail_to_device.store(false, Ordering::SeqCst);
        });
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 3).await;
        tokio::time::sleep(Duration::from_secs(1)).await;
        let read = readable_events(&bob, "PEERDEV", &hs).await;
        eprintln!("[peer decrypts] sent_ok={ok} puts={} readable={read}", message_puts(&hs));
        destroy(h).await;
        srv.stop();
        assert!(ok, "the queued text and file never reached the room after the server returned");
        assert_eq!(read, 3, "the peer must decrypt the online text, the queued text and the file event (read {read})");
    }

    /// The dead link (blackhole) variant of the scenario with a peer device:
    /// whatever the queue sends after the link is back must be DECRYPTABLE by
    /// the peer, not merely present on the server.
    #[tokio::test(flavor = "multi_thread")]
    async fn app_queued_while_link_dead_is_decrypted_by_the_peer() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob, slot) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        hs.blackhole.store(true, Ordering::SeqCst);
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while dead"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &vec![7u8; 200_000]), 0);
        tokio::time::sleep(crate::client_build::HTTP_READ_TIMEOUT + Duration::from_secs(5)).await;
        assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the link is dead");
        hs.blackhole.store(false, Ordering::SeqCst);
        let ok = wait_until(DEAD_LINK_RESUME_BOUND_S, || message_puts(&hs) >= 3).await;
        tokio::time::sleep(Duration::from_secs(1)).await;
        let read = readable_events(&bob, "PEERDEV", &hs).await;
        eprintln!("[peer decrypts, dead link] sent_ok={ok} puts={} readable={read}", message_puts(&hs));
        destroy(h).await;
        srv.stop();
        assert!(ok, "the queued text and file never reached the room after the link came back");
        assert_eq!(read, 3, "the peer must decrypt the online text, the queued text and the file event (read {read})");
    }

    /// Nothing was ever sent to the peer before the outage: the first device
    /// query fails when the items are queued, so the peer's device is not even
    /// known then. After the resume both queued events must be decryptable.
    #[tokio::test(flavor = "multi_thread")]
    async fn app_first_ever_sends_queued_offline_are_decrypted_by_the_peer() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob, slot) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &vec![7u8; 200_000]), 0);
        tokio::time::sleep(Duration::from_secs(8)).await;
        assert_eq!(message_puts(&hs), 0, "nothing may reach the room while the server is down");
        srv.restart().await;
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 2).await;
        tokio::time::sleep(Duration::from_secs(1)).await;
        let read = readable_events(&bob, "PEERDEV", &hs).await;
        eprintln!("[peer decrypts, first sends] sent_ok={ok} puts={} readable={read}", message_puts(&hs));
        destroy(h).await;
        srv.stop();
        assert!(ok, "the queued text and file never reached the room after the server returned");
        assert_eq!(read, 2, "the peer must decrypt the queued text and the file event (read {read})");
    }

    /// H4: the device refresh of the queue resume "succeeds" but the server's
    /// answer for the peer is an empty device list (the peer's devices are not
    /// visible to that /keys/query), so the room key is computed for nobody and
    /// the session is marked shared without any to-device message. The
    /// queued pair then goes out encrypted with a key the peer never got.
    #[tokio::test(flavor = "multi_thread")]
    async fn app_queued_offline_with_empty_device_list_answer_is_decrypted_by_the_peer() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (bob, slot) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &vec![7u8; 200_000]), 0);
        tokio::time::sleep(Duration::from_secs(8)).await;
        assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the server is down");
        hs.empty_peer_query.store(true, Ordering::SeqCst);
        srv.restart().await;
        let hs2 = hs.clone();
        // the peer's device appears once the resume has had the empty answer and
        // asked again (a resume that does not ask again never gets it)
        tokio::spawn(async move {
            wait_until(HANG_GUARD_S, || hs2.empty_answers.load(Ordering::SeqCst) >= 2).await;
            hs2.empty_peer_query.store(false, Ordering::SeqCst);
        });
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 3).await;
        tokio::time::sleep(Duration::from_secs(1)).await;
        let read = readable_events(&bob, "PEERDEV", &hs).await;
        let todev = hs.count(|m, p, _| m == "PUT" && p.contains("/sendToDevice/"));
        eprintln!("[empty device list] sent_ok={ok} puts={} to_device_puts={todev} readable={read}", message_puts(&hs));
        destroy(h).await;
        srv.stop();
        assert!(ok, "the queued text and file never reached the room after the server returned");
        assert_eq!(read, 3, "the peer must decrypt the online text, the queued text and the file event (read {read})");
    }

    /// A member that never has a device (an invited bot without keys) must not
    /// stop the account's sending: after the resume's own budget the queue
    /// wakes as it always did and the queued pair reaches the room.
    #[tokio::test(flavor = "multi_thread")]
    async fn member_without_any_device_does_not_block_the_queue_after_the_budget() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        let (_bob, slot) = make_peer_device("PEERDEV").await;
        *hs.peer_dev.lock().unwrap() = Some(slot);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        srv.stop();
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while down"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &vec![7u8; 200_000]), 0);
        tokio::time::sleep(Duration::from_secs(8)).await;
        assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the server is down");
        // the peer's device list is empty for good
        hs.empty_peer_query.store(true, Ordering::SeqCst);
        let dropped_before = keep_long_polls(&hs);
        srv.restart().await;
        let t0 = std::time::Instant::now();
        // the resume wakes the queue when its budget ends, device or not
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 3).await;
        let dropped = long_polls_dropped(&hs);
        let took = t0.elapsed();
        destroy(h).await;
        srv.stop();
        assert!(ok, "a member without any device kept the queued text and file from the room (waited {took:?})");
        assert_eq!(dropped, dropped_before, "the queue waited for a long poll to end (waited {took:?})");
    }

    // START_RESUME_TIMING_TESTS
    // purpose: how long a queued text waits after the way to the server is back.
    // The bound is the product's: 5 s, whatever cut the link.
    const RESUME_BOUND: Duration = Duration::from_secs(5);

    enum Cut {
        /// The server is stopped: connects are refused.
        Refused(u64),
        /// Packets vanish on old and new connections, then the link is back.
        Dead(u64),
        /// The open connections are dead for good, new ones work at once: an
        /// address change, a NAT reset, a device that slept.
        OldConnectionsGone,
    }

    async fn timed_resume(cut: Cut, encrypted: bool) {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(encrypted, Ordering::SeqCst);
        if encrypted { give_peer_a_device(&hs).await; }
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(confirmed(h, &hs).await, "control: the online text must reach the room");
        let (what, back) = match cut {
            Cut::Refused(secs) => {
                srv.stop();
                tokio::time::sleep(Duration::from_millis(500)).await;
                assert_eq!(start_text(h, "t_off", "text while cut"), 0);
                tokio::time::sleep(Duration::from_secs(secs)).await;
                srv.restart().await;
                (format!("refused {secs}s"), std::time::Instant::now())
            }
            Cut::Dead(secs) => {
                hs.blackhole.store(true, Ordering::SeqCst);
                tokio::time::sleep(Duration::from_millis(500)).await;
                assert_eq!(start_text(h, "t_off", "text while cut"), 0);
                tokio::time::sleep(Duration::from_secs(secs)).await;
                assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the link is dead");
                hs.blackhole.store(false, Ordering::SeqCst);
                (format!("dead {secs}s"), std::time::Instant::now())
            }
            Cut::OldConnectionsGone => {
                hs.dead_below.store(hs.conns.load(Ordering::SeqCst), Ordering::SeqCst);
                let back = std::time::Instant::now();
                assert_eq!(start_text(h, "t_off", "text while cut"), 0);
                ("old connections gone".to_owned(), back)
            }
        };
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 2).await;
        let took = back.elapsed();
        eprintln!("[resume time] {what} encrypted={encrypted} sent={ok} took={}ms", took.as_millis());
        destroy(h).await;
        srv.stop();
        assert!(ok, "{what}: the queued text never reached the room");
        assert!(took <= RESUME_BOUND, "{what}: the queued text waited {took:?} after the link was back");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn resume_time_after_refused() { timed_resume(Cut::Refused(20), false).await; }
    #[tokio::test(flavor = "multi_thread")]
    async fn resume_time_after_short_dead_link() { timed_resume(Cut::Dead(10), false).await; }
    #[tokio::test(flavor = "multi_thread")]
    async fn resume_time_after_long_dead_link() { timed_resume(Cut::Dead(50), false).await; }
    #[tokio::test(flavor = "multi_thread")]
    async fn resume_time_after_long_dead_link_encrypted() { timed_resume(Cut::Dead(50), true).await; }
    #[tokio::test(flavor = "multi_thread")]
    async fn resume_time_after_old_connections_gone() { timed_resume(Cut::OldConnectionsGone, false).await; }
    /// The local address is looked at every 5 s, then the send follows.
    const MOVED_BOUND: Duration = Duration::from_secs(7);

    /// The link stays dead long enough for the probes to slow down, then the
    /// device gets another address on a live network.
    #[tokio::test(flavor = "multi_thread")]
    async fn resume_time_after_a_long_silence_and_a_new_address() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let at = |last: u8| {
            crate::link_watch::TEST_LOCAL_ADDR.lock().unwrap()
                .insert(srv.port, std::net::IpAddr::from([10, 0, 0, last]));
        };
        at(1);
        crate::link_watch::TEST_SILENT_FAST.lock().unwrap().insert(srv.port, Duration::from_secs(4));
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        hs.blackhole.store(true, Ordering::SeqCst);
        assert_eq!(start_text(h, "t_off", "text while dead"), 0);
        tokio::time::sleep(Duration::from_secs(45)).await;
        hs.blackhole.store(false, Ordering::SeqCst);
        at(2);
        let back = std::time::Instant::now();
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await;
        let took = back.elapsed();
        eprintln!("[resume time] new address after a slowed watch sent={ok} took={}ms", took.as_millis());
        destroy(h).await;
        srv.stop();
        crate::link_watch::TEST_LOCAL_ADDR.lock().unwrap().remove(&srv.port);
        crate::link_watch::TEST_SILENT_FAST.lock().unwrap().remove(&srv.port);
        assert!(ok && took <= MOVED_BOUND, "the text waited {took:?} after the new address (sent={ok})");
    }

    /// A server that takes 4 s over a message while it answers everything
    /// else: the message is asked once more, not again and again, under the
    /// same transaction id, so a homeserver holds one event.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_slow_send_is_repeated_once_with_the_same_transaction() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.send_hold_ms.store(4_000, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_slow", "a slow server"), 0);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await);
        // long enough for the answer and for a further repeat to show
        tokio::time::sleep(Duration::from_secs(20)).await;
        let paths: Vec<String> = hs.log.lock().unwrap().iter()
            .filter(|(m, p, _)| m == "PUT" && p.contains("/send/m.room.message/"))
            .map(|(_, p, _)| p.clone()).collect();
        let events: std::collections::BTreeSet<&String> = paths.iter().collect();
        eprintln!("[slow send] puts={} events={}", paths.len(), events.len());
        destroy(h).await;
        srv.stop();
        assert_eq!(paths.len(), 2, "one request and one repeat: {paths:?}");
        assert_eq!(events.len(), 1, "one transaction id, one event: {paths:?}");
    }

    /// A server that errors for a few seconds stops the queue more than once
    /// while the link is fine: each stop is taken up again by the watch, not
    /// left to the end of the sync round's long poll.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn a_queue_stopped_again_by_server_errors_does_not_wait_for_the_long_poll() {
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        // the long poll in flight is the one the message would have to wait out
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await, "no long poll");
        // more refusals than the SDK's own repeats and one wake of the queue take
        hs.send_errors_left.store(8, Ordering::SeqCst);
        assert_eq!(start_text(h, "burst", "after-the-errors"), 0);
        let sent = wait_until(20, || hs.sends_accepted.load(Ordering::SeqCst) > 0).await;
        let left = hs.send_errors_left.load(Ordering::SeqCst);
        destroy(h).await;
        assert!(sent, "still queued 20 s after the send, {left} of 8 errors not yet asked for");
    }

    fn probes(hs: &Hs) -> usize { hs.count(|_, p, _| p.ends_with("/versions")) }

    /// A file in flight when the address changes: the connection it went out on
    /// is gone, and waiting for the upload's own timeout is not an option.
    #[tokio::test(flavor = "multi_thread")]
    async fn resume_time_of_a_file_after_an_address_change() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let at = |last: u8| {
            crate::link_watch::TEST_LOCAL_ADDR.lock().unwrap()
                .insert(srv.port, std::net::IpAddr::from([10, 0, 0, last]));
        };
        at(1);
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        hs.dead_below.store(hs.conns.load(Ordering::SeqCst), Ordering::SeqCst);
        // the upload goes out on a dead pooled connection
        assert_eq!(start_media(h, "m_off", "offline.pdf", &vec![7u8; 200_000]), 0);
        // the second probe: the first one's answer has been taken in, so the
        // watch knows the address it is changing from
        assert!(wait_until(HANG_GUARD_S, || probes(&hs) >= 2).await, "a waiting file starts the watch");
        at(2);
        let back = std::time::Instant::now();
        let ok = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await;
        let took = back.elapsed();
        eprintln!("[resume time] address change, file sent={ok} took={}ms", took.as_millis());
        destroy(h).await;
        srv.stop();
        crate::link_watch::TEST_LOCAL_ADDR.lock().unwrap().remove(&srv.port);
        assert!(ok && took <= MOVED_BOUND, "the file waited {took:?} after the address change (sent={ok})");
    }

    /// The watch costs nothing while nothing waits, and while the link is dead
    /// it asks at a steady slow pace.
    #[tokio::test(flavor = "multi_thread")]
    async fn the_link_is_probed_only_while_something_waits() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_text(h, "t_on", "online first"), 0);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await);
        tokio::time::sleep(Duration::from_secs(5)).await;
        let idle_from = probes(&hs);
        tokio::time::sleep(Duration::from_secs(12)).await;
        assert_eq!(probes(&hs), idle_from, "the server was probed with nothing to send");

        hs.blackhole.store(true, Ordering::SeqCst);
        tokio::time::sleep(Duration::from_secs(20)).await;
        let idle_dead = hs.swallowed.load(Ordering::SeqCst);
        assert_eq!(start_text(h, "t_off", "text while dead"), 0);
        tokio::time::sleep(Duration::from_secs(60)).await;
        let waiting_dead = hs.swallowed.load(Ordering::SeqCst) - idle_dead;
        eprintln!("[requests] dead link: {idle_dead} in 20 s with nothing to send, {waiting_dead} in 60 s with a text waiting");
        destroy(h).await;
        srv.stop();
        // one probe per PROBE_EVERY + PROBE_TIMEOUT, plus the retries of the
        // send and of the sync round
        assert!(waiting_dead <= 30, "{waiting_dead} requests in a minute on a dead link");
    }
    // END_RESUME_TIMING_TESTS

    // START_RECEIVE_TESTS
    // purpose: how long the next sync round takes to reach the server after the
    // connections the client holds stopped carrying anything.

    /// The open connections swallow everything, new ones work; `then` is what
    /// else happens at that moment. The time until a round arrives again.
    async fn next_round_after_connections_are_gone(budget_s: u64, then: impl FnOnce(u16)) -> Duration {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(3_000, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        crate::sync_loop::TEST_ROUND_BUDGETS.lock().unwrap().insert(srv.port, Duration::from_secs(budget_s));
        crate::link_watch::TEST_LOCAL_ADDR.lock().unwrap().insert(srv.port, std::net::IpAddr::from([10, 0, 0, 1]));
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 3).await);
        hs.dead_below.store(hs.conns.load(Ordering::SeqCst), Ordering::SeqCst);
        then(srv.port);
        let (gone, rounds) = (std::time::Instant::now(), hs.sync_rounds.load(Ordering::SeqCst));
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) > rounds).await, "no round ever again");
        let took = gone.elapsed();
        destroy(h).await;
        srv.stop();
        crate::sync_loop::TEST_ROUND_BUDGETS.lock().unwrap().remove(&srv.port);
        crate::link_watch::TEST_LOCAL_ADDR.lock().unwrap().remove(&srv.port);
        crate::link_watch::TEST_WALL_JUMP.lock().unwrap().remove(&srv.port);
        eprintln!("[receive] next round after {}ms", took.as_millis());
        took
    }

    /// Nothing tells of the loss: one round fails, and the next one goes over a
    /// new connection at once, without a pause and without trying another of
    /// the old ones.
    #[tokio::test(flavor = "multi_thread")]
    async fn after_a_round_nobody_answered_the_next_one_takes_a_new_connection() {
        let took = next_round_after_connections_are_gone(12, |_| {}).await;
        // up to 3 s of the round that was in flight, then the 12 s budget
        assert!(took < Duration::from_secs(18), "one round's budget is 12 s, the next round came after {took:?}");
    }

    /// The device slept: the round in flight is not waited for.
    #[tokio::test(flavor = "multi_thread")]
    async fn after_a_sleep_the_round_in_flight_is_made_again() {
        let took = next_round_after_connections_are_gone(60, |port| {
            crate::link_watch::TEST_WALL_JUMP.lock().unwrap().insert(port, Duration::from_secs(600));
        }).await;
        assert!(took < Duration::from_secs(8), "after a sleep the next round came after {took:?}");
    }

    /// An 8 MB file going out slowly (or stuck) when the process finds that it
    /// did not run. The number of times its upload began.
    async fn uploads_around_a_sleep(stuck: bool) -> usize {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.upload_pause_ms.store(100, Ordering::SeqCst);
        hs.first_upload_stuck.store(stuck, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        assert_eq!(start_media(h, "m_big", "big.pdf", &vec![7u8; 8 * 1024 * 1024]), 0);
        assert!(wait_until(HANG_GUARD_S, || hs.uploads.load(Ordering::SeqCst) >= 1).await, "no upload");
        tokio::time::sleep(Duration::from_secs(1)).await;
        assert_eq!(message_puts(&hs), 0, "the upload was over before the sleep");
        let slept = std::time::Instant::now();
        crate::link_watch::TEST_WALL_JUMP.lock().unwrap().insert(srv.port, Duration::from_secs(600));
        let sent = wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await;
        eprintln!("[upload] stuck={stuck} sent={sent} {}ms after the sleep", slept.elapsed().as_millis());
        destroy(h).await;
        srv.stop();
        crate::link_watch::TEST_WALL_JUMP.lock().unwrap().remove(&srv.port);
        assert!(sent, "the file never reached the room");
        hs.uploads.load(Ordering::SeqCst)
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_large_upload_still_going_out_is_not_sent_again_after_a_sleep() {
        assert_eq!(uploads_around_a_sleep(false).await, 1, "a live upload was started over");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_large_upload_that_stopped_is_sent_again_after_a_sleep() {
        assert_eq!(uploads_around_a_sleep(true).await, 2);
    }

    /// The sleep falls between two rounds (a server that answers at once makes
    /// the loop pause between them): the next round must not go out on an old
    /// connection.
    #[tokio::test(flavor = "multi_thread")]
    async fn after_a_sleep_between_rounds_the_next_one_takes_a_new_connection() {
        init_logging();
        let hs = Arc::new(Hs::default());
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        // past the echo rounds: five seconds between two rounds now
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 8).await);
        tokio::time::sleep(Duration::from_secs(1)).await;
        hs.dead_below.store(hs.conns.load(Ordering::SeqCst), Ordering::SeqCst);
        crate::link_watch::TEST_WALL_JUMP.lock().unwrap().insert(srv.port, Duration::from_secs(600));
        let (slept, rounds) = (std::time::Instant::now(), hs.sync_rounds.load(Ordering::SeqCst));
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) > rounds).await, "no round ever again");
        let took = slept.elapsed();
        destroy(h).await;
        srv.stop();
        crate::link_watch::TEST_WALL_JUMP.lock().unwrap().remove(&srv.port);
        eprintln!("[receive] next round after a sleep between rounds {}ms", took.as_millis());
        assert!(took < Duration::from_secs(12), "after a sleep between rounds the next one came after {took:?}");
    }

    /// Another network, nothing to send.
    #[tokio::test(flavor = "multi_thread")]
    async fn after_an_address_change_the_round_in_flight_is_made_again() {
        let took = next_round_after_connections_are_gone(60, |port| {
            crate::link_watch::TEST_LOCAL_ADDR.lock().unwrap().insert(port, std::net::IpAddr::from([10, 0, 0, 2]));
        }).await;
        assert!(took < Duration::from_secs(13), "after an address change the next round came after {took:?}");
    }

    /// A live, quiet link costs the long polls and nothing else.
    #[tokio::test(flavor = "multi_thread")]
    async fn a_quiet_link_costs_only_long_polls() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        tokio::time::sleep(Duration::from_secs(5)).await;
        // a round and the one-time-key upload that follows it
        let other = |_: &str, p: &str, _: &str| !p.ends_with("/sync") && !p.ends_with("/keys/upload");
        let (all, rounds, conns) = (hs.count(other), hs.sync_rounds.load(Ordering::SeqCst), hs.conns.load(Ordering::SeqCst));
        tokio::time::sleep(Duration::from_secs(65)).await;
        let (other, rounds, conns) = (hs.count(other) - all, hs.sync_rounds.load(Ordering::SeqCst) - rounds, hs.conns.load(Ordering::SeqCst) - conns);
        destroy(h).await;
        srv.stop();
        eprintln!("[receive] quiet 65 s: other_requests={other} rounds={rounds} new_connections={conns}");
        assert!(other == 0 && rounds <= 3 && conns == 0, "65 quiet seconds: other_requests={other} rounds={rounds} new_connections={conns}");
    }
    // END_RECEIVE_TESTS

    #[test]
    fn recipient_refresh_line_has_counts_only_and_marks_a_failed_read() {
        use crate::e2ee_guard::recipient_refresh_line;
        assert_eq!(recipient_refresh_line(0, true, Ok(1), Ok(0)),
            "recipient_refresh: member=0 query=ok devices_before=1 devices_after=0 read=ok");
        assert_eq!(recipient_refresh_line(2, false, Ok(1), Err(())),
            "recipient_refresh: member=2 query=err devices_before=1 devices_after=err read=err");
    }

    /// The link goes DEAD (the server still accepts, nothing is ever answered:
    /// packets vanish) instead of refusing, a text and a file are queued, then
    /// the server answers again. Sync rounds recover on new connections; the
    /// queue must send both soon after that, not wait for the
    /// stalled request of its worker to time out.
    async fn run_blackhole(encrypted: bool, drop_hung: bool) {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        hs.encrypted.store(encrypted, Ordering::SeqCst);
        if encrypted { give_peer_a_device(&hs).await; }
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await, "two syncs while up");
        let big = vec![7u8; 200_000];
        assert_eq!(start_media(h, "m_online", "online.pdf", &big), 0);
        assert!(wait_until(HANG_GUARD_S, || message_puts(&hs) >= 1).await, "control: online file reaches the room");

        hs.blackhole.store(true, Ordering::SeqCst);
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(start_text(h, "t_off", "text while dead"), 0);
        assert_eq!(start_media(h, "m_off", "offline.pdf", &big), 0);
        // as long as a real cut: longer than the client's HTTP read timeout, so
        // the stalled request of the queue's worker has failed by the time the link is back
        tokio::time::sleep(crate::client_build::HTTP_READ_TIMEOUT + Duration::from_secs(5)).await;
        assert_eq!(message_puts(&hs), 1, "nothing may reach the room while the link is dead");

        hs.blackhole.store(false, Ordering::SeqCst);
        // Control for the cause: with the hung connections dropped the worker's
        // stalled request fails at once and the queue goes on.
        if drop_hung { srv.stop(); srv.restart().await; }
        eprintln!("[t={:?}] ---- link back", T0.get_or_init(std::time::Instant::now).elapsed());
        let t0 = std::time::Instant::now();
        let ok_text = wait_until(DEAD_LINK_RESUME_BOUND_S, || message_puts(&hs) >= 2).await;
        let ok_file = wait_until(if ok_text { DEAD_LINK_RESUME_BOUND_S } else { 1 }, || message_puts(&hs) >= 3 && uploads(&hs) >= 2).await;
        let took = t0.elapsed();
        if !(ok_text && ok_file) {
            for (m, p, _) in hs.log.lock().unwrap().iter() { eprintln!("[req] {m} {p}"); }
            eprintln!("[poll] text={} file={}", poll(h, "t_off"), poll(h, "m_off"));
        }
        destroy(h).await;
        srv.stop();
        assert!(ok_text, "no send request reached the server within {DEAD_LINK_RESUME_BOUND_S} s after it answered again (text; waited {took:?})");
        assert!(ok_file, "no send request reached the server within {DEAD_LINK_RESUME_BOUND_S} s after it answered again (file; waited {took:?})");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn text_and_file_queued_while_link_dead_reach_the_room_encrypted_room() { run_blackhole(true, false).await; }

    #[tokio::test(flavor = "multi_thread")]
    async fn text_and_file_queued_while_link_dead_reach_the_room_plain_room() { run_blackhole(false, false).await; }

    #[tokio::test(flavor = "multi_thread")]
    async fn control_text_and_file_queued_while_link_dead_reach_the_room_once_hung_connections_drop() { run_blackhole(true, true).await; }

    /// The HTTP read timeout must not cut the 30 s sync long poll: two held
    /// polls are answered (each ~30 s) and the loop goes on with the next.
    /// The wait is the measured full pass (71.5 s, worst of six runs) plus
    /// a quarter margin.
    #[tokio::test(flavor = "multi_thread")]
    async fn http_read_timeout_does_not_cut_the_sync_long_poll() {
        init_logging();
        let hs = Arc::new(Hs::default());
        hs.hold_ms.store(30_000, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        let ok = wait_until(90, || hs.sync_held_answered.load(Ordering::SeqCst) >= 2).await;
        let rounds = hs.sync_rounds.load(Ordering::SeqCst);
        destroy(h).await;
        srv.stop();
        assert!(ok, "two long polls held 30 s must be answered to the client, not cut by a timeout (rounds asked: {rounds})");
        assert!(rounds >= 3, "the loop must ask again after a held poll (rounds {rounds})");
    }

    /// A connect that never completes (a dead link drops the SYN; here a
    /// listener with backlog 0 whose accept queue is full drops it, locally and
    /// deterministically) must fail within HTTP_CONNECT_TIMEOUT, not hang until
    /// the kernel's SYN retries (up to ~127 s) or the request's total timeout.
    #[tokio::test(flavor = "multi_thread")]
    async fn hung_tcp_connect_fails_within_connect_timeout() {
        use std::net::SocketAddr;
        use tokio::net::{TcpSocket, TcpStream};
        let sock = TcpSocket::new_v4().expect("socket");
        sock.bind("127.0.0.1:0".parse::<SocketAddr>().unwrap()).expect("bind");
        let addr = sock.local_addr().expect("addr");
        let _listener = sock.listen(0).expect("listen");
        // Fill the accept queue (never accepted) until a connect no longer completes.
        let mut held = Vec::new();
        let mut saturated = false;
        for _ in 0..8 {
            match tokio::time::timeout(Duration::from_millis(700), TcpStream::connect(addr)).await {
                Ok(Ok(s)) => held.push(s),
                _ => { saturated = true; break; }
            }
        }
        assert!(saturated, "this kernel accepts connections past backlog 0, the hung-connect case cannot be built here");
        let client = crate::client_build::app_client_builder("http://127.0.0.1")
            .unwrap()
            .homeserver_url(format!("http://{addr}"))
            .build()
            .await
            .expect("client");
        let bound = crate::client_build::HTTP_CONNECT_TIMEOUT + Duration::from_secs(5);
        let t = std::time::Instant::now();
        let r = tokio::time::timeout(bound, client.server_versions()).await;
        let took = t.elapsed();
        drop(held);
        let res = r.unwrap_or_else(|_| panic!("connect still hanging after {took:?}: no connect timeout is applied (bound {bound:?})"));
        assert!(res.is_err(), "a request to a black-holed address cannot succeed");
        assert!(took >= Duration::from_secs(1), "failed too early ({took:?}), the connect was not actually hung");
    }

    /// An encrypted room whose /keys/query answers later than the guard's first
    /// refresh budget (RECIPIENT_REFRESH_BUDGET, 5 s): the recipient guard is
    /// setup, not a send standing still, so a send whose idle bound (18 s here,
    /// shorter than the setup) starts after the setup is still answered Sent.
    #[tokio::test(flavor = "multi_thread")]
    async fn media_send_in_encrypted_room_with_slow_key_query_is_sent_not_queued() {
        use crate::media_send::MEDIA_TEST_OVERRIDE;
        init_logging();
        let hs = Arc::new(Hs::default());
        // Syncs answer quickly, so the queue's outgoing crypto requests are not left
        // waiting for a long poll; only the guard's setup is slow here.
        hs.hold_ms.store(1_000, Ordering::SeqCst);
        hs.encrypted.store(true, Ordering::SeqCst);
        give_peer_a_device(&hs).await;
        // The peer's device list is not known yet: the guard has to ask for it.
        hs.empty_peer_query.store(true, Ordering::SeqCst);
        let srv = Server::start(hs.clone()).await;
        let h = open(&srv).await;
        assert!(wait_until(HANG_GUARD_S, || hs.sync_rounds.load(Ordering::SeqCst) >= 2).await);
        // The server now has the device but answers the query later than the
        // guard's first 5 s refresh budget, so the guard spends 5 s and then the
        // forced refresh, answered at the 10 s hold; 10 s of injected setup come
        // before that. The setup (20 s or more) is longer than the 18 s idle
        // bound, and the bound leaves the send itself room on a loaded machine.
        hs.empty_peer_query.store(false, Ordering::SeqCst);
        hs.keys_query_hold_ms.store(10_000, Ordering::SeqCst);
        MEDIA_TEST_OVERRIDE.lock().unwrap().push(("m_slowkeys".to_string(), 18_000, 10_000));
        let t0 = std::time::Instant::now();
        assert_eq!(start_media(h, "m_slowkeys", "slow.pdf", &[7u8; 119]), 0);
        let mut res = Value::Null;
        let done = wait_until(HANG_GUARD_S, || { res = poll(h, "m_slowkeys"); res["event_id"].is_string() || res["queued"] == json!(true) || res["failed"] == json!(true) }).await;
        let took = t0.elapsed();
        destroy(h).await;
        srv.stop();
        assert!(done, "the media job never ended (waited {took:?})");
        assert!(took >= Duration::from_secs(18), "the setup was not longer than the 18 s idle bound ({took:?}): {res}");
        assert!(res["event_id"].is_string(), "setup time was counted as idle time: job ended {res} after {took:?}");
    }
}
