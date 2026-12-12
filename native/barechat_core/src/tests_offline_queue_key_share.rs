// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// A message queued while the sender's network is down and sent by the send
// queue after the network is back must reach the other member readable: the
// room key of the megolm session that encrypted it has to arrive at the
// member's device. Observed through a mock homeserver that records every
// to-device message and answers /keys/query and /keys/claim from a real
// in-process OlmMachine standing for B; "readable" is B's own
// `decrypt_room_event` on the event the server received, never a local flag.
#[cfg(test)]
mod offline_queue_key_share {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use matrix_sdk_crypto::{
        types::requests::AnyOutgoingRequest, DecryptionSettings, EncryptionSyncChanges, OlmMachine,
        TrustRequirement,
    };
    use serde_json::{json, Value};
    use std::collections::BTreeMap;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ROOM: &str = "!offkey:localhost";
    const ALICE: &str = "@alice:localhost";
    const BOB: &str = "@bob:localhost";

    #[derive(Default)]
    struct Hs {
        /// Every request of the network being down is answered by dropping
        /// the connection.
        down: AtomicBool,
        /// Requests that got an answer, as (method, path-without-query, body).
        log: Mutex<Vec<(String, String, String)>>,
        /// Requests that arrived while down.
        refused: Mutex<Vec<String>>,
        /// B's devices as /keys/query and /keys/claim answer: (device id,
        /// device keys, one-time key, listed by the server yet).
        bob_devs: Mutex<Vec<BobDev>>,
        /// Sync tokens already handed out (first sync carries the room).
        synced: AtomicBool,
        /// Media uploads answered.
        uploads: std::sync::atomic::AtomicUsize,
        /// Milliseconds a /keys/query answer is held back (a slow server).
        query_delay_ms: std::sync::atomic::AtomicU64,
        /// Milliseconds a PUT /send answer is held back (a slow server).
        send_delay_ms: std::sync::atomic::AtomicU64,
    }

    struct BobDev { id: String, keys: Value, otk: Option<(String, Value)>, listed: bool }

    impl Hs {
        fn logged(&self, pred: impl Fn(&str, &str) -> bool) -> Vec<(String, String, String)> {
            self.log.lock().unwrap().iter().filter(|(m, p, _)| pred(m, p)).cloned().collect()
        }
    }

    fn sync_body() -> String {
        let ev = |ty: &str, sk: Option<&str>, sender: &str, n: u32, c: Value| {
            let mut e = json!({"type": ty, "sender": sender, "event_id": format!("$st{n}:localhost"),
                "origin_server_ts": 1_700_000_000_000i64 + n as i64, "content": c});
            if let Some(s) = sk { e["state_key"] = s.into(); }
            e
        };
        json!({"next_batch": "s_1", "rooms": {"join": {ROOM: {
            "state": {"events": [
                ev("m.room.create", Some(""), ALICE, 1, json!({"creator": ALICE, "room_version": "10"})),
                ev("m.room.member", Some(ALICE), ALICE, 2, json!({"membership": "join"})),
                ev("m.room.member", Some(BOB), BOB, 3, json!({"membership": "join"})),
                ev("m.room.encryption", Some(""), ALICE, 4, json!({"algorithm": "m.megolm.v1.aes-sha2"})),
            ]},
            "timeline": {"limited": false, "events": []},
        }}}}).to_string()
    }

    async fn serve(listener: TcpListener, hs: Arc<Hs>) {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else { return };
            let hs = hs.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 65536];
                let mut pending: Vec<u8> = Vec::new();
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
                    while pending.len() < header_end + len {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    }
                    let body = String::from_utf8_lossy(&pending[header_end..header_end + len]).to_string();
                    pending.drain(..header_end + len);
                    let mut first = headers.lines().next().unwrap_or("").split_whitespace();
                    let method = first.next().unwrap_or("").to_owned();
                    let full = first.next().unwrap_or("").to_owned();
                    let path = full.split('?').next().unwrap_or("").to_owned();
                    if hs.down.load(Ordering::SeqCst) {
                        hs.refused.lock().unwrap().push(format!("{method} {path}"));
                        return; // drop the connection: a transport error for the client
                    }
                    hs.log.lock().unwrap().push((method.clone(), path.clone(), body.clone()));
                    let mut status = "200 OK";
                    let out: String = if path.ends_with("/sync") {
                        if !hs.synced.swap(true, Ordering::SeqCst) { sync_body() }
                        else { json!({"next_batch": "s_2"}).to_string() }
                    } else if path.ends_with("/media/config") {
                        json!({"m.upload.size": 50_000_000}).to_string()
                    } else if path.ends_with("/media/v3/upload") {
                        hs.uploads.fetch_add(1, Ordering::SeqCst);
                        json!({"content_uri": "mxc://localhost/uploaded"}).to_string()
                    } else if path.ends_with("/keys/upload") {
                        json!({"one_time_key_counts": {"signed_curve25519": 50}}).to_string()
                    } else if path.ends_with("/keys/query") {
                        let d = hs.query_delay_ms.load(Ordering::SeqCst);
                        if d > 0 { tokio::time::sleep(Duration::from_millis(d)).await; }
                        let mut dk = json!({});
                        let asked: Value = serde_json::from_str(&body).unwrap_or(json!({}));
                        if asked["device_keys"].get(BOB).is_some() {
                            let mut m = serde_json::Map::new();
                            for d in hs.bob_devs.lock().unwrap().iter().filter(|d| d.listed) {
                                m.insert(d.id.clone(), d.keys.clone());
                            }
                            dk[BOB] = Value::Object(m);
                        }
                        json!({"device_keys": dk, "failures": {}}).to_string()
                    } else if path.ends_with("/keys/claim") {
                        let mut otks = json!({});
                        let asked: Value = serde_json::from_str(&body).unwrap_or(json!({}));
                        let mut m = serde_json::Map::new();
                        for d in hs.bob_devs.lock().unwrap().iter_mut() {
                            if asked["one_time_keys"][BOB].get(&d.id).is_none() { continue; }
                            if let Some((id, k)) = d.otk.take() { m.insert(d.id.clone(), json!({id: k})); }
                        }
                        if !m.is_empty() { otks[BOB] = Value::Object(m); }
                        json!({"one_time_keys": otks, "failures": {}}).to_string()
                    } else if path.contains("/sendToDevice/") {
                        "{}".to_string()
                    } else if method == "PUT" && path.contains("/send/") {
                        let d = hs.send_delay_ms.load(Ordering::SeqCst);
                        if d > 0 { tokio::time::sleep(Duration::from_millis(d)).await; }
                        let txn = path.rsplit('/').next().unwrap_or("x");
                        json!({"event_id": format!("$sent_{txn}:localhost")}).to_string()
                    } else if method == "GET" && (path.contains("/state/") || path.contains("/account_data/")) {
                        status = "404 Not Found";
                        json!({"errcode": "M_NOT_FOUND", "error": "not found"}).to_string()
                    } else if path.ends_with("/members") || path.ends_with("/messages") {
                        json!({"chunk": [], "start": "s", "end": "e"}).to_string()
                    } else if path.ends_with("/versions") {
                        json!({"versions": ["v1.11"]}).to_string()
                    } else {
                        "{}".to_string()
                    };
                    let resp = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{out}", out.len());
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    /// B: a real OlmMachine with its device keys and one one-time key taken
    /// from the /keys/upload request the machine itself builds.
    async fn make_bob(hs: &Hs, device: &str, listed: bool) -> OlmMachine {
        let bob = OlmMachine::new(ruma::user_id!("@bob:localhost"), device.into()).await;
        let counts = BTreeMap::new();
        bob.receive_sync_changes(
            EncryptionSyncChanges {
                to_device_events: vec![],
                changed_devices: &Default::default(),
                one_time_keys_counts: &counts,
                unused_fallback_keys: None,
                next_batch_token: None,
            },
            &DecryptionSettings { sender_device_trust_requirement: TrustRequirement::Untrusted },
        ).await.unwrap();
        for req in bob.outgoing_requests().await.unwrap() {
            if let AnyOutgoingRequest::KeysUpload(up) = req.request() {
                let dk = up.device_keys.as_ref().expect("device keys");
                let (id, k) = up.one_time_keys.iter().next().expect("one-time key");
                hs.bob_devs.lock().unwrap().push(BobDev {
                    id: device.to_owned(),
                    keys: serde_json::from_str(dk.json().get()).unwrap(),
                    otk: Some((id.to_string(), serde_json::from_str(k.json().get()).unwrap())),
                    listed,
                });
            }
        }
        bob
    }

    async fn make_alice(url: &str) -> Client {
        let client = make_client(url, None, None).await.expect("make_client");
        client.restore_session(MatrixSession {
            meta: SessionMeta { user_id: UserId::parse(ALICE).unwrap(), device_id: "ALICEDEV".into() },
            tokens: SessionTokens { access_token: "tok_alice".into(), refresh_token: None },
        }).await.expect("restore_session");
        client
    }

    async fn sync_ok(client: &Client) -> bool {
        client.sync_once(SyncSettings::default().timeout(Duration::from_millis(100))).await.is_ok()
    }

    /// Hands B every to-device message the server holds for B and reports how
    /// many room keys arrived.
    async fn deliver_to_bob(bob: &OlmMachine, device: &str, hs: &Hs, lost: usize) -> usize {
        let msgs: Vec<_> = hs.logged(|m, p| m == "PUT" && p.contains("/sendToDevice/m.room.encrypted/")).into_iter().skip(lost).collect();
        let mut events: Vec<ruma::serde::Raw<ruma::events::AnyToDeviceEvent>> = Vec::new();
        for (_, _, b) in msgs.iter() {
            let v: Value = serde_json::from_str(b).unwrap();
            if let Some(c) = v["messages"][BOB][device].as_object() {
                let ev = json!({"type": "m.room.encrypted", "sender": ALICE, "content": c});
                events.push(ruma::serde::Raw::new(&ev).unwrap().cast_unchecked());
            }
        }
        let counts = BTreeMap::new();
        let (_, keys) = bob.receive_sync_changes(
            EncryptionSyncChanges {
                to_device_events: events,
                changed_devices: &Default::default(),
                one_time_keys_counts: &counts,
                unused_fallback_keys: None,
                next_batch_token: None,
            },
            &DecryptionSettings { sender_device_trust_requirement: TrustRequirement::Untrusted },
        ).await.unwrap();
        keys.len()
    }

    async fn bob_reads(bob: &OlmMachine, hs: &Hs, body: &str) -> bool {
        let sends = hs.logged(|m, p| m == "PUT" && p.contains("/send/m.room.encrypted/"));
        for (_, p, b) in sends {
            let content: Value = serde_json::from_str(&b).unwrap();
            let txn = p.rsplit('/').next().unwrap();
            let wire = json!({"type": "m.room.encrypted", "event_id": format!("$sent_{txn}:localhost"),
                "sender": ALICE, "origin_server_ts": 1_700_000_000_000u64, "content": content});
            let raw: ruma::serde::Raw<matrix_sdk_crypto::types::events::room::encrypted::EncryptedEvent> =
                ruma::serde::Raw::new(&wire).unwrap().cast_unchecked();
            let dec = bob.decrypt_room_event(&raw, ruma::room_id!("!offkey:localhost"),
                &DecryptionSettings { sender_device_trust_requirement: TrustRequirement::Untrusted }).await;
            if let Ok(d) = dec {
                let ev: Value = serde_json::from_str(d.event.json().get()).unwrap();
                if ev["content"]["body"] == body { return true; }
            }
        }
        false
    }

    async fn wait_for(what: &str, mut cond: impl FnMut() -> bool) {
        let end = std::time::Instant::now() + Duration::from_secs(25);
        while !cond() {
            assert!(std::time::Instant::now() < end, "timed out waiting for {what}");
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }

    /// What the case does before/while the network is down.
    #[derive(Clone, Copy)]
    struct Case {
        /// A already knows B's first device when the message is queued.
        known_before: bool,
        /// B logs in a second device (the server lists it) after A learned
        /// the first; A has not asked since.
        second_device: bool,
        /// The network is down while the message is queued (false: control).
        outage: bool,
        /// A message was sent online first, so the room has an outbound
        /// session A believes it shared; every to-device message sent so far
        /// never reaches B (lost on its way: the server answered, nobody
        /// delivered it). The queued message then rides on that session.
        lost_share: bool,
        /// The queued request is a media send (upload request, then its
        /// event as a dependent request) instead of a text message.
        media: bool,
        /// After the network is back and before the sync loop's own resume
        /// (its next successful round), a different send enters through the
        /// console `send-file` path, which enables the send queue itself.
        early_enable: bool,
        /// The server came back from the outage WIPED: /keys/query answers
        /// ok with an EMPTY device map for B (a restarted server that lost
        /// its keys), and a side task lists B's device again three seconds
        /// into the resume, as a restarted server with persisted keys does.
        wiped_then_restored: bool,
    }

    /// The send goes through the app's own send path (device guard, then the
    /// persisted queue); the network is down while it is queued and comes
    /// back later; the sync loop's own "online" step is a successful sync,
    /// then `set_enabled(true)` (sync_loop.rs). Returns, for every B device,
    /// whether it can read the event and how many room keys reached it.
    async fn run_case(c: Case) -> Vec<(String, bool, usize)> {
        init_logging();
        let hs = Arc::new(Hs::default());
        let bob1 = make_bob(&hs, "BOBDEV", true).await;
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve(listener, hs.clone()));
        let alice = make_alice(&url).await;
        assert!(sync_ok(&alice).await, "first sync");
        let room = alice.get_room(ruma::room_id!("!offkey:localhost")).expect("room");
        assert!(room.encryption_state().is_encrypted());
        if c.known_before {
            alice.encryption().request_user_identity(ruma::user_id!("@bob:localhost")).await.expect("query bob");
            let n = alice.encryption().get_user_devices(ruma::user_id!("@bob:localhost")).await.unwrap().devices().count();
            assert_eq!(n, 1, "A must know B's device before going offline");
        }
        let mut lost = 0usize;
        if c.lost_share {
            let st0 = AccountState::shared();
            let r = crate::timeline::send_event_cancellable(&st0, &room, "m.room.message",
                json!({"msgtype": "m.text", "body": "sent online first"}), None, None).await;
            assert!(r.is_ok(), "the online first send: {r:?}");
            lost = hs.logged(|m, p| m == "PUT" && p.contains("/sendToDevice/m.room.encrypted/")).len();
            assert!(lost >= 1, "the first send must have shared its session with B (to-device sent)");
        }
        let mut bobs = vec![("BOBDEV".to_owned(), bob1)];
        if c.second_device {
            bobs.push(("BOBNEW".to_owned(), make_bob(&hs, "BOBNEW", true).await));
        }

        if c.outage { hs.down.store(true, Ordering::SeqCst); }
        let st = AccountState::shared();
        let st_loop = st.clone();
        let send_room = room.clone();
        let media = c.media;
        let send = tokio::spawn(async move {
            if media {
                let args = crate::media_send::MediaSendArgs {
                    fname: "queued_media.txt".into(),
                    mime: "text/plain".parse().unwrap(),
                    data: b"hello media".to_vec(),
                    config: matrix_sdk::attachment::AttachmentConfig::new(),
                    note: None,
                    send_token: None,
                };
                let r = crate::media_send::run_media_send(st, send_room, args, Duration::from_secs(20), Duration::ZERO).await;
                eprintln!("[media_send result] {}", match &r { Ok(crate::media_send::MediaSendOutcome::Queued(..)) => "Queued".to_string(), Ok(crate::media_send::MediaSendOutcome::Sent(..)) => "Sent".into(), Ok(crate::media_send::MediaSendOutcome::Failed(_, e)) => format!("Failed {e}"), Ok(_) => "other".into(), Err(e) => format!("Err {e}") });
            } else {
                let _ = crate::timeline::send_event_cancellable(&st, &send_room, "m.room.message",
                    json!({"msgtype": "m.text", "body": "queued while offline"}), None, None).await;
            }
        });
        if c.outage {
            // the guard fails against the dead network, the request is queued
            // and the queue's first send attempt dies too
            wait_for("the queue to hit the dead network", || {
                let r = hs.refused.lock().unwrap();
                r.len() >= if c.media { 2 } else if c.lost_share { 2 } else { 3 }
            }).await;
            tokio::time::sleep(Duration::from_secs(2)).await;
            hs.down.store(false, Ordering::SeqCst);
        }
        if c.early_enable {
            // The server is back, the sync loop has not had a successful round
            // yet; the key query answers slowly, as a recovering server does.
            hs.query_delay_ms.store(600, Ordering::SeqCst);
            let path = std::env::temp_dir().join(format!("early_enable_{}.txt", std::process::id()));
            std::fs::write(&path, b"second send").unwrap();
            let opts = crate::console_media::SendFileOpts { wait_secs: Some(2), ..Default::default() };
            let r = crate::console_media::console_send_file(&alice, ROOM, path.to_str().unwrap(), &opts).await;
            eprintln!("[early send-file] {}", match &r { Ok((v, c)) => format!("confirmed={c} {v}"), Err(e) => format!("Err {e}") });
            let _ = std::fs::remove_file(&path);
            hs.query_delay_ms.store(0, Ordering::SeqCst);
        }
        // The resumed server lists no device for B: every forced /keys/query
        // of the resume answers ok with an empty map, the crypto store drops
        // B's device, and the room must stay held — the queue must not send
        // the request under a session key nobody received. Three seconds in,
        // the side task lists B's device again (the restarted server reloaded
        // its persisted keys): a retry pass inside the same budget must see
        // the restored device, share the fresh session key with it, and only
        // then wake the queue.
        let sent_while_wiped = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let wipe_answered = Arc::new(std::sync::atomic::AtomicBool::new(false));
        if c.wiped_then_restored {
            let queries_before_wipe = hs.logged(|m, p| p.ends_with("/keys/query")).len();
            hs.bob_devs.lock().unwrap().iter_mut().for_each(|d| d.listed = false);
            let (hs2, wiped_sent, wipe_ok) = (hs.clone(), sent_while_wiped.clone(), wipe_answered.clone());
            let baseline = usize::from(c.lost_share);
            tokio::spawn(async move {
                tokio::time::sleep(Duration::from_secs(3)).await;
                wipe_ok.store(hs2.logged(|m, p| p.ends_with("/keys/query")).len() > queries_before_wipe, Ordering::SeqCst);
                let sends_now = hs2.logged(|m, p| m == "PUT" && p.contains("/send/m.room.encrypted/")).len();
                wiped_sent.store(sends_now > baseline, Ordering::SeqCst);
                hs2.bob_devs.lock().unwrap().iter_mut().for_each(|d| d.listed = true);
                eprintln!("[wipe] empty answer served; B's device listed again");
            });
        }
        let mut sent = false;
        // what the sync loop does on every successful round: its first one
        // after the outage is an "after outage" resume (sync_loop.rs)
        let mut was_offline = c.outage;
        for _ in 0..60 {
            if sync_ok(&alice).await {
                crate::e2ee_guard::enable_send_queue(&st_loop, &alice, std::mem::take(&mut was_offline)).await;
            }
            tokio::time::sleep(Duration::from_millis(250)).await;
            if hs.logged(|m, p| m == "PUT" && p.contains("/send/m.room.encrypted/")).len() > usize::from(c.lost_share) { sent = true; break; }
        }
        if !sent {
            for (m, p, _) in hs.log.lock().unwrap().iter() { eprintln!("[req] {m} {p}"); }
        }
        assert!(sent, "the queue never sent the event after the network came back");
        if c.wiped_then_restored {
            assert!(wipe_answered.load(Ordering::SeqCst), "the wipe case never served an empty /keys/query answer");
            assert!(!sent_while_wiped.load(Ordering::SeqCst), "the queue sent the queued request while the server listed no device for B");
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
        eprintln!("[todevice] sent in total={} lost_before_outage={lost}",
            hs.logged(|m, p| m == "PUT" && p.contains("/sendToDevice/m.room.encrypted/")).len());
        let mut out = Vec::new();
        for (id, bob) in &bobs {
            let keys = deliver_to_bob(bob, id, &hs, lost).await;
            let readable = bob_reads(bob, &hs, if c.media { "queued_media.txt" } else { "queued while offline" }).await;
            eprintln!("[case] device={id} room_keys_at_device={keys} readable={readable}");
            out.push((id.clone(), readable, keys));
        }
        send.abort();
        server.abort();
        out
    }

    fn assert_all_read(r: &[(String, bool, usize)]) {
        for (id, readable, keys) in r {
            assert!(*readable, "B's device {id} cannot read the event the queue sent after the outage (room keys that reached it: {keys})");
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn control_online_second_device_gets_the_key() {
        assert_all_read(&run_case(Case { known_before: true, second_device: true, outage: false, lost_share: false, media: false, early_enable: false, wiped_then_restored: false }).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn queued_while_offline_is_readable_when_b_device_known() {
        assert_all_read(&run_case(Case { known_before: true, second_device: false, outage: true, lost_share: false, media: false, early_enable: false, wiped_then_restored: false }).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn queued_while_offline_is_readable_when_b_device_unknown_at_queue_time() {
        assert_all_read(&run_case(Case { known_before: false, second_device: false, outage: true, lost_share: false, media: false, early_enable: false, wiped_then_restored: false }).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn queued_while_offline_reaches_a_device_b_added_meanwhile() {
        assert_all_read(&run_case(Case { known_before: true, second_device: true, outage: true, lost_share: false, media: false, early_enable: false, wiped_then_restored: false }).await);
    }

    /// The session the queued message rides on was shared before the outage
    /// but its key never reached B: the resume must make the room key reach B
    /// again (a fresh outbound session shared to the current devices).
    #[tokio::test(flavor = "multi_thread")]
    async fn queued_while_offline_is_readable_when_the_earlier_share_never_reached_b() {
        assert_all_read(&run_case(Case { known_before: true, second_device: false, outage: true, lost_share: true, media: false, early_enable: false, wiped_then_restored: false }).await);
    }

    /// The class: a media send (upload request, then its event) queued during
    /// the outage must reach B readable after the resume, like the text sends.
    #[tokio::test(flavor = "multi_thread")]
    async fn media_queued_while_offline_is_readable_when_b_device_known() {
        assert_all_read(&run_case(Case { known_before: true, second_device: false, outage: true, lost_share: false, media: true, early_enable: false, wiped_then_restored: false }).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn media_queued_while_offline_reaches_a_device_b_added_meanwhile() {
        assert_all_read(&run_case(Case { known_before: true, second_device: true, outage: true, lost_share: false, media: true, early_enable: false, wiped_then_restored: false }).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn media_queued_while_offline_is_readable_when_the_earlier_share_never_reached_b() {
        assert_all_read(&run_case(Case { known_before: true, second_device: false, outage: true, lost_share: true, media: true, early_enable: false, wiped_then_restored: false }).await);
    }

    /// A queued media request waits in a disabled room queue. Another send
    /// (console `send-file`) enables the whole send queue by itself before the
    /// sync loop's resume ran: that wake-up must not let the queued request be
    /// encrypted on the session whose key never reached B's new device.
    #[tokio::test(flavor = "multi_thread")]
    async fn media_queued_while_offline_is_readable_when_another_send_enables_the_queue_first() {
        assert_all_read(&run_case(Case { known_before: true, second_device: true, outage: true, lost_share: false, media: true, early_enable: true, wiped_then_restored: false }).await);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn text_queued_while_offline_is_readable_when_another_send_enables_the_queue_first() {
        assert_all_read(&run_case(Case { known_before: true, second_device: true, outage: true, lost_share: false, media: false, early_enable: true, wiped_then_restored: false }).await);
    }

    /// The class of the wiped test homeserver: the resume's forced /keys/query
    /// answers ok with an EMPTY device map for B (the restarted server lost its
    /// keys), so the crypto store drops B's known device and the room stays
    /// held. When the server gets its keys back and lists the device again
    /// (persisted state reloaded), a retry pass inside the same resume budget
    /// must share the fresh session key with the restored device — and the
    /// queue must never have sent while the answer listed no device.
    #[tokio::test(flavor = "multi_thread")]
    async fn text_queued_while_offline_is_readable_when_the_wiped_server_restores_b() {
        assert_all_read(&run_case(Case { known_before: true, second_device: false, outage: true, lost_share: false, media: false, early_enable: false, wiped_then_restored: true }).await);
    }

    /// Same class, media send: the upload request queued during the outage and
    /// its dependent event must not go out while B has no listed device, and B
    /// must read the event once the server lists B's device again.
    #[tokio::test(flavor = "multi_thread")]
    async fn media_queued_while_offline_is_readable_when_the_wiped_server_restores_b() {
        assert_all_read(&run_case(Case { known_before: true, second_device: false, outage: true, lost_share: false, media: true, early_enable: false, wiped_then_restored: true }).await);
    }

    /// One app send (the same call `barechat_send_message` makes) of one
    /// event: the server answers the PUT slowly, past the send's own 20 s
    /// wait, while the sync loop's per-round resume runs (device refresh, key
    /// discard, enable) the whole time. The server must receive exactly ONE
    /// transaction id of the event, however often the queue is woken.
    #[tokio::test(flavor = "multi_thread")]
    async fn one_send_with_slow_server_and_queue_wakes_reaches_the_server_under_one_txn() {
        init_logging();
        let hs = Arc::new(Hs::default());
        let _bob = make_bob(&hs, "BOBDEV", true).await;
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve(listener, hs.clone()));
        let alice = make_alice(&url).await;
        assert!(sync_ok(&alice).await, "first sync");
        let room = alice.get_room(ruma::room_id!("!offkey:localhost")).expect("room");
        alice.encryption().request_user_identity(ruma::user_id!("@bob:localhost")).await.expect("query bob");
        hs.send_delay_ms.store(21_000, Ordering::SeqCst);
        let st = AccountState::shared();
        let db = std::env::temp_dir().join(format!("one_txn_{}.db", std::process::id()));
        let db_s = db.to_str().unwrap().to_owned();
        let (st2, room2, db2) = (st.clone(), room.clone(), db_s.clone());
        let send = tokio::spawn(async move {
            crate::timeline::send_event_with_outbox_cancellable(&st2, Some(&db2), None, &room2, "m.room.message",
                json!({"msgtype": "m.file", "body": "big.bin"}), None).await
        });
        let mut was_offline = true;
        for _ in 0..120 {
            if sync_ok(&alice).await {
                crate::e2ee_guard::enable_send_queue(&st, &alice, std::mem::take(&mut was_offline)).await;
            }
            tokio::time::sleep(Duration::from_millis(250)).await;
            if send.is_finished() { break; }
        }
        let r = send.await.expect("join");
        eprintln!("[send result] {r:?}");
        // The slow PUT is still in flight; whatever the queue sends after it
        // (a second request of the same message) arrives within this window.
        hs.send_delay_ms.store(0, Ordering::SeqCst);
        tokio::time::sleep(Duration::from_secs(15)).await;
        let sends = hs.logged(|m, p| m == "PUT" && p.contains("/send/m.room.encrypted/"));
        let txns: std::collections::BTreeSet<String> = sends.iter().map(|(_, p, _)| p.rsplit('/').next().unwrap().to_owned()).collect();
        let _ = std::fs::remove_file(&db);
        server.abort();
        eprintln!("[server saw] {} PUT /send request(s): {txns:?}", sends.len());
        assert_eq!(txns.len(), 1, "one send must reach the server under one transaction id, got {txns:?}");
        assert_eq!(sends.len(), 1, "one send must reach the server as one request, got {}", sends.len());
    }
}
