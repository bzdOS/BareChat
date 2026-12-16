// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// REQ-E2EE-003: offline proofs for `refill_own_one_time_keys` (the
/// room-key_withheld_no_olm / dead-OTK-pool defect, see that function's own
/// doc comment for the full root cause). Both tests stand up the SAME
/// scenario against a stateful mock homeserver: a fresh client syncs once
/// (the machine's ordinary initial device+one-time-key upload fills the
/// mock's pool), the pool is then DRAINED server-side the way a real stand's
/// claims drain it (the client is told nothing — the `/sync` body here never
/// carries `device_one_time_keys_count`, exactly like the project's stand,
/// measured 29.11), a few more sync rounds prove the deadlock (no upload is
/// ever queued), and then the refill call must produce an outgoing
/// `/keys/upload` carrying fresh one-time keys.
///
/// RED CHECK, per the function's own doc comment: revert
/// `native/vendor/matrix-sdk-crypto-0.18.0/src/machine/mod.rs` to the
/// registry copy AND early-return the body of `refill_own_one_time_keys` —
/// both tests then fail at their "heal" assertion (no upload with one-time
/// keys ever arrives), with the deadlock phase still passing (proving the
/// red is the missing heal, not a broken setup).
#[cfg(test)]
mod otk_refill_tests {
    use super::*;

    use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    /// Server-side state the tests reach into: the mock's pool of unclaimed
    /// `signed_curve25519` one-time keys for the test device, whether the
    /// server reports usable counts anywhere (`silent = true` is the
    /// measured stand shape: the `one_time_key_counts` field is present but
    /// ALWAYS an empty map, in `/keys/upload` responses and in
    /// `/keys/query` alike), and every `/keys/upload` body's one-time-key
    /// count, in arrival order (polls record 0; real uploads record their
    /// batch size).
    struct OtkServerState {
        pool: AtomicU64,
        silent: AtomicBool,
        uploads_with_otks: std::sync::Mutex<Vec<usize>>,
        /// Number of `/sync` requests the mock has answered.
        sync_hits: AtomicU64,
    }

    impl OtkServerState {
        fn new(silent: bool) -> std::sync::Arc<Self> {
            std::sync::Arc::new(Self {
                pool: AtomicU64::new(0),
                silent: AtomicBool::new(silent),
                uploads_with_otks: std::sync::Mutex::new(Vec::new()),
                sync_hits: AtomicU64::new(0),
            })
        }
        fn uploads(&self) -> Vec<usize> {
            self.uploads_with_otks.lock().unwrap_or_else(|p| p.into_inner()).clone()
        }
        fn uploaded_batches(&self) -> Vec<usize> {
            self.uploads().into_iter().filter(|n| *n > 0).collect()
        }
    }

    /// The same raw-TCP HTTP/1.1 keep-alive technique
    /// `mock_sync_server::serve_forever` established (see its own doc
    /// comment, above in this file, for the keep-alive and
    /// Content-Length-framing lessons), extended to be STATEFUL: it tracks
    /// the pool and records upload batch sizes, which the canned-body
    /// original cannot do.
    async fn serve_forever(
        listener: tokio::net::TcpListener,
        state: std::sync::Arc<OtkServerState>,
        sync_body: std::sync::Arc<str>,
    ) {
        loop {
            let (socket, _) = match listener.accept().await {
                Ok(x) => x,
                Err(_) => return,
            };
            let state = state.clone();
            let sync_body = sync_body.clone();
            tokio::spawn(handle_connection(socket, state, sync_body));
        }
    }

    async fn handle_connection(
        mut socket: tokio::net::TcpStream,
        state: std::sync::Arc<OtkServerState>,
        sync_body: std::sync::Arc<str>,
    ) {
        let mut buf = vec![0u8; 8192];
        let mut pending = String::new();
        loop {
            let header_end = loop {
                if let Some(idx) = pending.find("\r\n\r\n") {
                    break idx + 4;
                }
                match socket.read(&mut buf).await {
                    Ok(0) => return,
                    Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                    Err(_) => return,
                }
            };
            let headers = pending[..header_end].to_string();
            let content_length: usize = headers
                .lines()
                .find_map(|l| {
                    l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned())
                })
                .and_then(|v| v.parse().ok())
                .unwrap_or(0);
            while pending.len() < header_end + content_length {
                match socket.read(&mut buf).await {
                    Ok(0) => return,
                    Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                    Err(_) => return,
                }
            }
            let path = headers
                .lines()
                .next()
                .and_then(|line| line.split_whitespace().nth(1))
                .unwrap_or("")
                .to_string();
            let body = pending[header_end..header_end + content_length].to_string();
            pending.drain(..header_end + content_length);

            let body_out: String = if path.contains("/keys/upload") {
                let parsed: serde_json::Value =
                    serde_json::from_str(&body).unwrap_or(serde_json::json!({}));
                let otk_count = parsed
                    .get("one_time_keys")
                    .and_then(|v| v.as_object())
                    .map(|m| m.len())
                    .unwrap_or(0);
                state.uploads_with_otks.lock().unwrap_or_else(|p| p.into_inner()).push(otk_count);
                if otk_count > 0 {
                    state.pool.fetch_add(otk_count as u64, Ordering::SeqCst);
                }
                if state.silent.load(Ordering::SeqCst) {
                    // The measured stand shape: field present, map empty.
                    "{\"one_time_key_counts\":{}}".to_owned()
                } else {
                    format!(
                        "{{\"one_time_key_counts\":{{\"signed_curve25519\":{}}}}}",
                        state.pool.load(Ordering::SeqCst)
                    )
                }
            } else if path.contains("/keys/query") {
                if state.silent.load(Ordering::SeqCst) {
                    "{\"device_keys\":{},\"failures\":{},\"one_time_key_counts\":{}}".to_owned()
                } else {
                    format!(
                        "{{\"device_keys\":{{}},\"failures\":{{}},\"one_time_key_counts\":{{\"signed_curve25519\":{}}}}}",
                        state.pool.load(Ordering::SeqCst)
                    )
                }
            } else if path.contains("/sync") {
                // NO `device_one_time_keys_count` — the stand-shaped silence
                // this whole defect lives in.
                state.sync_hits.fetch_add(1, Ordering::SeqCst);
                sync_body.to_string()
            } else {
                // `Client::send` fetches and caches /_matrix/client/versions
                // before routing any typed request (see mock_sync_server's
                // own comment).
                "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_owned()
            };
            let response = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n",
                body_out.len()
            );
            if socket.write_all(response.as_bytes()).await.is_err() { return; }
            if socket.write_all(body_out.as_bytes()).await.is_err() { return; }
            if socket.flush().await.is_err() { return; }
        }
    }

    /// Fresh client on a fresh sqlite store pointing at this test's mock.
    /// Unique user/device per test keeps `refill_own_one_time_keys`'s
    /// per-device force-stage throttle from ever crossing tests.
    async fn otk_test_client(
        label: &str,
        user: &str,
        device: &str,
        mock_url: &str,
    ) -> (Client, std::path::PathBuf) {
        let target_dir = std::env::temp_dir().join(format!("bc_otk_refill_{label}_{}", line!()));
        let _ = std::fs::remove_dir_all(&target_dir);
        std::fs::create_dir_all(&target_dir).unwrap();

        let saved = SavedSession {
            homeserver: mock_url.to_owned(),
            session: MatrixSession {
                meta: matrix_sdk::SessionMeta {
                    user_id: UserId::parse(user).unwrap(),
                    device_id: device.into(),
                },
                tokens: matrix_sdk::SessionTokens { access_token: format!("tok_otk_{label}"), refresh_token: None },
            },
        };
        let client = Client::builder()
            .homeserver_url(mock_url)
            .sqlite_store(Path::new(&target_dir.to_str().unwrap()), None)
            .handle_refresh_tokens()
            .build()
            .await
            .expect("build must succeed offline (homeserver_url skips discovery)");
        client.restore_session(saved.session).await.expect("restore_session must succeed");
        (client, target_dir)
    }

    async fn sync_round(client: &Client) {
        tokio::time::timeout(
            Duration::from_secs(60),
            client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))),
        )
        .await
        .expect("sync round must finish within 60s offline")
        .expect("sync round must succeed against the mock");
    }

    fn wait_for_batch(state: &OtkServerState, baseline: usize) -> usize {
        // The upload is awaited inside refill_own_one_time_keys' own flush
        // sync; this poll loop only guards against surprise async ordering,
        // bounded so a wrong assumption fails fast instead of hanging.
        // OBSERVATION = a batch beyond `baseline`: the drain point. Any
        // pre-existing batch (the initial sync's) must NOT satisfy this —
        // that mistake made the heal assertion pass on a neutralized
        // refill (red flip measured 29.11: 2 passed with the stubs in).
        for _ in 0..50 {
            let batches = state.uploaded_batches();
            if batches.len() > baseline {
                return batches[baseline];
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        panic!(
            "no NEW keys/upload carrying one-time keys arrived beyond baseline {baseline} \
             (uploads: {:?})",
            state.uploads()
        );
    }

    /// The spec-source proof: a server that DOES report the count (as the
    /// spec requires an empty-body `/keys/upload` to) heals the drained pool
    /// through `set_one_time_key_counts` alone.
    #[tokio::test]
    async fn otk_pool_refills_from_server_count() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let mock_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let sync_body: std::sync::Arc<str> =
            serde_json::json!({"next_batch": "s_otk_counts", "rooms": {"join": {}}}).to_string().into();
        let state = OtkServerState::new(false);
        let _server = tokio::spawn(serve_forever(listener, state.clone(), sync_body));

        let (client, dir) = otk_test_client("counts", "@otk_probe_a:localhost", "OTKDEV_A", &mock_url).await;

        // Initial sync: the brand-new machine uploads device keys + a full
        // one-time-key batch; the (non-silent) response reports the pool, so
        // the machine's own bookkeeping is exactly like a healthy client's.
        sync_round(&client).await;
        let initial = state.uploaded_batches();
        assert!(initial.iter().any(|n| *n >= 10), "initial sync must upload a one-time-key batch, got {initial:?}");
        assert_eq!(state.pool.load(Ordering::SeqCst) as usize, initial.iter().sum::<usize>());

        // Server-side drain (what ~50 claims over the stand's runs did to the
        // real devices). The client is told nothing: no sync counts here.
        state.pool.store(0, Ordering::SeqCst);
        let batches_before = state.uploaded_batches().len();
        for _ in 0..3 {
            sync_round(&client).await;
        }
        assert_eq!(
            state.uploaded_batches().len(),
            batches_before,
            "drained pool must stay dead on plain sync rounds"
        );

        // The heal: the refill polls the count (0), feeds the machine, which
        // regenerates, and the batch must go out in the same call.
        tokio::time::timeout(Duration::from_secs(60), refill_own_one_time_keys(&client))
            .await
            .expect("refill must finish within 60s offline");
        let healed = wait_for_batch(&state, batches_before);
        assert!(healed >= 10, "heal must upload a real one-time-key batch, got size {healed}");

        // Bounded: a healthy count now (the mock reports the refilled pool),
        // so follow-up rounds must NOT keep uploading — the server pool may
        // not grow one batch per round. (Only real batches count here: every
        // refill call also fires one empty-body poll upload, which is the
        // count probe itself, not a pool refill.)
        let batches_after_heal = state.uploaded_batches().len();
        sync_round(&client).await;
        tokio::time::timeout(Duration::from_secs(60), refill_own_one_time_keys(&client))
            .await
            .expect("second refill must finish within 60s offline");
        assert_eq!(
            state.uploaded_batches().len(),
            batches_after_heal,
            "after healing, no further uploads may fire (counts healthy again)"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The measured last-resort proof: a server that answers the count
    /// FIELD but always EMPTY (this project's own stand, 29.11) heals
    /// through `stage_one_time_key_batch`, exactly one batch per
    /// throttle window.
    #[tokio::test]
    async fn otk_pool_refills_when_server_reports_nothing() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let mock_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let sync_body: std::sync::Arc<str> =
            serde_json::json!({"next_batch": "s_otk_silent", "rooms": {"join": {}}}).to_string().into();
        let state = OtkServerState::new(true);
        let _server = tokio::spawn(serve_forever(listener, state.clone(), sync_body));

        let (client, dir) = otk_test_client("silent", "@otk_probe_b:localhost", "OTKDEV_B", &mock_url).await;

        sync_round(&client).await;
        let initial = state.uploaded_batches();
        assert!(initial.iter().any(|n| *n >= 10), "initial sync must upload a one-time-key batch, got {initial:?}");

        state.pool.store(0, Ordering::SeqCst);
        let batches_before = state.uploaded_batches().len();
        for _ in 0..3 {
            sync_round(&client).await;
        }
        assert_eq!(
            state.uploaded_batches().len(),
            batches_before,
            "drained pool must stay dead on plain sync rounds"
        );

        tokio::time::timeout(Duration::from_secs(60), refill_own_one_time_keys(&client))
            .await
            .expect("refill must finish within 60s offline");
        let healed = wait_for_batch(&state, batches_before);
        assert!(healed >= 10, "heal must upload a real one-time-key batch, got size {healed}");

        // Bounded by the throttle: a second refill inside the same hour must
        // not stage another batch (the silent server cannot be probed into
        // unbounded pool growth). (Only real batches count here: every refill
        // call also fires one empty-body poll upload — the count probe —
        // which is not a pool refill.)
        let batches_after_heal = state.uploaded_batches().len();
        tokio::time::timeout(Duration::from_secs(60), refill_own_one_time_keys(&client))
            .await
            .expect("second refill must finish within 60s offline");
        sync_round(&client).await;
        assert_eq!(
            state.uploaded_batches().len(),
            batches_after_heal,
            "throttled refill must not stage a second batch within the window"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

    /// The refill's key upload must not run its own `/sync`: the response of
    /// such a sync is dropped by the caller, and the loop's next round then
    /// gets "the same sync response twice" (empty) - the room events and
    /// to-device room keys it carried never reach the app. Seen on the
    /// Windows stand: a message from the other side arrived in the refill's
    /// 2 s sync and the open chat never showed it.
    #[tokio::test]
    async fn otk_refill_flush_does_not_consume_a_sync_response() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let mock_url = format!("http://{}", listener.local_addr().expect("local_addr"));
        let sync_body: std::sync::Arc<str> =
            serde_json::json!({"next_batch": "s_otk_nosync", "rooms": {"join": {}}}).to_string().into();
        let state = OtkServerState::new(false);
        let _server = tokio::spawn(serve_forever(listener, state.clone(), sync_body));

        let (client, dir) = otk_test_client("nosync", "@otk_probe_c:localhost", "OTKDEV_C", &mock_url).await;
        sync_round(&client).await;
        state.pool.store(0, Ordering::SeqCst);
        let batches_before = state.uploaded_batches().len();
        let syncs_before = state.sync_hits.load(Ordering::SeqCst);

        tokio::time::timeout(Duration::from_secs(60), refill_own_one_time_keys(&client))
            .await
            .expect("refill must finish within 60s offline");
        let healed = wait_for_batch(&state, batches_before);
        assert!(healed >= 10, "heal must still upload a real one-time-key batch, got size {healed}");
        assert_eq!(
            state.sync_hits.load(Ordering::SeqCst),
            syncs_before,
            "the refill must send its keys without calling /sync (its response would be thrown away)"
        );

        let _ = std::fs::remove_dir_all(&dir);
    }

}


#[cfg(test)]
mod recipient_requery_tests {
    use super::*;

    #[test]
    fn recipient_query_due_decides_by_ttl() {
        let t0 = std::time::Instant::now();
        let ttl = Duration::from_secs(60);
        assert!(recipient_query_due(None, t0, ttl));
        assert!(!recipient_query_due(Some(t0), t0 + Duration::from_secs(59), ttl));
        assert!(recipient_query_due(Some(t0), t0 + Duration::from_secs(60), ttl));
        assert!(recipient_query_due(Some(t0), t0 + Duration::from_secs(3600), ttl));
    }

    #[test]
    fn refresh_budget_is_short_and_below_ttl() {
        assert!(RECIPIENT_REFRESH_BUDGET <= Duration::from_secs(10));
        assert!(RECIPIENT_REFRESH_BUDGET < RECIPIENT_QUERY_TTL);
    }

    #[test]
    fn mark_recipient_stale_forces_requery() {
        let u = "@stale_probe:example.invalid";
        let now = std::time::Instant::now();
        let st = AccountState::shared();
        st.recipient_last_query.lock().unwrap().insert(u.to_string(), now);
        let last = || st.recipient_last_query.lock().unwrap().get(u).copied();
        assert!(!recipient_query_due(last(), now, RECIPIENT_QUERY_TTL));
        mark_recipient_stale(&st, u);
        assert!(recipient_query_due(last(), now, RECIPIENT_QUERY_TTL));
    }
}

#[cfg(test)]
mod revoked_token_tests {
    use super::*;
    use matrix_sdk::{SessionMeta, SessionTokens};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    /// Answers EVERY request with the revoked-token 401 the real server sends.
    async fn serve_revoked(listener: tokio::net::TcpListener) {
        loop {
            let Ok((mut s, _)) = listener.accept().await else { return };
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                loop {
                    match s.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(_) => {} }
                    let body = r#"{"errcode":"M_UNKNOWN_TOKEN","error":"Unknown token","soft_logout":false}"#;
                    let resp = format!(
                        "HTTP/1.1 401 Unauthorized\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n{}",
                        body.len(), body
                    );
                    if s.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    /// Runs one /sync against a server that revokes the token and returns
    /// (sync loop would break, session listener would flag).
    async fn probe(refresh_token: Option<&str>, tag: &str) -> (bool, bool) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let server = tokio::spawn(serve_revoked(listener));
        // Per-process dir: a fixed name let two concurrent `cargo test` runs
        // (other agents/CI jobs on one host) delete each other's sqlite store.
        let dir = std::env::temp_dir().join(format!("bc_revoked_{}_{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = Client::builder()
            .homeserver_url(&url)
            .sqlite_store(&dir, None)
            .handle_refresh_tokens()
            // The mock listens on 127.0.0.1; a proxy taken from http_proxy /
            // https_proxy in the environment would swallow the request.
            .http_client(reqwest::Client::builder().no_proxy().build().unwrap())
            .build().await.unwrap();
        client.restore_session(matrix_sdk::authentication::matrix::MatrixSession {
            meta: SessionMeta {
                user_id: UserId::parse("@a:localhost").unwrap(),
                device_id: "D".into(),
            },
            tokens: SessionTokens {
                access_token: "revoked".into(),
                refresh_token: refresh_token.map(str::to_owned),
            },
        }).await.unwrap();
        let mut rx = client.subscribe_to_session_changes();
        let res = tokio::time::timeout(
            std::time::Duration::from_secs(40),
            client.sync_once(SyncSettings::default()),
        ).await.expect("sync_once timed out");
        let err = res.expect_err("revoked token must fail the sync");
        server.abort();
        let _ = std::fs::remove_dir_all(&dir);
        let loop_breaks = error_kind_ends_session(err.client_api_error_kind());
        // The channel is a bounded broadcast and several concurrent requests
        // each broadcast UnknownToken, so under load the first recv()
        // reports `Lagged(n)` (n overwritten entries) instead of a change; a
        // single try_recv() read that as "not flagged". Like the app's own
        // session listener, skip Lagged and read on. The bound is a hang
        // guard, and the loop stops at the first changes that decides.
        let listener_flags = {
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(30);
            let mut flagged = false;
            loop {
                // When the sync loop's own check already ends the session
                // nothing needs awaiting: only drain what is queued.
                let left = if loop_breaks {
                    std::time::Duration::ZERO
                } else {
                    deadline.saturating_duration_since(std::time::Instant::now())
                };
                match tokio::time::timeout(left, rx.recv()).await {
                    Ok(Ok(change)) => { if session_change_ends_session(&change) { flagged = true; break; } }
                    Ok(Err(tokio::sync::broadcast::error::RecvError::Lagged(_))) => continue,
                    // closed or timed out
                    _ => break,
                }
            }
            flagged
        };
        eprintln!("probe {tag}: err={err} loop_breaks={loop_breaks} listener_flags={listener_flags}");
        (loop_breaks, listener_flags)
    }

    #[tokio::test]
    async fn revoked_token_without_refresh_token_ends_session() {
        let (a, b) = probe(None, "norefresh").await;
        // Behavioral property, not no-crash: a server logout of a
        // session without a refresh token must end the core session
        // both ways it can be observed — the sync error kind ends
        // the session (a) and the session-change broadcast flags it
        // (b). `a || b` passed even when the broadcast never fired.
        assert!(a, "revoked token without refresh: sync error kind must end the session");
        assert!(b, "server logout must broadcast the session-ended change");
    }

    #[tokio::test]
    async fn revoked_token_with_refresh_token_ends_session() {
        let (a, b) = probe(Some("rt"), "refresh").await;
        assert!(a || b);
    }
}

#[cfg(test)]
mod null_handle_tests {
    use super::*;

    /// Dart holds a null handle between creating a backend and its init
    /// finishing; an export called then must answer its error value, not
    /// dereference the null pointer (a segfault takes the app down).
    #[test]
    fn exports_answer_error_value_on_null_handle() {
        let null_mut: *mut BareChatClient = std::ptr::null_mut();
        let null_const: *const BareChatClient = std::ptr::null();
        assert_eq!(barechat_is_logged_in(null_const), -1);
        assert_eq!(barechat_session_ended(null_const), -1);
        for p in [
            barechat_get_rooms(null_const),
            barechat_send_message(null_mut, std::ptr::null(), std::ptr::null()),
        ] {
            assert!(!p.is_null());
            let text = unsafe { std::ffi::CStr::from_ptr(p) }.to_str().unwrap().to_owned();
            assert!(text.contains("null client handle"), "{text}");
            barechat_free_string(p);
        }
    }
}

#[cfg(test)]
mod unread_preview_filter_tests {
    use super::*;
    use serde_json::json;

    fn msg(id: &str, sender: &str, mt: &str) -> serde_json::Value {
        json!({"id": id, "sender_id": sender, "event_type": "m.room.message",
               "message_type": mt, "body": id, "redacted": false,
               "content": {"msgtype": mt, "body": id}})
    }
    fn edit(id: &str, sender: &str, target: &str, new_body: &str) -> serde_json::Value {
        json!({"id": id, "sender_id": sender, "event_type": "m.room.message",
               "message_type": "m.text", "body": format!("* {new_body}"), "redacted": false,
               "content": {"msgtype": "m.text", "body": format!("* {new_body}"),
                 "m.new_content": {"msgtype": "m.text", "body": new_body},
                 "m.relates_to": {"rel_type": "m.replace", "event_id": target}}})
    }

    #[test]
    fn unread_counts_normal_message() {
        assert_eq!(count_unread_from_events(&[msg("$a", "@b:x", "m.text")], "@me:x", None), 1);
    }
    #[test]
    fn unread_skips_notice() {
        assert_eq!(count_unread_from_events(&[msg("$a", "@b:x", "m.notice")], "@me:x", None), 0);
    }
    #[test]
    fn unread_skips_edit_reaction_redaction_and_own() {
        let ev = vec![
            edit("$e", "@b:x", "$a", "new"),
            json!({"id": "$r", "sender_id": "@b:x", "event_type": "m.reaction", "content": {}}),
            json!({"id": "$d", "sender_id": "@b:x", "event_type": "m.room.redaction", "content": {}}),
            msg("$m", "@me:x", "m.text"),
        ];
        assert_eq!(count_unread_from_events(&ev, "@me:x", None), 0);
    }
    #[test]
    fn unread_counts_encrypted_and_sticker() {
        let ev = vec![
            json!({"id": "$1", "sender_id": "@b:x", "event_type": "m.room.encrypted"}),
            json!({"id": "$2", "sender_id": "@b:x", "event_type": "m.sticker"}),
        ];
        assert_eq!(count_unread_from_events(&ev, "@me:x", None), 2);
    }
    fn with_ts(mut e: serde_json::Value, ts: u64) -> serde_json::Value {
        e["origin_server_ts"] = json!(ts);
        e
    }
    #[test]
    fn preview_edit_of_last_message_shows_edited_text() {
        let ev = vec![msg("$a", "@b:x", "m.text"), edit("$e", "@b:x", "$a", "new")];
        let p = preview_event_value(&preview_event_from_delta(&ev).unwrap());
        assert_eq!(p["id"], "$a");
        assert_eq!(p["sender_id"], "@b:x");
        assert_eq!(p["body"], "new");
    }
    #[test]
    fn preview_latest_edit_of_last_message_wins() {
        let ev = vec![
            with_ts(msg("$a", "@b:x", "m.text"), 1),
            with_ts(edit("$e2", "@b:x", "$a", "second"), 3),
            with_ts(edit("$e1", "@b:x", "$a", "first"), 2),
        ];
        let p = preview_event_from_delta(&ev).unwrap();
        assert_eq!(p["id"], "$a");
        assert_eq!(p["body"], "second");
    }
    #[test]
    fn preview_edit_of_older_message_does_not_change_preview() {
        let ev = vec![
            msg("$a", "@b:x", "m.text"),
            msg("$b", "@b:x", "m.text"),
            edit("$e", "@b:x", "$a", "new"),
        ];
        let p = preview_event_from_delta(&ev).unwrap();
        assert_eq!(p["id"], "$b");
        assert_eq!(p["body"], "$b");
    }
    #[test]
    fn preview_edit_from_another_sender_is_ignored() {
        let ev = vec![msg("$a", "@b:x", "m.text"), edit("$e", "@c:x", "$a", "hijack")];
        let p = preview_event_from_delta(&ev).unwrap();
        assert_eq!(p["id"], "$a");
        assert_eq!(p["body"], "$a");
    }
    #[test]
    fn preview_reaction_after_edited_message_shows_edited_text() {
        let ev = vec![
            msg("$a", "@b:x", "m.text"),
            edit("$e", "@b:x", "$a", "new"),
            json!({"id": "$r", "sender_id": "@c:x", "event_type": "m.reaction",
                   "content": {"m.relates_to": {"rel_type": "m.annotation", "event_id": "$a", "key": "x"}}}),
        ];
        let p = preview_event_from_delta(&ev).unwrap();
        assert_eq!(p["id"], "$a");
        assert_eq!(p["body"], "new");
    }
    #[test]
    fn preview_only_edit_uses_new_content_without_star() {
        let ev = vec![edit("$e", "@b:x", "$a", "new text")];
        let p = preview_event_from_delta(&ev).unwrap();
        assert_eq!(p["id"], "$e");
        assert_eq!(preview_event_value(&p)["body"], "new text");
    }
    #[test]
    fn preview_plain_message_unchanged() {
        let ev = vec![msg("$a", "@b:x", "m.text")];
        assert_eq!(preview_event_value(&preview_event_from_delta(&ev).unwrap())["body"], "$a");
    }
}
