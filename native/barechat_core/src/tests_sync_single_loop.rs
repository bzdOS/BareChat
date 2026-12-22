// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// At most one background sync loop per client session (user + device) in the
/// process, whatever the caller does. A raw-TCP mock homeserver holds every
/// `/sync` open (a long-poll); a second loop is counted where it lives, by the
/// core's `SYNC_LOOP_LIVE`, and a loop that was left running shows up as a
/// second open request that never closes.
#[cfg(test)]
mod single_loop_tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering as AO};
    use std::sync::Arc;
    use std::time::{Duration, Instant};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use matrix_sdk::{SessionMeta, SessionTokens};

    #[derive(Default)]
    struct Seen {
        /// /sync requests open right now.
        in_flight: AtomicUsize,
        /// /sync requests received in total.
        total: AtomicUsize,
    }

    fn respond(status: &str, body: &str) -> String {
        format!(
            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
            body.len()
        )
    }

    async fn serve(listener: TcpListener, seen: Arc<Seen>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let seen = seen.clone();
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
                    if path.contains("/sync") {
                        seen.total.fetch_add(1, AO::SeqCst);
                        seen.in_flight.fetch_add(1, AO::SeqCst);
                        // Long-poll: hold the request until the client hangs
                        // up (its task was aborted) or a long time passed.
                        let held = tokio::time::timeout(Duration::from_secs(60), async {
                            loop {
                                match socket.read(&mut buf).await {
                                    Ok(0) | Err(_) => return,
                                    Ok(_) => {}
                                }
                            }
                        }).await;
                        seen.in_flight.fetch_sub(1, AO::SeqCst);
                        let _ = held;
                        return;
                    }
                    let out = if path.contains("/keys/upload") {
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

    struct Rig { seen: Arc<Seen>, base: String, server: tokio::task::JoinHandle<()> }

    async fn rig() -> Rig {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let base = format!("http://{}", listener.local_addr().unwrap());
        let seen = Arc::new(Seen::default());
        let server = tokio::spawn(serve(listener, seen.clone()));
        Rig { seen, base, server }
    }

    /// A client handle for @alice:localhost / `device` on its own store dir.
    /// Tests run in parallel: each uses its own device id, i.e. its own session.
    async fn handle(rig: &Rig, tag: &str, device: &str) -> (usize, String) {
        handle_on(rig, tag, device, None).await
    }

    /// Same, on an existing store dir when `store` is given (a second handle
    /// onto the very same session on disk).
    async fn handle_on(rig: &Rig, tag: &str, device: &str, store: Option<String>) -> (usize, String) {
        let dir = std::env::temp_dir().join(format!("bc_single_loop_{tag}_{}_{}", std::process::id(),
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        let store = match store {
            Some(s) => s,
            None => {
                let _ = std::fs::remove_dir_all(&dir);
                std::fs::create_dir_all(&dir).unwrap();
                dir.to_str().unwrap().to_owned()
            }
        };
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: device.into() },
            tokens: SessionTokens { access_token: "tok_single".to_owned(), refresh_token: None },
        };
        save_session(&store, &rig.base, &session, None);
        let store_c = store.clone();
        let h = tokio::task::spawn_blocking(move || {
            let db_c = CString::new(store_c.as_str()).unwrap();
            barechat_init(db_c.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "barechat_init must succeed");
        (h, store)
    }

    async fn begin(h: usize) {
        let rc = tokio::task::spawn_blocking(move || barechat_sync_start(h as *mut BareChatClient, std::ptr::null()))
            .await.unwrap();
        assert_eq!(rc, 0);
    }

    async fn destroy(h: usize) {
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(h as *mut BareChatClient)).await;
    }

    /// Most loops of `device`'s session that were ever alive at once.
    fn max_live_loops(device: &str) -> usize {
        let m = crate::sync_loop::SYNC_LOOP_LIVE.lock().unwrap_or_else(|p| p.into_inner());
        m.iter().filter(|(k, _)| k.split('|').nth(1) == Some(device)).map(|(_, v)| v.1).max().unwrap_or(0)
    }

    async fn until(what: &str, bound: Duration, pred: impl Fn() -> bool) {
        let t = Instant::now();
        while !pred() {
            assert!(t.elapsed() < bound, "{what}: not true within {bound:?}");
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }

    /// Calls start twice on one handle: still one request in flight.
    #[tokio::test(flavor = "multi_thread")]
    async fn start_twice_on_one_handle_runs_one_loop() {
        let rig = rig().await;
        let (h, store) = handle(&rig, "same", "DEV_SAME").await;
        begin(h).await;
        until("first request", Duration::from_secs(20), || rig.seen.in_flight.load(AO::SeqCst) == 1).await;
        begin(h).await;
        until("the second loop's request, the first one's closed", Duration::from_secs(20),
            || rig.seen.total.load(AO::SeqCst) >= 2 && rig.seen.in_flight.load(AO::SeqCst) == 1).await;
        assert_eq!(max_live_loops("DEV_SAME"), 1, "never two loops alive at once");
        destroy(h).await;
        let _ = std::fs::remove_dir_all(&store);
        rig.server.abort();
    }

    /// A second handle for the SAME session (the first one was never
    /// destroyed or stopped, as when the caller overwrites its handle) starts
    /// a loop: the first handle's loop must end, one request stays open.
    #[tokio::test(flavor = "multi_thread")]
    async fn start_on_second_handle_of_same_session_ends_the_first_loop() {
        let rig = rig().await;
        let (h1, s1) = handle(&rig, "h1", "DEV_PAIR").await;
        let (h2, s2) = handle_on(&rig, "h2", "DEV_PAIR", Some(s1.clone())).await;
        begin(h1).await;
        until("h1 request", Duration::from_secs(20), || rig.seen.in_flight.load(AO::SeqCst) == 1).await;
        begin(h2).await;
        until("h2's request, h1's closed", Duration::from_secs(20),
            || rig.seen.total.load(AO::SeqCst) >= 2 && rig.seen.in_flight.load(AO::SeqCst) == 1).await;
        assert_eq!(max_live_loops("DEV_PAIR"), 1, "never two loops alive at once");
        destroy(h1).await;
        destroy(h2).await;
        let _ = std::fs::remove_dir_all(&s1);
        let _ = std::fs::remove_dir_all(&s2);
        rig.server.abort();
    }

    /// start, destroy (the only stop there is), start on a new handle: one
    /// loop, and the destroyed one ends while its /sync is in flight.
    #[tokio::test(flavor = "multi_thread")]
    async fn stop_ends_the_loop_during_a_long_poll_and_a_new_start_runs_one() {
        let rig = rig().await;
        let (h1, s1) = handle(&rig, "r1", "DEV_RESTART").await;
        begin(h1).await;
        until("h1 request", Duration::from_secs(20), || rig.seen.in_flight.load(AO::SeqCst) == 1).await;
        let t = Instant::now();
        destroy(h1).await;
        until("open /sync closes after destroy", Duration::from_secs(5), || rig.seen.in_flight.load(AO::SeqCst) == 0).await;
        eprintln!("loop ended {:?} after stop", t.elapsed());
        let (h2, s2) = handle_on(&rig, "r2", "DEV_RESTART", Some(s1.clone())).await;
        begin(h2).await;
        until("h2 request", Duration::from_secs(20), || rig.seen.in_flight.load(AO::SeqCst) == 1).await;
        assert_eq!(max_live_loops("DEV_RESTART"), 1, "never two loops alive at once");
        destroy(h2).await;
        let _ = std::fs::remove_dir_all(&s1);
        let _ = std::fs::remove_dir_all(&s2);
        rig.server.abort();
    }
}
