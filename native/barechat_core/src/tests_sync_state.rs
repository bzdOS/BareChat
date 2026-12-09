// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// The core's sync state record, read through `barechat_sync_state` while the
/// real background loop runs against a raw-TCP mock homeserver whose /sync
/// answer can be switched at any time.
#[cfg(test)]
mod sync_state_tests {
    use super::*;
    use std::ffi::CStr;
    use std::sync::atomic::AtomicU8;
    use std::sync::Arc;
    use std::time::{Duration, Instant};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use matrix_sdk::{SessionMeta, SessionTokens};

    const OK: u8 = 0;
    const UNKNOWN_TOKEN: u8 = 1;
    const DROP: u8 = 2;
    /// Answers 200, but only after a pause.
    const SLOW: u8 = 3;

    fn respond(status: &str, body: &str) -> String {
        format!(
            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
            body.len()
        )
    }

    async fn serve(listener: TcpListener, mode: Arc<AtomicU8>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let mode = mode.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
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
                    let clen: usize = head.lines().find_map(|l| {
                        l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned())
                    }).and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    }
                    pending.drain(..header_end + clen);
                    let path = head.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
                    let out = if path.contains("/sync") {
                        match mode.load(Ordering::SeqCst) {
                            UNKNOWN_TOKEN => respond(
                                "401 Unauthorized",
                                "{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"gone\",\"soft_logout\":false}",
                            ),
                            DROP => return,
                            SLOW => {
                                tokio::time::sleep(Duration::from_millis(1500)).await;
                                respond("200 OK", "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{}}}")
                            }
                            _ => respond("200 OK", "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{}}}"),
                        }
                    } else if path.contains("/keys/upload") {
                        respond("200 OK", "{\"one_time_key_counts\":{\"signed_curve25519\":50}}")
                    } else if path.contains("/keys/query") {
                        respond("200 OK", "{\"device_keys\":{},\"failures\":{}}")
                    } else if path.contains("/account_data/") {
                        respond("404 Not Found", "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"none\"}")
                    } else {
                        respond("200 OK", "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}")
                    };
                    if socket.write_all(out.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    fn state_of(h: usize) -> serde_json::Value {
        unsafe {
            let p = barechat_sync_state(h as *mut BareChatClient);
            let s = CStr::from_ptr(p).to_string_lossy().to_string();
            barechat_free_string(p);
            serde_json::from_str(&s).expect("sync state is JSON")
        }
    }

    /// Consume sync results like the Dart poller and wait (hang guard only)
    /// until `pred` holds for the reported state.
    async fn wait_state(h: usize, pred: impl Fn(&serde_json::Value) -> bool) -> serde_json::Value {
        let t = Instant::now();
        loop {
            let s = tokio::task::spawn_blocking(move || {
                let p = barechat_sync_poll(h as *mut BareChatClient);
                barechat_free_string(p);
                state_of(h)
            }).await.unwrap();
            if pred(&s) { return s; }
            assert!(t.elapsed() < Duration::from_secs(60), "state never matched, last: {s}");
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }

    struct Rig { h: usize, mode: Arc<AtomicU8>, store: String, server: tokio::task::JoinHandle<()> }

    async fn start(tag: &str, mode: u8) -> Rig {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let mode = Arc::new(AtomicU8::new(mode));
        let server = tokio::spawn(serve(listener, mode.clone()));
        let dir = std::env::temp_dir().join(format!("bc_sync_state_{tag}_{}_{}", std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let store = dir.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "SYNCDEVICE".into() },
            tokens: SessionTokens { access_token: "tok_state".to_owned(), refresh_token: None },
        };
        save_session(&store, &hs_url, &session, None);
        let store_c = store.clone();
        let h = tokio::task::spawn_blocking(move || {
            let db_c = CString::new(store_c.as_str()).unwrap();
            barechat_init(db_c.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "barechat_init must succeed");
        Rig { h, mode, store, server }
    }

    async fn begin(rig: &Rig) {
        let h = rig.h;
        let rc = tokio::task::spawn_blocking(move || barechat_sync_start(h as *mut BareChatClient, std::ptr::null()))
            .await.unwrap();
        assert_eq!(rc, 0);
    }

    async fn finish(rig: Rig) {
        let h = rig.h;
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(h as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&rig.store);
        rig.server.abort();
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn state_is_idle_with_no_last_ok_before_sync_starts() {
        let rig = start("idle", OK).await;
        let s = state_of(rig.h);
        assert_eq!(s["phase"], "idle");
        assert_eq!(s["last_ok_ms"], 0);
        assert_eq!(s["last_error_kind"], "none");
        assert_eq!(s["consecutive_failures"], 0);
        assert_eq!(s["session_ended"], false);
        finish(rig).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn ok_sync_answer_gives_synced_and_sets_last_ok() {
        let rig = start("ok", SLOW).await;
        begin(&rig).await;
        // Starting the loop alone must not count as a success: the server
        // has not answered yet.
        tokio::time::sleep(Duration::from_millis(300)).await;
        let s0 = state_of(rig.h);
        assert_eq!(s0["phase"], "connecting", "{s0}");
        assert_eq!(s0["last_ok_ms"], 0, "last_ok set without an answer: {s0}");
        let before = unix_ms_now();
        let s = wait_state(rig.h, |s| s["phase"] == "synced").await;
        assert!(s["last_ok_ms"].as_u64().unwrap() >= before, "last_ok_ms not set from this answer: {s}");
        assert_eq!(s["last_error_kind"], "none");
        assert_eq!(s["consecutive_failures"], 0);
        assert_eq!(s["session_ended"], false);
        finish(rig).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn unknown_token_without_soft_logout_sets_session_ended() {
        let rig = start("ended", UNKNOWN_TOKEN).await;
        begin(&rig).await;
        let s = wait_state(rig.h, |s| s["session_ended"] == true).await;
        assert_eq!(s["phase"], "failing");
        assert_eq!(s["last_error_kind"], "auth");
        assert_eq!(s["last_ok_ms"], 0);
        finish(rig).await;
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn network_failure_gives_failing_and_keeps_last_ok() {
        let rig = start("net", OK).await;
        begin(&rig).await;
        let ok = wait_state(rig.h, |s| s["phase"] == "synced").await;
        let last_ok = ok["last_ok_ms"].as_u64().unwrap();
        assert!(last_ok > 0);
        rig.mode.store(DROP, Ordering::SeqCst);
        let s = wait_state(rig.h, |s| s["phase"] == "failing").await;
        assert!(s["consecutive_failures"].as_u64().unwrap() >= 1, "{s}");
        assert_eq!(s["last_error_kind"], "network");
        assert_eq!(s["last_ok_ms"].as_u64().unwrap(), last_ok, "a failure must keep the last success time");
        assert_eq!(s["session_ended"], false);
        finish(rig).await;
    }

    #[test]
    fn session_end_is_reported_and_a_new_loop_start_does_not_clear_it() {
        use crate::session_model::{SessionEvent, SessionModel};
        let mut model = SessionModel::new();
        model.apply(SessionEvent::LoginOk);
        let mut st = SyncStatus::default();
        st.loop_started();
        st.round_failed(SyncErrorKind::Auth);
        assert!(st.to_json(&model.view()).contains("\"session_ended\":false"), "an active session is not ended");
        model.apply(SessionEvent::SdkUnknownToken { soft_logout: false });
        assert!(st.to_json(&model.view()).contains("\"session_ended\":true"), "ended is read from the model");
        // Was: a loop restart forgot the end. Now only a login leaves it.
        st.loop_started();
        assert!(st.to_json(&model.view()).contains("\"session_ended\":true"));
        assert_eq!((st.phase_str(), st.last_ok_ms), ("connecting", 0));
    }

    #[test]
    fn failures_accumulate_and_one_success_clears_them() {
        let mut st = SyncStatus::default();
        st.loop_started();
        st.round_failed(SyncErrorKind::Network);
        st.round_failed(SyncErrorKind::Server);
        assert_eq!((st.phase_str(), st.consecutive_failures, st.error_kind_str()), ("failing", 2, "server"));
        st.round_ok(42);
        assert_eq!((st.phase_str(), st.consecutive_failures, st.last_ok_ms), ("synced", 0, 42));
        assert_eq!(st.error_kind_str(), "none");
    }
}

/// REQ-AUTH-034 / REQ-E2EE-029: what the core keeps per account is kept per
/// handle. Every test builds two independent accounts and checks the one that
/// was NOT touched.
#[cfg(test)]
mod account_state_isolation_tests {
    use super::*;
    use std::ffi::CStr;

    fn progress_json(h: *mut BareChatClient) -> serde_json::Value {
        let p = barechat_startup_progress(h);
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
        barechat_free_string(p);
        serde_json::from_str(&s).expect("progress json")
    }

    /// (a) through the real FFI: two handles, session end on A, B untouched.
    #[test]
    fn session_end_on_one_handle_leaves_the_other_handle_progress_alone() {
        let a = barechat_init(std::ptr::null(), std::ptr::null());
        let b = barechat_init(std::ptr::null(), std::ptr::null());
        assert!(!a.is_null() && !b.is_null());
        // B is mid-way through a normal sync round.
        startup_progress_update(unsafe { &(*b).account }, |p| { p.begin_login(); p.first_sync_done(); p.sync_round_ok(); });
        let b_before = progress_json(b);
        assert_eq!(b_before["sync_state"], "idle");
        // The server ends A's session.
        startup_progress_update(unsafe { &(*a).account }, |p| p.sync_session_ended());
        assert_eq!(progress_json(a)["sync_state"], "session_ended");
        let b_after = progress_json(b);
        assert_eq!(b_after["sync_state"], "idle", "B must not see A's session end");
        assert_ne!(b_after["sync_state"], "session_ended");
        assert_eq!(b_after, b_before, "B's progress is exactly what it was");
        barechat_destroy(a);
        barechat_destroy(b);
    }

    /// A null handle answers the default progress and does not crash.
    #[test]
    fn startup_progress_of_a_null_handle_is_the_default() {
        let got = progress_json(std::ptr::null_mut());
        assert_eq!(got["stage"], "login");
        assert_eq!(got["sync_state"], "idle");
    }

    /// (a) at state level, in both directions.
    #[test]
    fn session_end_is_recorded_only_in_the_account_it_happened_in() {
        let (a, b) = (AccountState::shared(), AccountState::shared());
        startup_progress_update(&b, |p| { p.begin_login(); p.first_sync_done(); p.sync_round_failed("offline"); });
        startup_progress_update(&a, |p| p.sync_session_ended());
        assert_eq!(a.startup_progress.lock().unwrap().sync_state(), "session_ended");
        assert_eq!(b.startup_progress.lock().unwrap().sync_state(), "error");
        assert!(b.startup_progress.lock().unwrap().to_json().contains(r#""sync_error":"offline""#));
        startup_progress_update(&b, |p| p.sync_session_ended());
        startup_progress_update(&a, |p| p.begin_login());
        assert_eq!(a.startup_progress.lock().unwrap().sync_state(), "idle");
        assert_eq!(b.startup_progress.lock().unwrap().sync_state(), "session_ended");
    }

    /// (b) a recipient query on A does not throttle the same member on B.
    #[test]
    fn recipient_query_on_one_account_does_not_throttle_the_other() {
        let (a, b) = (AccountState::shared(), AccountState::shared());
        let member = "@shared_member:example.invalid";
        let now = std::time::Instant::now();
        a.recipient_last_query.lock().unwrap().insert(member.to_string(), now);
        let last_of = |s: &AccountState| s.recipient_last_query.lock().unwrap().get(member).copied();
        assert!(!recipient_query_due(last_of(&a), now, RECIPIENT_QUERY_TTL), "A just queried");
        assert!(recipient_query_due(last_of(&b), now, RECIPIENT_QUERY_TTL), "B never queried: must be due");
        // B's own query stamps only B; staling A leaves B alone.
        b.recipient_last_query.lock().unwrap().insert(member.to_string(), now);
        mark_recipient_stale(&a, member);
        assert!(recipient_query_due(last_of(&a), now, RECIPIENT_QUERY_TTL));
        assert!(!recipient_query_due(last_of(&b), now, RECIPIENT_QUERY_TTL), "B stays fresh");
    }

    /// (c) probes and entered_at for the same room id are independent.
    #[test]
    fn room_probes_and_entered_at_are_independent_per_account() {
        let (a, b) = (AccountState::shared(), AccountState::shared());
        let room = "@me:example.invalid|!same:example.invalid";
        a.room_probes.lock().unwrap().insert(room.to_string(), RoomProbe { space_marker: true, encrypted: Some(true) });
        a.room_probes_in_flight.lock().unwrap().insert(room.to_string());
        assert!(b.room_probes.lock().unwrap().get(room).is_none());
        assert!(b.room_probes_in_flight.lock().unwrap().insert(room.to_string()), "B may start its own probe");
        b.room_probes.lock().unwrap().insert(room.to_string(), RoomProbe { space_marker: false, encrypted: None });
        assert!(a.room_probes.lock().unwrap().get(room).unwrap().space_marker);
        assert!(!b.room_probes.lock().unwrap().get(room).unwrap().space_marker);

        assert_eq!(room_entered_at(&a, "!same:example.invalid"), None);
        note_room_entered(&a, "!same:example.invalid");
        assert!(room_entered_at(&a, "!same:example.invalid").is_some());
        assert_eq!(room_entered_at(&b, "!same:example.invalid"), None, "B never entered it");
    }
}
