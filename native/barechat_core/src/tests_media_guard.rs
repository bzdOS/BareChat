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

    /// What the mock homeserver was asked, and what it is told to refuse.
    #[derive(Default)]
    struct Ctl {
        /// Every PUT .../send/... path.
        puts: std::sync::Mutex<Vec<String>>,
        /// While set, media uploads are refused (400).
        fail_upload: std::sync::atomic::AtomicBool,
        /// While set, asking for the room's encryption state is refused.
        fail_state: std::sync::atomic::AtomicBool,
    }

    async fn conn(mut socket: tokio::net::TcpStream, first_sync: String, uploads: Arc<std::sync::atomic::AtomicUsize>, synced: Arc<std::sync::atomic::AtomicBool>, ctl: Arc<Ctl>) {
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
            } else if path.contains("/media/") && path.contains("upload") && ctl.fail_upload.load(std::sync::atomic::Ordering::SeqCst) {
                let b = "{\"errcode\":\"M_FORBIDDEN\",\"error\":\"no\"}";
                format!("HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{b}", b.len())
            } else if head.starts_with("PUT") && path.contains("/send/") {
                ctl.puts.lock().unwrap().push(path.clone());
                respond("{\"event_id\":\"$sent1:localhost\"}")
            } else if path.contains("/media/") && path.contains("upload") {
                uploads.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                respond("{\"content_uri\":\"mxc://localhost/abc\"}")
            } else if path.contains("/sync") {
                if synced.load(std::sync::atomic::Ordering::SeqCst) { respond("{\"next_batch\":\"s2\",\"rooms\":{\"join\":{}}}") }
                else { synced.store(true, std::sync::atomic::Ordering::SeqCst); respond(&first_sync) }
            } else if path.contains("m.room.encryption") && ctl.fail_state.load(std::sync::atomic::Ordering::SeqCst) {
                let b = "{\"errcode\":\"M_FORBIDDEN\",\"error\":\"no\"}";
                format!("HTTP/1.1 403 Forbidden\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{b}", b.len())
            } else if path.contains("m.room.encryption") && head.starts_with("GET") {
                // The room's encryption state, as the SDK asks for it when it is not known to be on.
                let b = "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"none\"}";
                format!("HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{b}", b.len())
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
        ctl: Arc<Ctl>,
        server: tokio::task::JoinHandle<()>,
        dir: std::path::PathBuf,
        _client: matrix_sdk::Client,
    }
    impl Drop for Fixture {
        fn drop(&mut self) { self.server.abort(); let _ = std::fs::remove_dir_all(&self.dir); }
    }

    async fn fixture(label: &str, with_bob: bool, encrypted: bool) -> Fixture {
        fixture_in(label, with_bob, encrypted, false).await
    }

    /// `left`: the room is one the account has left (not joined), so the send queue refuses it.
    async fn fixture_in(label: &str, with_bob: bool, encrypted: bool, left: bool) -> Fixture {
        let alice = format!("@mg_alice_{label}:localhost");
        let bob = format!("@mg_bob_{label}:localhost");
        let room_id = format!("!mg_{label}:localhost");
        let mut body = sync_body(&room_id, &alice, with_bob.then_some(bob.as_str()), encrypted);
        if left {
            let mut v: serde_json::Value = serde_json::from_str(&body).unwrap();
            let joined = v["rooms"]["join"].take();
            v["rooms"] = serde_json::json!({"leave": joined});
            body = v.to_string();
        }
        let ctl = Arc::new(Ctl::default());
        let uploads = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let url = format!("http://{}", listener.local_addr().unwrap());
        let up = uploads.clone();
        let synced = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let ctl2 = ctl.clone();
        let server = tokio::spawn(async move {
            loop {
                let (socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
                tokio::spawn(conn(socket, body.clone(), up.clone(), synced.clone(), ctl2.clone()));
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
        Fixture { room, uploads, ctl, server, dir, _client: client }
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

    /// A room whose encryption state cannot be learned takes no upload.
    #[tokio::test]
    async fn unknown_encryption_state_uploads_nothing() {
        let f = fixture("state", true, false).await;
        f.ctl.fail_state.store(true, std::sync::atomic::Ordering::SeqCst);
        let err = crate::media::upload_bytes_for_room(
            &f._client, &f.room, b"hello".to_vec(), "text/plain".into(), "a.txt".into(),
        )
        .await
        .expect_err("no answer about encryption is not a plain room");
        assert!(err.contains("encryption state"), "{err}");
        assert_eq!(f.uploads.load(std::sync::atomic::Ordering::SeqCst), 0);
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
                MediaSendOutcome::Sent(..) => "Sent", MediaSendOutcome::Queued(..) => "Queued", MediaSendOutcome::Failed(..) => "Failed", MediaSendOutcome::Cancelled => "Cancelled" }),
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
    fn hold_for(f: &Fixture, mime: &str, info: &str) -> crate::media_send::MediaHold {
        let db = f.dir.to_string_lossy().to_string();
        crate::outbox::outbox_open(&db).expect("outbox");
        crate::media_send::MediaHold::first(Some(&db), None, crate::outbox::HeldMediaSource {
            room_id: f.room.room_id().to_string(), fname: "a.bin".into(), mime: mime.into(), caption: String::new(),
            reply_event_id: String::new(), info_json: info.into(), thumb_mime: String::new(),
            data: b"hello".to_vec(), thumb: None,
        }).expect("store dir")
    }

    fn note_args(mime: &str) -> MediaSendArgs {
        MediaSendArgs {
            fname: "a.bin".into(), mime: mime.parse().unwrap(), data: b"hello".to_vec(),
            config: matrix_sdk::attachment::AttachmentConfig::new(),
            note: Some(crate::media_send::VideoNoteSpec { dims: None, duration_ms: None, caption: String::new(), reply_event_id: String::new(), thumb: None }),
            send_token: None,
        }
    }

    async fn pending(f: &Fixture) -> Vec<serde_json::Value> {
        let db = f.dir.to_string_lossy().to_string();
        crate::timeline::pending_sends_json_with_outbox(&f.room.client(), &f.room, Some(&db), None).await.expect("list")
    }

    fn held_txn(o: MediaSendOutcome) -> (String, String) {
        match o {
            MediaSendOutcome::Failed(t, e) => (t, e),
            _ => panic!("expected Failed(txn, reason) for a send that fails before the queue"),
        }
    }

    /// Checks the held send is listed as media, wedged, retryable, before the queue,
    /// with nothing uploaded, queued or sent.
    async fn assert_held(f: &Fixture, txn: &str) {
        let db = f.dir.to_string_lossy().to_string();
        let l = pending(f).await;
        let e = l.iter().find(|e| e["transaction_id"] == txn).unwrap_or_else(|| panic!("listed: {l:?}"));
        assert_eq!(e["kind"], "media", "{e}");
        assert_eq!(e["wedged"], true, "{e}");
        assert_eq!(e["can_retry"], true, "{e}");
        assert_eq!(e["wedge_reason"], "failed_before_queue", "{e}");
        assert!(crate::outbox::held_media_file_exists(&db, txn), "the core holds the bytes");
        assert_eq!(f.uploads.load(std::sync::atomic::Ordering::SeqCst), 0, "nothing uploaded");
        assert!(f.ctl.puts.lock().unwrap().is_empty(), "nothing sent");
        assert_eq!(queued_count(&f.room).await, 0, "nothing queued");
    }

    /// Discard: abort removes the row AND the byte file, and the entry is gone from the list.
    async fn assert_abort_removes(f: &Fixture, txn: &str) {
        let db = f.dir.to_string_lossy().to_string();
        let rid = RoomId::parse(f.room.room_id().as_str()).unwrap();
        crate::outbox::abort_pending_send_and_forget(&f.room.client(), Some(&db), &rid, txn).await.expect("abort");
        assert!(!crate::outbox::held_media_file_exists(&db, txn), "bytes file deleted");
        assert!(!crate::outbox::outbox_failed_txns(&db).unwrap().iter().any(|t| t == txn), "row deleted");
        assert!(pending(f).await.iter().all(|e| e["transaction_id"] != txn), "gone from the list");
    }

    /// M1 (pre_send_guard): zero recipient devices. The send is held, Retry is
    /// blocked while the guard still fails (row and bytes stay), Discard drops both.
    #[tokio::test]
    async fn held_zero_recipient_media_is_listed_blocked_on_retry_and_discarded() {
        let st = AccountState::shared();
        let f = fixture("hold_zero", true, true).await;
        let hold = hold_for(&f, "text/plain", "{}");
        let out = crate::media_send::run_media_send_held(&st, f.room.clone(), args(), Duration::from_secs(20), Duration::ZERO, Some(&hold)).await.expect("outcome");
        let (txn, e) = held_txn(out);
        assert!(e.contains("zero_recipient_devices"), "{e}");
        assert_held(&f, &txn).await;
        let db = f.dir.to_string_lossy().to_string();
        let (res, why) = crate::outbox::retry_failed_outbox_send(&st, &db, None, &f.room.client(), f.room.room_id().as_str(), &txn).await.expect("retry");
        assert_eq!(res, "blocked", "{why:?}");
        assert!(why.unwrap().contains("zero_recipient_devices"));
        assert_held(&f, &txn).await;
        assert_abort_removes(&f, &txn).await;
    }

    /// M3 (video-note upload refused): held; Retry blocked while the upload is
    /// still refused; once it is accepted Retry uploads once and queues once
    /// under the same txn, and the byte file and the row are gone.
    #[tokio::test]
    async fn held_video_note_upload_failure_is_retried_once_with_same_txn() {
        let st = AccountState::shared();
        let f = fixture("hold_upload", true, false).await;
        f.ctl.fail_upload.store(true, std::sync::atomic::Ordering::SeqCst);
        let hold = hold_for(&f, "video/mp4", "{\"video_note\":true}");
        let out = crate::media_send::run_media_send_held(&st, f.room.clone(), note_args("video/mp4"), Duration::from_secs(20), Duration::ZERO, Some(&hold)).await.expect("outcome");
        let (txn, first_err) = held_txn(out);
        assert!(first_err.contains("M_FORBIDDEN"), "{first_err}");
        assert_held(&f, &txn).await;
        let db = f.dir.to_string_lossy().to_string();
        let rid = f.room.room_id().to_string();
        let (res, why) = crate::outbox::retry_failed_outbox_send(&st, &db, None, &f.room.client(), &rid, &txn).await.expect("retry");
        assert_eq!(res, "blocked", "upload still refused");
        assert!(why.is_some_and(|w| w.contains("M_FORBIDDEN")), "blocked by the upload, not by anything else");
        assert_held(&f, &txn).await;
        f.ctl.fail_upload.store(false, std::sync::atomic::Ordering::SeqCst);
        let (res, why) = crate::outbox::retry_failed_outbox_send(&st, &db, None, &f.room.client(), &rid, &txn).await.expect("retry");
        assert_eq!(res, "retried", "{why:?}");
        tokio::time::sleep(Duration::from_millis(1500)).await;
        let puts = f.ctl.puts.lock().unwrap().clone();
        assert_eq!(puts.len(), 1, "exactly one PUT: {puts:?}");
        assert!(puts[0].contains(&txn), "same txn on the wire: {} vs {txn}", puts[0]);
        assert_eq!(f.uploads.load(std::sync::atomic::Ordering::SeqCst), 1, "exactly one upload");
        assert!(!crate::outbox::held_media_file_exists(&db, &txn), "bytes file deleted");
        assert!(crate::outbox::outbox_failed_txns(&db).unwrap().is_empty(), "row deleted");
    }

    /// M3 for an upload that is refused and then discarded: nothing is left.
    #[tokio::test]
    async fn held_video_note_upload_failure_is_discardable() {
        let st = AccountState::shared();
        let f = fixture("hold_upload_abort", true, false).await;
        f.ctl.fail_upload.store(true, std::sync::atomic::Ordering::SeqCst);
        let hold = hold_for(&f, "video/mp4", "{\"video_note\":true}");
        let out = crate::media_send::run_media_send_held(&st, f.room.clone(), note_args("video/mp4"), Duration::from_secs(20), Duration::ZERO, Some(&hold)).await.expect("outcome");
        let (txn, _) = held_txn(out);
        assert_held(&f, &txn).await;
        assert_abort_removes(&f, &txn).await;
    }

    /// M4 (send_attachment / send_raw store or state error: the room is not
    /// joined): both the attachment and the video-note path hold the send.
    #[tokio::test]
    async fn held_queue_refusal_is_held_for_attachment_and_video_note() {
        let st = AccountState::shared();
        let f = fixture_in("hold_left", true, false, true).await;
        let hold = hold_for(&f, "text/plain", "{}");
        let out = crate::media_send::run_media_send_held(&st, f.room.clone(), args(), Duration::from_secs(5), Duration::ZERO, Some(&hold)).await.expect("outcome");
        let (txn, e) = held_txn(out);
        assert!(!e.contains("zero_recipient"), "{e}");
        assert_held(&f, &txn).await;
        let hold = hold_for(&f, "video/mp4", "{\"video_note\":true}");
        let out = crate::media_send::run_media_send_held(&st, f.room.clone(), note_args("video/mp4"), Duration::from_secs(5), Duration::ZERO, Some(&hold)).await.expect("outcome");
        let (txn2, _) = held_txn(out);
        assert_ne!(txn, txn2);
        assert_held_second(&f, &txn2).await;
        assert_abort_removes(&f, &txn).await;
        assert_abort_removes(&f, &txn2).await;
    }

    /// Like [assert_held] without the single-row check (a second held send is around).
    async fn assert_held_second(f: &Fixture, txn: &str) {
        let db = f.dir.to_string_lossy().to_string();
        assert!(pending(f).await.iter().any(|e| e["transaction_id"] == txn && e["kind"] == "media" && e["can_retry"] == true));
        assert!(crate::outbox::held_media_file_exists(&db, txn));
    }

    /// M8 (unusable arguments, e.g. an invalid mime type): held too; Retry is
    /// blocked with the reason, Discard clears it. Uses the same function the
    /// FFI entry points call when `prepare_media_send` fails.
    #[tokio::test]
    async fn held_invalid_arguments_are_listed_and_discardable() {
        let st = AccountState::shared();
        let f = fixture("hold_args", true, false).await;
        let hold = hold_for(&f, "not a mime", "{}");
        let err = match crate::media_send::prepare_media_send("a.bin".into(), "not a mime".into(), String::new(), String::new(), "{}".into(), String::new(), b"hello".to_vec(), None) {
            Err(e) => e, Ok(_) => panic!("must be refused"),
        };
        let (txn, e) = held_txn(crate::media_send::hold_media_failure(Some(&hold), err).expect("held"));
        assert_eq!(e, "invalid mime type");
        assert_held(&f, &txn).await;
        let db = f.dir.to_string_lossy().to_string();
        let (res, why) = crate::outbox::retry_failed_outbox_send(&st, &db, None, &f.room.client(), f.room.room_id().as_str(), &txn).await.expect("retry");
        assert_eq!(res, "blocked");
        assert_eq!(why.as_deref(), Some("invalid mime type"));
        assert_abort_removes(&f, &txn).await;
    }

    /// Without a store directory nothing can be kept: the error comes back as it did before.
    #[tokio::test]
    async fn without_a_store_the_failure_is_an_error() {
        let st = AccountState::shared();
        let f = fixture("hold_none", true, true).await;
        let r = crate::media_send::run_media_send_held(&st, f.room.clone(), args(), Duration::from_secs(20), Duration::ZERO, None).await;
        assert!(matches!(r, Err(e) if e.contains("zero_recipient_devices")));
    }

    /// With a store key the held bytes and the parameters are not plaintext on disk,
    /// and Retry still reads them back (decrypts) to the same bytes.
    #[tokio::test]
    async fn held_media_is_encrypted_at_rest_with_a_store_key() {
        let f = fixture("hold_key", true, false).await;
        let db = f.dir.to_string_lossy().to_string();
        crate::outbox::outbox_open(&db).unwrap();
        let key = [7u8; 32];
        let src = crate::outbox::HeldMediaSource {
            room_id: f.room.room_id().to_string(), fname: "secret-name.bin".into(), mime: "image/png".into(),
            caption: "secret caption".into(), reply_event_id: String::new(), info_json: "{\"width\":3}".into(),
            thumb_mime: "image/jpeg".into(), data: b"PLAINTEXT-BYTES".to_vec(), thumb: Some(b"THUMB-BYTES".to_vec()),
        };
        let txn = crate::outbox::held_media_store(&db, Some(&key), &src).expect("store");
        let on_disk = std::fs::read(std::path::Path::new(&db).join("held_media").join(format!("{txn}.bin"))).unwrap();
        assert!(!on_disk.windows(15).any(|w| w == b"PLAINTEXT-BYTES"), "bytes are encrypted at rest");
        let row_raw = std::fs::read(std::path::Path::new(&db).join("outbox.sqlite3")).unwrap();
        assert!(!row_raw.windows(14).any(|w| w == b"secret caption"), "row body is encrypted at rest");
        let back = crate::outbox::held_media_load(&db, Some(&key), f.room.room_id().as_str(), &txn).expect("readable").expect("load with the key");
        assert_eq!(back.data, b"PLAINTEXT-BYTES");
        assert_eq!(back.thumb.as_deref(), Some(&b"THUMB-BYTES"[..]));
        assert_eq!(back.caption, "secret caption");
        assert_eq!(back.mime, "image/png");
        assert!(!matches!(crate::outbox::held_media_load(&db, Some(&[8u8; 32]), f.room.room_id().as_str(), &txn), Ok(Some(_))), "wrong key opens nothing");
    }

    /// The video note's raw enqueue must store the request under the transaction
    /// id its caller is going to wait for: the wait matches queue updates by that
    /// id, so an enqueue under any other id (the unnamed `send_raw` a vendor bump
    /// without `send_raw_with_txn` compiles to) answers Queued while the server
    /// already took the event. One PUT, under the caller's id, and Sent.
    #[tokio::test]
    async fn video_note_enqueue_puts_the_callers_transaction_id_on_the_wire() {
        let st = AccountState::shared();
        let f = fixture("note_txn", true, false).await;
        let db = f.dir.to_string_lossy().to_string();
        crate::outbox::outbox_open(&db).expect("outbox");
        let hold = crate::media_send::MediaHold::existing(&db, None, "$known_note_txn:localhost");
        let out = crate::media_send::run_media_send_held(&st, f.room.clone(), note_args("video/mp4"),
            Duration::from_secs(5), Duration::ZERO, Some(&hold)).await.expect("outcome");
        match out {
            MediaSendOutcome::Sent(..) => {}
            MediaSendOutcome::Queued(t, _, _) => panic!("queued as {t}: the wait watched an id no request was stored under"),
            MediaSendOutcome::Failed(t, e) => panic!("failed as {t}: {e}"),
            MediaSendOutcome::Cancelled => panic!("cancelled"),
        }
        let puts = f.ctl.puts.lock().unwrap().clone();
        assert_eq!(puts.len(), 1, "exactly one PUT: {puts:?}");
        assert!(puts[0].contains("$known_note_txn:localhost"),
            "the caller's id is the one on the wire: {} vs $known_note_txn:localhost", puts[0]);
    }
}

#[cfg(test)]
mod console_send_budget {
    use std::time::Duration;

    /// The console media budget is the load-absorbing seam: confirmation landing
    /// past the 20s outbox default reported confirmed sends as queued twice on the
    /// same code, and an explicit --wait must still win.
    #[test]
    fn defaults_absorb_load_and_explicit_wait_wins() {
        assert_eq!(crate::console_media::send_wait_budget(Some(5)), Duration::from_secs(5));
        assert!(crate::console_media::send_wait_budget(None) >= Duration::from_secs(60));
    }
}
