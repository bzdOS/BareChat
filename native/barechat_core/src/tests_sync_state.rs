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
    fn session_end_is_reported_and_a_new_loop_start_clears_it() {
        let mut st = SyncStatus::default();
        st.loop_started();
        st.round_failed(SyncErrorKind::Auth, true);
        assert!(st.to_json(false).contains("\"session_ended\":true"));
        let mut other = SyncStatus::default();
        other.round_failed(SyncErrorKind::Server, false);
        assert!(other.to_json(false).contains("\"session_ended\":false"));
        assert!(other.to_json(true).contains("\"session_ended\":true"), "the per-handle flag is folded in");
        st.loop_started();
        assert_eq!((st.phase_str(), st.session_ended, st.last_ok_ms), ("connecting", false, 0));
    }

    #[test]
    fn failures_accumulate_and_one_success_clears_them() {
        let mut st = SyncStatus::default();
        st.loop_started();
        st.round_failed(SyncErrorKind::Network, false);
        st.round_failed(SyncErrorKind::Server, false);
        assert_eq!((st.phase_str(), st.consecutive_failures, st.error_kind_str()), ("failing", 2, "server"));
        st.round_ok(42);
        assert_eq!((st.phase_str(), st.consecutive_failures, st.last_ok_ms), ("synced", 0, 42));
        assert_eq!(st.error_kind_str(), "none");
    }
}
