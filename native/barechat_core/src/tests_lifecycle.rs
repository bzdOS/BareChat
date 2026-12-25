// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// The background sync loop must not sleep after a successful long-poll
/// (only back off after an error), and must ask the server for a long-poll
/// timeout. Own mock server on 127.0.0.1 that answers /sync at once.
#[cfg(test)]
mod sync_no_sleep_tests {
    use super::*;
    use std::ffi::CStr;
    use std::sync::{Arc, Mutex};
    use std::time::Instant;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use matrix_sdk::{SessionMeta, SessionTokens};

    type SyncLog = Arc<Mutex<Vec<(Instant, String)>>>;

    async fn serve(listener: TcpListener, sync_status: u16, log: SyncLog) {
        let counter = Arc::new(std::sync::atomic::AtomicU64::new(0));
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let log = log.clone();
            let counter = counter.clone();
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
                    let headers = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let clen: usize = headers.lines().find_map(|l| {
                        l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned())
                    }).and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    }
                    pending.drain(..header_end + clen);
                    let mut first = headers.lines().next().unwrap_or("").split_whitespace();
                    let method = first.next().unwrap_or("").to_string();
                    let path = first.next().unwrap_or("").to_string();
                    eprintln!("[mock] {method} {path}");
                    let mut status = "200 OK".to_string();
                    let body: String = if path.contains("/sync") {
                        log.lock().unwrap().push((Instant::now(), path.clone()));
                        if sync_status != 200 {
                            status = format!("{sync_status} Matrix Error");
                            "{\"errcode\":\"M_UNKNOWN\",\"error\":\"boom\"}".to_string()
                        } else {
                            let n = counter.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1;
                            format!("{{\"next_batch\":\"s{n}\"}}")
                        }
                    } else if (path.contains("/state/") || path.contains("/account_data/")) && method == "GET" {
                        status = "404 Not Found".into();
                        "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".into()
                    } else if path.contains("/keys/upload") {
                        "{\"one_time_key_counts\":{}}".into()
                    } else if path.contains("/keys/query") {
                        "{\"device_keys\":{}}".into()
                    } else if path.contains("/members") {
                        "{\"chunk\":[]}".into()
                    } else if path.contains("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".into()
                    } else {
                        status = "404 Not Found".into();
                        "{\"errcode\":\"M_UNRECOGNIZED\",\"error\":\"unrecognized\"}".into()
                    };
                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
                        body.len());
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    fn temp_store(tag: &str) -> String {
        let dir = std::env::temp_dir().join(format!("bc_sync_nosleep_{}_{}", tag,
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir.to_str().unwrap().to_owned()
    }

    /// Starts the sync loop against the mock, polls barechat_sync_poll every
    /// 50ms like the Dart side does, runs for `run_for`, returns the /sync log.
    async fn run(tag: &str, sync_status: u16, run_for: std::time::Duration) -> Vec<(Instant, String)> {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let log: SyncLog = Arc::new(Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, sync_status, log.clone()));
        let store = temp_store(tag);
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "SYNCDEVICE".into() },
            tokens: SessionTokens { access_token: "tok_nosleep".to_owned(), refresh_token: None },
        };
        save_session(&store, &hs_url, &session, None);
        let store_c = store.clone();
        let h = tokio::task::spawn_blocking(move || {
            let db_c = CString::new(store_c.as_str()).unwrap();
            barechat_init(db_c.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "barechat_init must succeed");
        let rc = tokio::task::spawn_blocking(move || barechat_sync_start(h as *mut BareChatClient, std::ptr::null()))
            .await.unwrap();
        assert_eq!(rc, 0);
        // Cold first-test initialisation can take a while: wait for the first
        // /sync (up to 30s) and only then start the observation window, so
        // test order does not matter.
        let t_wait = Instant::now();
        while log.lock().unwrap().is_empty() && t_wait.elapsed() < std::time::Duration::from_secs(30) {
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        let t0 = Instant::now();
        while t0.elapsed() < run_for {
            let _ = tokio::task::spawn_blocking(move || unsafe {
                let p = barechat_sync_poll(h as *mut BareChatClient);
                let s = CStr::from_ptr(p).to_string_lossy().to_string();
                barechat_free_string(p);
                s
            }).await.unwrap();
            tokio::time::sleep(std::time::Duration::from_millis(50)).await;
        }
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(h as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        let v = log.lock().unwrap().clone();
        v
    }

    /// Like `run`, but ends as soon as `n` `/sync` requests have arrived (the
    /// 90s bound is a hang guard, not a measurement). Returns the log and the
    /// mock homeserver's port.
    async fn run_until_requests(tag: &str, n: usize) -> (Vec<(Instant, String)>, u16) {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let port = listener.local_addr().unwrap().port();
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let log: SyncLog = Arc::new(Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, 200, log.clone()));
        let store = temp_store(tag);
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "SYNCDEVICE".into() },
            tokens: SessionTokens { access_token: "tok_nosleep".to_owned(), refresh_token: None },
        };
        save_session(&store, &hs_url, &session, None);
        let store_c = store.clone();
        let h = tokio::task::spawn_blocking(move || {
            let db_c = CString::new(store_c.as_str()).unwrap();
            barechat_init(db_c.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "barechat_init must succeed");
        let rc = tokio::task::spawn_blocking(move || barechat_sync_start(h as *mut BareChatClient, std::ptr::null()))
            .await.unwrap();
        assert_eq!(rc, 0);
        let guard = Instant::now();
        while log.lock().unwrap().len() < n && guard.elapsed() < std::time::Duration::from_secs(90) {
            let _ = tokio::task::spawn_blocking(move || {
                let p = barechat_sync_poll(h as *mut BareChatClient);
                barechat_free_string(p);
            }).await.unwrap();
            tokio::time::sleep(std::time::Duration::from_millis(10)).await;
        }
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(h as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        let v = log.lock().unwrap().clone();
        (v, port)
    }

    /// Order, not time: the test consumes each published round like the Dart
    /// poller does and waits (hang guard only) until four `/sync` requests have
    /// arrived. A successful round must hand over to the next request without
    /// entering the failed-round backoff wait, which the loop records per
    /// homeserver port.
    #[tokio::test(flavor = "multi_thread")]
    async fn successful_sync_is_followed_immediately_by_the_next() {
        let (reqs, port) = run_until_requests("fast", 4).await;
        eprintln!("[test] /sync requests seen: {}", reqs.len());
        assert!(reqs.len() >= 4, "expected >= 4 /sync requests, got {}", reqs.len());
        // Every backoff wait must be explained by a round that really failed
        // (the mock can fail a round when the SDK's own extra requests race
        // its token counter); a wait after a successful round is a defect.
        let (waits, failed) = crate::BACKOFF_WAITS.lock().unwrap().get(&port).copied().unwrap_or((0, 0));
        assert!(waits <= failed, "{waits} backoff wait(s) entered for only {failed} failed round(s): a successful round slept");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn failed_sync_keeps_the_five_second_backoff() {
        let reqs = run("err", 400, std::time::Duration::from_secs(12)).await;
        eprintln!("[test] /sync request count with 400s: {}", reqs.len());
        assert!(reqs.len() >= 2, "expected a retry after the backoff, got {}", reqs.len());
        let gap = reqs[1].0.duration_since(reqs[0].0);
        eprintln!("[test] gap between first two /sync: {gap:?}");
        assert!(gap >= std::time::Duration::from_millis(4500), "retry after error came after only {gap:?}");
    }

    /// The loop's first round asks with a zero timeout (see `round_settings`:
    /// a held first sync kept a fresh sign-in waiting for the whole poll), and
    /// the round after it, with the token the first one returned, is the long
    /// poll the server holds: without that timeout the loop would spin.
    #[tokio::test(flavor = "multi_thread")]
    async fn sync_request_carries_a_long_poll_timeout() {
        let (reqs, _port) = run_until_requests("timeout", 2).await;
        assert!(reqs.len() >= 2, "expected two /sync requests, got {}", reqs.len());
        assert!(reqs[0].1.contains("timeout=0&"), "first /sync is not a zero-timeout round: {}", reqs[0].1);
        assert!(reqs[1].1.contains("since=") && reqs[1].1.contains("timeout=30000"),
            "second /sync is not the long poll of the token: {}", reqs[1].1);
    }
}

#[cfg(test)]
mod hard_logout_tests {
    use super::{is_hard_logout, session_change_ends_session, with_phased_auth_timeout};
    use matrix_sdk::SessionChange;

    fn tmp_store(tag: &str) -> String {
        let d = std::env::temp_dir().join(format!("bc_restore_{tag}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d.to_string_lossy().into_owned()
    }

    fn sample_session() -> super::SavedSession {
        serde_json::from_str(r#"{"homeserver":"http://h.invalid","session":{"user_id":"@secretuser:h.invalid","device_id":"DEV","access_token":"SECRETTOKEN"}}"#).unwrap()
    }

    #[test]
    fn restore_reason_session_absent() {
        let p = tmp_store("absent");
        let e = super::load_session_diag(&p, None).err().unwrap();
        assert!(e.starts_with("restore: session.json absent path="), "{e}");
        assert!(e.contains("session.json"));
    }

    #[test]
    fn restore_reason_session_unreadable() {
        let p = tmp_store("unreadable");
        // a directory where the file should be: exists but cannot be read
        std::fs::create_dir(std::path::Path::new(&p).join("session.json")).unwrap();
        let e = super::load_session_diag(&p, None).err().unwrap();
        assert!(e.starts_with("restore: session.json unreadable path="), "{e}");
    }

    #[test]
    fn restore_reason_session_unparseable_and_no_secret_leak() {
        let p = tmp_store("unparseable");
        std::fs::write(std::path::Path::new(&p).join("session.json"), "{\"access_token\":\"SECRETTOKEN\" oops").unwrap();
        let e = super::load_session_diag(&p, None).err().unwrap();
        assert!(e.starts_with("restore: session.json unparseable path="), "{e}");
        assert!(!e.contains("SECRETTOKEN"), "{e}");
    }

    #[test]
    fn restore_reason_store_key_absent() {
        let p = tmp_store("nokey");
        let key = [7u8; 32];
        let enc = super::encrypt_session_at_rest(&sample_session(), &key).unwrap();
        std::fs::write(std::path::Path::new(&p).join("session.json"), enc).unwrap();
        let e = super::load_session_diag(&p, None).err().unwrap();
        assert!(e.starts_with("restore: store key absent"), "{e}");
        // and with the right key it restores
        assert!(super::load_session_diag(&p, Some(&key)).is_ok());
        // wrong key is a different, distinct reason
        let w = super::load_session_diag(&p, Some(&[9u8; 32])).err().unwrap();
        assert!(w.starts_with("restore: session.json unparseable (store key does not open it)"), "{w}");
    }

    #[test]
    fn restore_reason_store_open_failed() {
        let p = tmp_store("storeopen");
        let blocker = std::path::Path::new(&p).join("notadir");
        std::fs::write(&blocker, "x").unwrap();
        let bp = blocker.to_string_lossy().into_owned();
        let rt = tokio::runtime::Runtime::new().unwrap();
        let err = rt
            .block_on(super::attach_store(super::Client::builder().homeserver_url("http://h.invalid"), &bp, None).build())
            .err()
            .expect("build must fail when the store path is a file");
        let line = super::restore_build_failure_line(&bp, &err);
        assert!(line.starts_with("restore: store open failed path="), "{line}");
    }

    #[test]
    fn restore_reason_client_build_failed() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let err = rt
            .block_on(super::Client::builder().build())
            .err()
            .expect("build without homeserver fails");
        let line = super::restore_build_failure_line("/x", &err);
        assert!(line.starts_with("restore: client build failed path=/x error="), "{line}");
    }

    #[test]
    fn restore_reason_token_refused() {
        use matrix_sdk::ruma::api::error::UnknownTokenErrorData;
        let mut hard = UnknownTokenErrorData::new();
        hard.soft_logout = false;
        assert_eq!(
            super::restore_token_refused_line(&SessionChange::UnknownToken(hard)),
            Some("restore: server refused the token")
        );
        assert_eq!(super::restore_token_refused_line(&SessionChange::TokensRefreshed), None);
    }

    #[test]
    fn hard_logout_only_when_not_soft() {
        assert!(is_hard_logout(false));
        assert!(!is_hard_logout(true));
    }

    #[tokio::test]
    async fn slow_setup_within_build_limit_is_not_cut_by_request_limit() {
        use std::time::Duration;
        // setup 120 ms, build limit 400 ms, request limit 60 ms (scaled 90s/45s):
        // a single shared 60 ms bound would cut the setup.
        let r = with_phased_auth_timeout(
            async {
                tokio::time::sleep(Duration::from_millis(120)).await;
                Ok::<u32, String>(7)
            },
            Duration::from_millis(400),
            |c| async move { Ok::<u32, String>(c + 1) },
            Duration::from_millis(60),
        )
        .await;
        assert_eq!(r, Ok(8));
    }

    #[tokio::test]
    async fn setup_past_build_limit_and_stalled_request_each_time_out() {
        use std::time::Duration;
        let r = with_phased_auth_timeout(
            async {
                tokio::time::sleep(Duration::from_millis(300)).await;
                Ok::<u32, String>(1)
            },
            Duration::from_millis(50),
            |c| async move { Ok::<u32, String>(c) },
            Duration::from_millis(500),
        )
        .await;
        assert!(r.unwrap_err().contains("client setup took too long"));
        let r2 = with_phased_auth_timeout(
            async { Ok::<u32, String>(1) },
            Duration::from_millis(500),
            |_c| async {
                tokio::time::sleep(Duration::from_millis(300)).await;
                Ok::<u32, String>(2)
            },
            Duration::from_millis(50),
        )
        .await;
        assert!(r2.unwrap_err().contains("Timed out contacting"));
    }

    #[test]
    fn unknown_token_decides_by_soft_logout_flag() {
        use matrix_sdk::ruma::api::error::UnknownTokenErrorData;
        let mut hard_data = UnknownTokenErrorData::new();
        hard_data.soft_logout = false;
        let mut soft_data = UnknownTokenErrorData::new();
        soft_data.soft_logout = true;
        let hard = SessionChange::UnknownToken(hard_data);
        let soft = SessionChange::UnknownToken(soft_data);
        assert!(session_change_ends_session(&hard));
        assert!(!session_change_ends_session(&soft));
    }

    #[test]
    fn api_error_kind_classification() {
        use super::error_kind_ends_session;
        use matrix_sdk::ruma::api::error::{ErrorKind, UnknownTokenErrorData};
        let mut soft = UnknownTokenErrorData::new();
        soft.soft_logout = true;
        assert!(error_kind_ends_session(Some(&ErrorKind::UnknownToken(UnknownTokenErrorData::new()))));
        assert!(!error_kind_ends_session(Some(&ErrorKind::UnknownToken(soft))));
        assert!(!error_kind_ends_session(Some(&ErrorKind::Forbidden)));
        assert!(!error_kind_ends_session(None));
    }

    #[test]
    fn tokens_refreshed_never_ends_session() {
        assert!(!session_change_ends_session(&SessionChange::TokensRefreshed));
    }
}

#[cfg(test)]
mod first_sync_settings_tests {
    use super::*;

    #[test]
    fn first_sync_carries_filter_with_limit_and_lazy_members() {
        let dbg = format!("{:?}", sync_filter_for(None));
        assert!(dbg.contains("Some("), "first sync has no filter: {dbg}");
        assert!(dbg.contains("limit: Some(1)"), "no timeline limit: {dbg}");
        assert!(dbg.contains("Enabled"), "no lazy-loaded members: {dbg}");
        let _ = sync_settings_for(None);
    }

    #[test]
    fn later_sync_with_token_has_no_filter() {
        assert!(sync_filter_for(Some("s123_4")).is_none(), "token sync must not carry the filter");
        let _ = sync_settings_for(Some("s123_4"));
    }

    // The first round of a loop must answer at once, signed in just now (no
    // token) as much as after an outage (token): a homeserver that holds an
    // initial sync with nothing to report kept the app in its first round for
    // the whole 30 s poll (first=true round ms=30003), and an invite that came
    // meanwhile waited for the end of the hold.
    #[test]
    fn first_round_is_not_a_long_poll_with_or_without_a_token() {
        for token in [None, Some("s123_4")] {
            let dbg = format!("{:?}", round_settings(true, token));
            assert!(dbg.contains("timeout: 0ns"), "first round with token {token:?} is a long poll: {dbg}");
        }
    }

    #[test]
    fn later_rounds_are_the_long_poll() {
        let dbg = format!("{:?}", round_settings(false, Some("s123_4")));
        assert!(dbg.contains("timeout: 30s"), "a later round does not long-poll: {dbg}");
    }
}

#[cfg(test)]
mod create_room_lost_reply_tests {
    use super::{build_create_room_request, create_room_impl, make_client};
    use matrix_sdk::ruma::user_id;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const SYNC_BODY: &str = r#"{"next_batch":"s1","rooms":{"join":{
      "!new:localhost":{"state":{"events":[
        {"type":"m.room.create","state_key":"","sender":"@u:localhost","event_id":"$c","origin_server_ts":1,"content":{"room_version":"10"}},
        {"type":"m.room.name","state_key":"","sender":"@u:localhost","event_id":"$n","origin_server_ts":2,"content":{"name":"scen-1"}},
        {"type":"m.room.encryption","state_key":"","sender":"@u:localhost","event_id":"$e","origin_server_ts":3,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}]}}
    }}}"#;

    // Server that creates the room (shows up in /sync) but answers createRoom
    // only after `delay`, i.e. after the client has given up.
    async fn serve(listener: TcpListener, delay: std::time::Duration) {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else { return };
            tokio::spawn(async move {
                let mut pending = String::new();
                let mut buf = vec![0u8; 8192];
                loop {
                    let end = loop {
                        if let Some(i) = pending.find("\r\n\r\n") { break i + 4; }
                        match sock.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    };
                    let req = pending[..end].to_string();
                    pending.drain(..end);
                    let path = req.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("").to_string();
                    let cl = req.lines().find_map(|l| l.to_ascii_lowercase().strip_prefix("content-length:").and_then(|v| v.trim().parse::<usize>().ok())).unwrap_or(0);
                    while pending.len() < cl {
                        match sock.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    }
                    pending.drain(..cl);
                    let body = if path.contains("/createRoom") {
                        tokio::time::sleep(delay).await;
                        "{\"room_id\":\"!new:localhost\"}".to_string()
                    } else if path.contains("/sync") {
                        SYNC_BODY.to_string()
                    } else {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string()
                    };
                    let head = format!("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n", body.len());
                    if sock.write_all(head.as_bytes()).await.is_err() { return; }
                    if sock.write_all(body.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    async fn client_for(addr: std::net::SocketAddr) -> matrix_sdk::Client {
        let client = make_client(&format!("http://{addr}"), None, None).await.expect("make_client");
        client.restore_session(matrix_sdk::authentication::matrix::MatrixSession {
            meta: matrix_sdk::SessionMeta { user_id: user_id!("@u:localhost").to_owned(), device_id: "DEVICE".into() },
            tokens: matrix_sdk::SessionTokens { access_token: "t".to_owned(), refresh_token: None },
        }).await.expect("restore");
        client
    }

    #[test]
    fn encryption_travels_as_initial_state_of_the_single_request() {
        let req = build_create_room_request(Some("n".into()), None, false, vec![], true).unwrap();
        assert_eq!(req.name.as_deref(), Some("n"));
        assert_eq!(req.initial_state.len(), 1);
        assert!(req.initial_state[0].json().get().contains("m.room.encryption"));
        let plain = build_create_room_request(Some("n".into()), None, false, vec![], false).unwrap();
        assert!(plain.initial_state.is_empty());
    }

    #[tokio::test]
    async fn lost_create_room_reply_still_yields_the_named_encrypted_room() {
        let st = crate::AccountState::shared();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(serve(listener, std::time::Duration::from_secs(4)));
        let client = client_for(addr).await;
        let looped = client.clone();
        let sync_task = tokio::spawn(async move { let _ = looped.sync(matrix_sdk::config::SyncSettings::default().timeout(std::time::Duration::from_secs(0))).await; });
        let got = create_room_impl(&st, &client, Some("scen-1".into()), None, false, vec![], true,
            std::time::Duration::from_secs(1)).await;
        sync_task.abort();
        server.abort();
        assert_eq!(got.as_deref(), Ok("!new:localhost"));
    }

    #[tokio::test]
    async fn lost_reply_without_a_matching_room_is_an_error() {
        let st = crate::AccountState::shared();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let server = tokio::spawn(serve(listener, std::time::Duration::from_secs(4)));
        let client = client_for(addr).await;
        let got = create_room_impl(&st, &client, Some("other-name".into()), None, false, vec![], true,
            std::time::Duration::from_secs(1)).await;
        server.abort();
        assert!(got.is_err(), "{got:?}");
    }
}

#[cfg(test)]
mod media_at_rest_tests {
    use super::*;

    fn dirs(tag: &str) -> (MediaDirs, std::path::PathBuf) {
        let base = std::env::temp_dir().join(format!("bc_media_rest_{}_{}", tag, std::process::id()));
        let _ = std::fs::remove_dir_all(&base);
        let d = MediaDirs { cache: base.join("media_cache"), archive: base.join("media_archive"), plain: base.join("media_plain") };
        for p in [&d.cache, &d.archive, &d.plain] { std::fs::create_dir_all(p).unwrap(); }
        (d, base)
    }

    fn tree_contains(dir: &Path, needle: &[u8]) -> bool {
        let mut found = false;
        if let Ok(rd) = std::fs::read_dir(dir) {
            for e in rd.flatten() {
                let p = e.path();
                if p.is_dir() { found |= tree_contains(&p, needle); }
                else if let Ok(b) = std::fs::read(&p) {
                    if b.windows(needle.len()).any(|w| w == needle) { found = true; }
                }
            }
        }
        found
    }

    const PLAIN: &[u8] = b"SECRET-PLAINTEXT-MEDIA-BYTES-0123456789";
    const KEY: [u8; 32] = [7u8; 32];

    #[test]
    fn decrypted_media_is_not_plaintext_in_cache_or_archive() {
        let (d, base) = dirs("a");
        store_decrypted_media(&d, &KEY, "mxc://s/a", Some("!r:s"), PLAIN).unwrap();
        assert!(!tree_contains(&d.cache, PLAIN), "plaintext found in media_cache");
        assert!(!tree_contains(&d.archive, PLAIN), "plaintext found in media_archive");
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn display_path_returns_intact_bytes_and_plain_copy_is_wiped() {
        let (d, base) = dirs("d");
        let p = store_decrypted_media(&d, &KEY, "mxc://s/d", None, PLAIN).unwrap();
        assert_eq!(std::fs::read(&p).unwrap(), PLAIN);
        // A later lookup (e.g. after the plain copy vanished) still restores intact bytes.
        wipe_plain_dir(&d.plain);
        let _ = std::fs::remove_file(&p);
        let q = media_cached_path(&d, &KEY, "mxc://s/d").expect("restored from encrypted cache");
        assert_eq!(std::fs::read(&q).unwrap(), PLAIN);
        wipe_plain_dir(&d.plain);
        assert!(!tree_contains(&d.plain, PLAIN), "plain dir not wiped");
        let _ = std::fs::remove_dir_all(base);
    }

    // A reader that already has the file open keeps a whole one: the new copy
    // replaces it, it is never rewritten in place.
    #[cfg(unix)]
    #[test]
    fn working_copy_is_replaced_whole() {
        use std::io::Read as _;
        let (d, base) = dirs("w");
        std::fs::create_dir_all(&d.plain).unwrap();
        let p = d.plain.join("copy");
        crate::media::write_whole(&p, PLAIN).unwrap();
        let mut open = std::fs::File::open(&p).unwrap();
        crate::media::write_whole(&p, b"x").unwrap();
        let mut seen = Vec::new();
        open.read_to_end(&mut seen).unwrap();
        assert_eq!(seen, PLAIN);
        assert_eq!(std::fs::read(&p).unwrap(), b"x");
        assert_eq!(std::fs::read_dir(&d.plain).unwrap().count(), 1);
        let _ = std::fs::remove_dir_all(base);
    }

    // Sign-out and account switch close the core: the decrypted copies go.
    #[test]
    fn closing_the_core_removes_decrypted_copies() {
        let (d, base) = dirs("close");
        let db = std::ffi::CString::new(base.to_str().unwrap()).unwrap();
        let h = crate::store::barechat_init(db.as_ptr(), std::ptr::null());
        assert!(!h.is_null());
        std::fs::create_dir_all(&d.plain).unwrap();
        let copy = d.plain.join("copy");
        std::fs::write(&copy, PLAIN).unwrap();
        crate::store::barechat_destroy(h);
        // Teardown runs on its own thread.
        let until = std::time::Instant::now() + std::time::Duration::from_secs(30);
        while copy.exists() && std::time::Instant::now() < until {
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        assert!(!copy.exists(), "decrypted copy outlived the closed core");
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn erase_event_media_removes_cache_archive_and_plain() {
        let (d, base) = dirs("b");
        store_decrypted_media(&d, &KEY, "mxc://s/b", Some("!r:s"), PLAIN).unwrap();
        store_decrypted_media(&d, &KEY, "mxc://s/keep", Some("!r:s"), b"OTHER-BYTES").unwrap();
        erase_media_urls(&d, &KEY, &["mxc://s/b".to_string()]);
        assert!(media_cached_path(&d, &KEY, "mxc://s/b").is_none(), "erased media still resolvable");
        assert!(archive_get(&d.archive, &KEY, "mxc://s/b").is_none(), "archive entry survived");
        assert!(archive_get(&d.cache, &KEY, "mxc://s/b").is_none(), "cache entry survived");
        assert!(!tree_contains(&base, PLAIN), "plaintext survived somewhere");
        assert!(media_cached_path(&d, &KEY, "mxc://s/keep").is_some(), "other media was erased");
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn forget_room_removes_that_rooms_media_only() {
        let (d, base) = dirs("c");
        store_decrypted_media(&d, &KEY, "mxc://s/r1a", Some("!one:s"), b"ONE-A-BYTES").unwrap();
        store_decrypted_media(&d, &KEY, "mxc://s/r1b", Some("!one:s"), b"ONE-B-BYTES").unwrap();
        store_decrypted_media(&d, &KEY, "mxc://s/r2", Some("!two:s"), b"TWO-BYTES").unwrap();
        erase_room_media(&d, &KEY, "!one:s");
        for u in ["mxc://s/r1a", "mxc://s/r1b"] {
            assert!(media_cached_path(&d, &KEY, u).is_none(), "{u} survived forget");
            assert!(archive_get(&d.archive, &KEY, u).is_none(), "{u} archive survived forget");
        }
        assert!(!tree_contains(&base, b"ONE-A-BYTES"));
        assert!(media_cached_path(&d, &KEY, "mxc://s/r2").is_some(), "other room erased");
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn redaction_seen_at_start_erases_indexed_media_after_reopen() {
        let (d, base) = dirs("e");
        store_decrypted_media_for(&d, &KEY, "mxc://s/e1", Some("!r:s"), Some("$ev1"), PLAIN).unwrap();
        store_decrypted_media_for(&d, &KEY, "mxc://s/e2", Some("!r:s"), Some("$ev2"), b"KEEP-BYTES").unwrap();
        drop(d);
        // Client state reopened from disk only: fresh paths, nothing in memory.
        let (reopened, _) = media_store_for(Some(base.to_str().unwrap()), Some(KEY)).unwrap();
        // Own redaction erases the redacted event's media, leaves the rest.
        let own = r#"{"type":"m.room.redaction","sender":"@me:localhost","event_id":"$red","redacts":"$ev1","content":{}}"#;
        assert_eq!(erase_media_for_raw_event(&reopened, &KEY, own, "@me:localhost"), 1);
        assert!(archive_get(&reopened.cache, &KEY, "mxc://s/e1").is_none(), "own redaction: cache blob survived");
        assert!(archive_get(&reopened.archive, &KEY, "mxc://s/e1").is_none(), "own redaction: archive blob survived");
        assert!(!tree_contains(&base, PLAIN), "own redaction: working copy survived");
        assert!(media_cached_path(&reopened, &KEY, "mxc://s/e2").is_some(), "other event erased");
        assert_eq!(index_load(&reopened, &KEY, &media_room_index_key("!r:s")), vec!["mxc://s/e2".to_string()], "own redaction: index kept other url");
        // Foreign redaction erases nothing: media and index stay whole even
        // when it redacts an event this account originally sent.
        let foreign = r#"{"type":"m.room.redaction","sender":"@evil:localhost","event_id":"$red2","redacts":"$ev2","content":{}}"#;
        assert_eq!(erase_media_for_raw_event(&reopened, &KEY, foreign, "@me:localhost"), 0, "foreign redaction must not erase");
        assert!(media_cached_path(&reopened, &KEY, "mxc://s/e2").is_some(), "foreign redaction: media kept");
        assert!(archive_get(&reopened.cache, &KEY, "mxc://s/e2").is_some(), "foreign redaction: archive blob kept");
        assert!(tree_contains(&base, b"KEEP-BYTES"), "foreign redaction: working copy kept");
        assert_eq!(index_load(&reopened, &KEY, &media_room_index_key("!r:s")), vec!["mxc://s/e2".to_string()], "foreign redaction: index whole");
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn foreign_redaction_keeps_local_media() {
        let (d, base) = dirs("g");
        store_decrypted_media_for(&d, &KEY, "mxc://s/e1", Some("!r:s"), Some("$ev1"), PLAIN).unwrap();
        drop(d);
        let (reopened, _) = media_store_for(Some(base.to_str().unwrap()), Some(KEY)).unwrap();
        // Another user's redaction of this account's event must not erase its
        // media, archive blob, plain working copy or room index.
        let foreign = r#"{"type":"m.room.redaction","sender":"@evil:localhost","event_id":"$red","redacts":"$ev1","content":{}}"#;
        assert_eq!(erase_media_for_raw_event(&reopened, &KEY, foreign, "@me:localhost"), 0, "foreign redaction must not erase");
        assert!(media_cached_path(&reopened, &KEY, "mxc://s/e1").is_some(), "foreign redaction: media kept");
        assert!(archive_get(&reopened.cache, &KEY, "mxc://s/e1").is_some(), "foreign redaction: cache blob kept");
        assert!(archive_get(&reopened.archive, &KEY, "mxc://s/e1").is_some(), "foreign redaction: archive blob kept");
        assert!(tree_contains(&base, PLAIN), "foreign redaction: working copy kept");
        assert_eq!(index_load(&reopened, &KEY, &media_room_index_key("!r:s")), vec!["mxc://s/e1".to_string()], "foreign redaction: index whole");
        let _ = std::fs::remove_dir_all(base);
    }

    #[test]
    fn media_opened_outside_chat_view_is_erased_with_its_room() {
        let (d, base) = dirs("f");
        // First cached without attribution, then opened again from share/open-with with room.
        store_decrypted_media_for(&d, &KEY, "mxc://s/o", None, None, PLAIN).unwrap();
        index_existing_media(&d, &KEY, "mxc://s/o", Some("!one:s"), None);
        store_decrypted_media_for(&d, &KEY, "mxc://s/v", Some("!one:s"), Some("$vid"), b"VIDEO-BYTES").unwrap();
        assert_eq!(erase_room_media(&d, &KEY, "!one:s"), 2);
        assert!(media_cached_path(&d, &KEY, "mxc://s/o").is_none());
        assert!(!tree_contains(&base, PLAIN) && !tree_contains(&base, b"VIDEO-BYTES"));
        assert!(index_load(&d, &KEY, &media_event_index_key("$vid")).is_empty(), "event index not pruned");
        let _ = std::fs::remove_dir_all(base);
    }
}

#[cfg(test)]
mod shared_handle_threading_tests {
    use super::*;

    /// Many threads record and read the last error on ONE handle at once, as
    /// the Dart isolates do. With a RefCell this double-borrows and panics
    /// (an abort inside extern "C"); with a Mutex it must stay clean.
    #[test]
    fn last_error_is_safe_across_threads() {
        let h = barechat_init(std::ptr::null(), std::ptr::null()) as usize;
        assert_ne!(h, 0);
        let mut joins = Vec::new();
        for t in 0..8 {
            joins.push(std::thread::spawn(move || {
                for i in 0..20000 {
                    let bc = unsafe { &*(h as *mut BareChatClient) };
                    set_err(bc, format!("err {t} {i}"));
                    let p = barechat_last_error(h as *mut BareChatClient);
                    let s = unsafe { CString::from_raw(p) };
                    assert!(s.to_str().unwrap().starts_with("err "));
                }
            }));
        }
        for j in joins {
            j.join().expect("worker thread panicked");
        }
        barechat_destroy(h as *mut BareChatClient);
    }
}

#[cfg(test)]
mod media_upload_limit_tests {
    use super::*;

    #[test]
    fn maps_server_limit_to_i32_or_unknown() {
        assert_eq!(upload_limit_to_i32(Some(50 * 1024 * 1024)), 50 * 1024 * 1024);
        assert_eq!(upload_limit_to_i32(Some(u64::MAX)), i32::MAX);
        assert_eq!(upload_limit_to_i32(Some(0)), -1);
        assert_eq!(upload_limit_to_i32(None), -1);
    }

    #[test]
    fn without_a_client_the_limit_is_unknown_and_sets_no_error() {
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        assert_eq!(barechat_media_upload_limit(h), -1);
        let bc = unsafe { &*h };
        assert_eq!(*bc.media_upload_limit.lock().unwrap(), None);
        assert!(bc.last_error.lock().unwrap().is_empty());
    }

    #[test]
    fn cached_value_is_returned_without_a_fetch() {
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { &*h };
        *bc.media_upload_limit.lock().unwrap() = Some(1234);
        assert_eq!(barechat_media_upload_limit(h), 1234);
    }

    // REQ-CHAT-049: against a mock homeserver advertising spec versions up to
    // v1.11 and stating m.upload.size = 50 MiB on the media config, the FFI
    // must return 52428800 (not -1), whichever of the two media-config paths
    // the server serves.
    async fn limit_against_mock(tag: &str, versions: &'static str, serve_v1: bool, serve_v3: bool) -> i32 {
        use matrix_sdk::{SessionMeta, SessionTokens};
        use std::ffi::CString;
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(async move {
            loop {
                let Ok((mut socket, _)) = listener.accept().await else { return };
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let mut pending = String::new();
                    loop {
                        let header_end = loop {
                            if let Some(i) = pending.find("\r\n\r\n") { break i + 4; }
                            match socket.read(&mut buf).await {
                                Ok(0) | Err(_) => return,
                                Ok(k) => pending.push_str(&String::from_utf8_lossy(&buf[..k])),
                            }
                        };
                        let headers = pending[..header_end].to_string();
                        pending.drain(..header_end);
                        let path = headers.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
                        let mut status = "200 OK";
                        let body = if path.contains("/versions") {
                            format!("{{\"versions\":{versions},\"unstable_features\":{{}}}}")
                        } else if (serve_v1 && path.starts_with("/_matrix/client/v1/media/config"))
                            || (serve_v3 && path.starts_with("/_matrix/media/v3/config"))
                        {
                            "{\"m.upload.size\":52428800}".to_string()
                        } else {
                            status = "404 Not Found";
                            "{\"errcode\":\"M_UNRECOGNIZED\",\"error\":\"nope\"}".to_string()
                        };
                        let resp = format!(
                            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
                            body.len());
                        if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                    }
                });
            }
        });
        let store = std::env::temp_dir().join(format!("bc_uplimit_{tag}_{}", std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "ULDEVICE".into() },
            tokens: SessionTokens { access_token: "tok_ul".to_owned(), refresh_token: None },
        };
        save_session(&store, &hs_url, &session, None);
        let s = store.clone();
        let addr = tokio::task::spawn_blocking(move || {
            let db = CString::new(s.as_str()).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(addr != 0, "barechat_init must succeed");
        let v = tokio::task::spawn_blocking(move || barechat_media_upload_limit(addr as *const BareChatClient)).await.unwrap();
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(addr as *mut BareChatClient)).await;
        let _ = std::fs::remove_dir_all(&store);
        server.abort();
        v
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn mock_server_v1_11_with_authenticated_media_config_gives_50_mib() {
        let v = limit_against_mock("v111", "[\"v1.1\",\"v1.5\",\"v1.11\"]", true, false).await;
        assert_eq!(v, 52_428_800);
    }

    // Negative control for the two tests around it: a server that does not
    // serve the media config path its versions imply must give -1.
    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn mock_server_without_the_implied_media_config_path_gives_unknown() {
        let v = limit_against_mock("neg", "[\"v1.1\",\"v1.11\"]", false, true).await;
        assert_eq!(v, -1);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
    async fn mock_server_old_versions_with_legacy_media_config_gives_50_mib() {
        let v = limit_against_mock("v3", "[\"v1.1\"]", false, true).await;
        assert_eq!(v, 52_428_800);
    }
}
