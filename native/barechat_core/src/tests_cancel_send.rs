// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// REQ-MEDIA-074: cancelling an own attachment that is still uploading or
// queued. Observed on a REAL homeserver (a private throwaway one, named by
// BARECHAT_TEST_HS; never the stand), through the same FFI entry points the
// app calls, with the network cut by a local TCP proxy so the sends stay
// queued. "Nothing reached the room" is read from the server's own message
// list, never from local state.
//
// Run (needs a throwaway matrix-hs, see tool/linux/tesths/start.sh):
//   BARECHAT_TEST_HS=http://127.0.0.1:<port> cargo test --lib \
//     cancel_send_tests -- --ignored --nocapture --test-threads=1
#[cfg(test)]
mod cancel_send_tests {
    use super::*;
    use crate::media_send::MEDIA_TEST_OVERRIDE;
    use serde_json::Value;
    use std::ffi::{CStr, CString};
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::atomic::AtomicBool as StallFlag;
    use std::sync::Arc;
    use std::time::{Duration as StdDuration, SystemTime, UNIX_EPOCH};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::{TcpListener, TcpStream};

    fn suffix() -> u128 { SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos() }

    /// Refuses the stand and the shared dev server: this test registers
    /// accounts and cuts connections, so it may only talk to a throwaway one.
    fn throwaway_hs() -> String {
        let hs = test_homeserver();
        assert!(
            std::env::var("BARECHAT_TEST_HS").is_ok()
                && !hs.contains(":8449") && !hs.contains(":18449"),
            "cancel_send_tests needs BARECHAT_TEST_HS pointing at a throwaway homeserver, got {hs}"
        );
        hs
    }

    /// Local proxy in front of the throwaway server; `set_up(false)` makes the
    /// network unreachable (connections dropped, open ones severed).
    struct Proxy {
        port: u16,
        up: Arc<AtomicBool>,
        stall: Arc<StallFlag>,
        live: Arc<std::sync::Mutex<Vec<tokio::task::JoinHandle<()>>>>,
        accept: tokio::task::JoinHandle<()>,
    }

    impl Proxy {
        async fn start(real: String) -> Self {
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = listener.local_addr().unwrap().port();
            let up = Arc::new(AtomicBool::new(true));
            let live: Arc<std::sync::Mutex<Vec<tokio::task::JoinHandle<()>>>> = Arc::new(std::sync::Mutex::new(Vec::new()));
            let stall = Arc::new(StallFlag::new(false));
            let (up2, live2, stall2) = (up.clone(), live.clone(), stall.clone());
            let accept = tokio::spawn(async move {
                loop {
                    let Ok((mut inbound, _)) = listener.accept().await else { break };
                    if !up2.load(Ordering::SeqCst) { continue; }
                    if stall2.load(Ordering::SeqCst) {
                        // Hold the connection open and forward nothing: a request
                        // in flight neither succeeds nor fails.
                        let task = tokio::spawn(async move {
                            let _keep = inbound;
                            tokio::time::sleep(StdDuration::from_secs(3600)).await;
                        });
                        live2.lock().unwrap().push(task);
                        continue;
                    }
                    let real = real.clone();
                    let task = tokio::spawn(async move {
                        let Some(addr) = real.strip_prefix("http://") else { return };
                        let Ok(mut outbound) = TcpStream::connect(addr).await else { return };
                        let (mut ri, mut wi) = inbound.split();
                        let (mut ro, mut wo) = outbound.split();
                        let c2s = async {
                            let mut b = [0u8; 16384];
                            loop {
                                let n = match ri.read(&mut b).await { Ok(0) | Err(_) => break, Ok(n) => n };
                                if wo.write_all(&b[..n]).await.is_err() { break; }
                            }
                        };
                        let s2c = async {
                            let mut b = [0u8; 16384];
                            loop {
                                let n = match ro.read(&mut b).await { Ok(0) | Err(_) => break, Ok(n) => n };
                                if wi.write_all(&b[..n]).await.is_err() { break; }
                            }
                        };
                        tokio::join!(c2s, s2c);
                    });
                    live2.lock().unwrap().push(task);
                }
            });
            Self { port, up, stall, live, accept }
        }
        fn url(&self) -> String { format!("http://127.0.0.1:{}", self.port) }
        /// New connections are held open without an answer (until `set_up`).
        /// Connections already open are severed first: an HTTP client keeps
        /// a connection alive and would send the next request over it,
        /// past the stall. Severed, it has to reconnect into the stall.
        fn set_stall(&self) {
            self.stall.store(true, Ordering::SeqCst);
            for t in self.live.lock().unwrap().drain(..) { t.abort(); }
        }
        fn set_up(&self, up: bool) {
            self.stall.store(false, Ordering::SeqCst);
            self.up.store(up, Ordering::SeqCst);
            if !up { for t in self.live.lock().unwrap().drain(..) { t.abort(); } }
        }
    }

    impl Drop for Proxy {
        fn drop(&mut self) {
            self.accept.abort();
            for t in self.live.lock().unwrap().drain(..) { t.abort(); }
        }
    }

    async fn pump_sync(client: &Client, rounds: usize) {
        let mut token: Option<String> = None;
        for _ in 0..rounds {
            let s = match &token {
                Some(t) => SyncSettings::default().token(t.clone()).timeout(StdDuration::from_secs(2)),
                None => SyncSettings::default().timeout(StdDuration::from_secs(2)),
            };
            if let Ok(r) = client.sync_once(s).await { token = Some(r.next_batch); }
        }
    }

    /// Bodies of the m.room.message events the SERVER holds for the room.
    async fn server_bodies(client: &Client, room_id: &ruma::RoomId) -> Vec<String> {
        let Some(room) = client.get_room(room_id) else { return vec![] };
        let mut opts = MessagesOptions::backward();
        opts.limit = ruma::UInt::new(50).unwrap();
        let Ok(msgs) = room.messages(opts).await else { return vec![] };
        msgs.chunk.iter().filter_map(|ev| {
            let v: Value = serde_json::to_value(ev.raw().json()).ok()?;
            if v.get("type")?.as_str()? != "m.room.message" { return None; }
            Some(v.pointer("/content/body")?.as_str()?.to_owned())
        }).collect()
    }

    async fn init_handle(store: &str) -> usize {
        let store = store.to_owned();
        let h = tokio::task::spawn_blocking(move || {
            let db = CString::new(store).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "barechat_init must restore the saved session");
        h
    }

    async fn destroy_handle(h: usize) {
        tokio::task::spawn_blocking(move || { barechat_destroy(h as *mut BareChatClient); }).await.unwrap();
    }

    fn start_media(h: usize, room: &str, op: &str, name: &str, token: &str) -> i32 {
        let room = CString::new(room).unwrap();
        let op = CString::new(op).unwrap();
        let name = CString::new(name).unwrap();
        let mime = CString::new("application/octet-stream").unwrap();
        let empty = CString::new("").unwrap();
        let info = CString::new(serde_json::json!({"send_token": token}).to_string()).unwrap();
        let data = b"cancel-send-test-bytes";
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

    /// Polls the job until it has a result or error (bounded).
    async fn job_result(h: usize, op: &str, secs: u64) -> Value {
        let end = std::time::Instant::now() + StdDuration::from_secs(secs);
        loop {
            let v = tokio::task::spawn_blocking({ let op = op.to_owned(); move || poll(h, &op) }).await.unwrap();
            if v.as_object().map(|o| !o.is_empty()).unwrap_or(false) { return v; }
            assert!(std::time::Instant::now() < end, "job {op} gave no result in {secs}s");
            tokio::time::sleep(StdDuration::from_millis(100)).await;
        }
    }

    async fn cancel(h: usize, room: &str, id: &str) -> Value {
        let (room, id) = (room.to_owned(), id.to_owned());
        tokio::task::spawn_blocking(move || {
            let r = CString::new(room).unwrap();
            let i = CString::new(id).unwrap();
            let p = barechat_cancel_send(h as *mut BareChatClient, r.as_ptr(), i.as_ptr());
            let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
            barechat_free_string(p);
            serde_json::from_str::<Value>(&s).unwrap()
        }).await.unwrap()
    }

    async fn send_text(h: usize, room: &str, body: &str) -> String {
        let (room, body) = (room.to_owned(), body.to_owned());
        tokio::task::spawn_blocking(move || {
            let r = CString::new(room).unwrap();
            let j = CString::new(serde_json::json!({"msgtype": "m.text", "body": body}).to_string()).unwrap();
            let p = barechat_send_message(h as *mut BareChatClient, r.as_ptr(), j.as_ptr());
            let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
            barechat_free_string(p);
            s
        }).await.unwrap()
    }

    fn start_text_token(h: usize, room: &str, op: &str, body: &str, token: &str) -> i32 {
        let room = CString::new(room).unwrap();
        let op = CString::new(op).unwrap();
        let tok = CString::new(token).unwrap();
        let j = CString::new(serde_json::json!({"msgtype": "m.text", "body": body}).to_string()).unwrap();
        barechat_send_message_token_start(h as *mut BareChatClient, room.as_ptr(), j.as_ptr(), op.as_ptr(), tok.as_ptr())
    }

    /// REQ-MEDIA-075: a content send started with a send token (what a voice
    /// message uses) is cancelled by that token while the server hangs: the job
    /// resolves to cancelled and the server timeline never holds it, also after
    /// the network returns. A second send in the room is untouched, and once a
    /// token send is confirmed, cancelling it answers cancelled:false.
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a throwaway homeserver in BARECHAT_TEST_HS; slow"]
    async fn cancelled_token_content_send_never_reaches_the_room() {
        init_logging();
        let hs = throwaway_hs();
        let n = suffix();
        let store = std::env::temp_dir().join(format!("bc_cancel_tok_{n}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let proxy = Proxy::start(hs).await;
        let client = make_client(&proxy.url(), Some(&store), None).await.expect("make_client");
        let mut reg = register_api::v3::Request::new();
        reg.username = Some(format!("bc_ctok_{n}"));
        reg.password = Some("cancel-send-pw-1!".to_owned());
        register_with_uia_loop(&client, reg).await.expect("register");
        let session = client.matrix_auth().session().expect("session");
        save_session(&store, &proxy.url(), &session, None);
        let mut rr = create_room::v3::Request::new();
        rr.name = Some(format!("bc-ctok-{n}"));
        let room_id = client.create_room(rr).await.expect("create_room").room_id().to_owned();
        pump_sync(&client, 2).await;
        drop(client);
        let room = room_id.to_string();
        let h = init_handle(&store).await;
        let body_a = format!("cancelTokA-{n}");
        let body_k = format!("keepTokK-{n}");

        // A: the server stops answering; the send is in flight when cancelled.
        proxy.set_stall();
        tokio::time::sleep(StdDuration::from_millis(300)).await;
        assert_eq!(start_text_token(h, &room, &format!("send_tok:a{n}"), &body_a, "tok-ta"), 0);
        tokio::time::sleep(StdDuration::from_secs(2)).await;
        let pending = poll(h, &format!("send_tok:a{n}"));
        assert!(pending.as_object().map(|o| o.is_empty()).unwrap_or(false), "job A must still be waiting: {pending}");
        let ca = tokio::time::timeout(StdDuration::from_secs(60), cancel(h, &room, "tok-ta")).await
            .expect("barechat_cancel_send must not block while the server hangs");
        assert_eq!(ca["cancelled"], true, "cancel A: {ca}");
        let reason = ca["reason"].as_str().unwrap_or("");
        assert!(reason == "before_queue" || reason == "aborted", "reason: {ca}");

        // The server answers again: A's job ends as cancelled, K (no token cancel) is sent.
        proxy.set_up(true);
        let client = unsafe { &*(h as *mut BareChatClient) }.client.clone().expect("client");
        client.send_queue().set_enabled(true).await;
        let ra = job_result(h, &format!("send_tok:a{n}"), 120).await;
        assert_eq!(ra["cancelled"], true, "the cancelled job must report cancelled: {ra}");
        assert_eq!(start_text_token(h, &room, &format!("send_tok:k{n}"), &body_k, "tok-tk"), 0);
        let rk = job_result(h, &format!("send_tok:k{n}"), 60).await;
        assert!(rk["event_id"].is_string() || rk["queued"] == true, "K must be sent or queued: {rk}");
        // The stall may have wedged the room queue: keep it enabled until K is on the server.
        let mut bodies = vec![];
        for _ in 0..60 {
            client.send_queue().set_enabled(true).await;
            pump_sync(&client, 1).await;
            bodies = server_bodies(&client, &room_id).await;
            if bodies.contains(&body_k) { break; }
            tokio::time::sleep(StdDuration::from_secs(1)).await;
        }
        assert!(bodies.contains(&body_k), "the untouched send must be on the server: {bodies:?}");
        // K is confirmed now: cancelling it by its token cannot take it back.
        let ck = cancel(h, &room, "tok-tk").await;
        assert_eq!(ck["cancelled"], false, "a confirmed send cannot be cancelled: {ck}");
        assert_eq!(ck["reason"], "not_found", "{ck}");
        assert!(!bodies.contains(&body_a), "cancelled A reached the room: {bodies:?}");
        tokio::time::sleep(StdDuration::from_secs(3)).await;
        pump_sync(&client, 2).await;
        let bodies = server_bodies(&client, &room_id).await;
        assert!(!bodies.contains(&body_a), "cancelled A reached the room later: {bodies:?}");
        drop(client);
        destroy_handle(h).await;
    }

    /// While the network is down: (A) a media send is cancelled by its own
    /// token during the wait; (C) another one is cancelled by the `local_id`
    /// its queued answer carried; a text message (S) and a media send (M) are
    /// left alone. The app is then restarted from the same store and the
    /// network returns: S and M reach the room, A and C never do. Finally a
    /// confirmed send cannot be cancelled (`cancelled:false`).
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "needs a throwaway homeserver in BARECHAT_TEST_HS; slow"]
    async fn cancelled_uploads_never_reach_the_room_and_others_do() {
        init_logging();
        let hs = throwaway_hs();
        let n = suffix();
        let store = std::env::temp_dir().join(format!("bc_cancel_send_{n}"));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let proxy = Proxy::start(hs).await;
        eprintln!("[cancel] proxy up on {}", proxy.url());

        // Account and room, created through the proxy so the saved session
        // keeps pointing at it across the restart below.
        let client = make_client(&proxy.url(), Some(&store), None).await.expect("make_client");
        let mut reg = register_api::v3::Request::new();
        reg.username = Some(format!("bc_cancel_{n}"));
        reg.password = Some("cancel-send-pw-1!".to_owned());
        eprintln!("[cancel] registering");
        register_with_uia_loop(&client, reg).await.expect("register");
        eprintln!("[cancel] registered");
        let session = client.matrix_auth().session().expect("session");
        save_session(&store, &proxy.url(), &session, None);
        let mut rr = create_room::v3::Request::new();
        rr.name = Some(format!("bc-cancel-{n}"));
        let room_id = client.create_room(rr).await.expect("create_room").room_id().to_owned();
        pump_sync(&client, 2).await;
        drop(client);
        eprintln!("[cancel] account and room created");
        let room = room_id.to_string();

        let h = init_handle(&store).await;
        let (name_a, name_c, name_m, name_d) =
            (format!("cancelA-{n}.bin"), format!("cancelC-{n}.bin"), format!("keepM-{n}.bin"), format!("sentD-{n}.bin"));
        let body_s = format!("keepS-{n}");

        // A: the server stops answering (requests hang, nothing fails), so the
        // send stays "in flight" with its job waiting; it is cancelled by token.
        eprintln!("[cancel] account ready, stalling the server");
        proxy.set_stall();
        tokio::time::sleep(StdDuration::from_millis(300)).await;
        MEDIA_TEST_OVERRIDE.lock().unwrap().push((format!("send_media:a{n}"), 60_000, 0));
        assert_eq!(start_media(h, &room, &format!("send_media:a{n}"), &name_a, "tok-a"), 0);
        tokio::time::sleep(StdDuration::from_secs(3)).await;
        let pending = poll(h, &format!("send_media:a{n}"));
        assert!(pending.as_object().map(|o| o.is_empty()).unwrap_or(false), "job A must still be waiting when cancelled: {pending}");
        eprintln!("[cancel] A pending, cancelling by token");
        let ca = tokio::time::timeout(StdDuration::from_secs(60), cancel(h, &room, "tok-a")).await
            .expect("barechat_cancel_send must not block while the upload hangs");
        assert_eq!(ca["cancelled"], true, "cancel A: {ca}");
        let ra = job_result(h, &format!("send_media:a{n}"), 30).await;
        assert_eq!(ra["cancelled"], true, "the cancelled job must report cancelled: {ra}");

        // Network unreachable from here on.
        proxy.set_up(false);
        tokio::time::sleep(StdDuration::from_millis(300)).await;

        // S (text) and M (media) are queued and stay queued.
        let rs = send_text(h, &room, &body_s).await;
        eprintln!("[cancel] text S -> {rs}");
        MEDIA_TEST_OVERRIDE.lock().unwrap().push((format!("send_media:m{n}"), 3_000, 0));
        assert_eq!(start_media(h, &room, &format!("send_media:m{n}"), &name_m, "tok-m"), 0);
        let rm = job_result(h, &format!("send_media:m{n}"), 30).await;
        assert_eq!(rm["queued"], true, "M must be left queued: {rm}");

        // C: the wait ends with a queued answer, then it is cancelled by local_id.
        MEDIA_TEST_OVERRIDE.lock().unwrap().push((format!("send_media:c{n}"), 3_000, 0));
        assert_eq!(start_media(h, &room, &format!("send_media:c{n}"), &name_c, "tok-c"), 0);
        let rc = job_result(h, &format!("send_media:c{n}"), 30).await;
        let local_c = rc["local_id"].as_str().expect("C queued with a local_id").to_owned();
        let cc = cancel(h, &room, &local_c).await;
        assert_eq!(cc["cancelled"], true, "cancel C by local_id: {cc}");

        // Restart from the same store with the network still down, then bring it back.
        destroy_handle(h).await;
        let h = init_handle(&store).await;
        proxy.set_up(true);
        let client = unsafe { &*(h as *mut BareChatClient) }.client.clone().expect("client");
        let mut bodies = vec![];
        for _ in 0..70 {
            client.send_queue().set_enabled(true).await;
            pump_sync(&client, 1).await;
            bodies = server_bodies(&client, &room_id).await;
            if bodies.contains(&body_s) && bodies.contains(&name_m) { break; }
            tokio::time::sleep(StdDuration::from_secs(1)).await;
        }
        assert!(bodies.contains(&body_s), "the untouched text send must still arrive: {bodies:?}");
        assert!(bodies.contains(&name_m), "the untouched media send must still arrive: {bodies:?}");
        // Give a stray cancelled request time to show up, then look again.
        tokio::time::sleep(StdDuration::from_secs(3)).await;
        pump_sync(&client, 2).await;
        let bodies = server_bodies(&client, &room_id).await;
        assert!(!bodies.contains(&name_a), "cancelled A reached the room: {bodies:?}");
        assert!(!bodies.contains(&name_c), "cancelled C reached the room: {bodies:?}");

        // D: confirmed send; cancelling it afterwards is not possible.
        MEDIA_TEST_OVERRIDE.lock().unwrap().push((format!("send_media:d{n}"), 60_000, 0));
        assert_eq!(start_media(h, &room, &format!("send_media:d{n}"), &name_d, "tok-d"), 0);
        let rd = job_result(h, &format!("send_media:d{n}"), 60).await;
        assert!(rd["event_id"].as_str().is_some(), "D must be confirmed: {rd}");
        let cd = cancel(h, &room, "tok-d").await;
        assert_eq!(cd["cancelled"], false, "a confirmed send cannot be cancelled: {cd}");
        let cd2 = cancel(h, &room, rd["event_id"].as_str().unwrap()).await;
        assert_eq!(cd2["cancelled"], false, "an event id names no queued send: {cd2}");

        drop(client);
        destroy_handle(h).await;
    }
}
