// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! REQ-CHAT-089 / REQ-CHAT-090: the sync loop does not spin on a server that repeats the
//! same pending invite in every /sync answer.

use super::*;
use matrix_sdk::sync::{JoinedRoomUpdate, SyncResponse};
use std::time::Duration;

fn resp() -> SyncResponse {
    SyncResponse {
        next_batch: "s1".to_owned(),
        rooms: Default::default(),
        presence: Vec::new(),
        account_data: Vec::new(),
        to_device: Vec::new(),
        notifications: Default::default(),
    }
}

fn invite_update(inviter: &str) -> matrix_sdk::sync::InvitedRoomUpdate {
    let mut upd = matrix_sdk::sync::InvitedRoomUpdate::default();
    let raw = serde_json::from_value(serde_json::json!({
        "type": "m.room.member", "state_key": "@alice:localhost", "sender": inviter,
        "content": {"membership": "invite"},
    }))
    .unwrap();
    upd.invite_state.events.push(raw);
    upd
}

fn invite_only(inviter: &str) -> SyncResponse {
    let mut r = resp();
    r.rooms.invited.insert(matrix_sdk::ruma::room_id!("!inv:localhost").to_owned(), invite_update(inviter));
    r
}

#[test]
fn identical_invite_only_rounds_are_echoes() {
    let a = invite_echo_fingerprint(&invite_only("@bob:localhost"));
    let b = invite_echo_fingerprint(&invite_only("@bob:localhost"));
    assert!(a.is_some());
    let first = echo_step(EchoState::default(), a);
    assert_eq!(first.count, 0, "the first sight of an invite is news, not an echo");
    let second = echo_step(first, b);
    assert_eq!(second.count, 1);
    assert_eq!(echo_step(second, b).count, 2);
}

#[test]
fn changed_stripped_state_is_not_an_echo() {
    let a = invite_echo_fingerprint(&invite_only("@bob:localhost"));
    let b = invite_echo_fingerprint(&invite_only("@carol:localhost"));
    assert_ne!(a, b);
    let s = echo_step(EchoState::default(), a);
    let s = echo_step(s, a);
    assert_eq!(s.count, 1);
    assert_eq!(echo_step(s, b).count, 0, "an invite whose stripped state changed resets");
}

#[test]
fn invite_with_any_other_section_is_not_an_echo() {
    let mut with_join = invite_only("@bob:localhost");
    with_join.rooms.joined.insert(matrix_sdk::ruma::room_id!("!j:localhost").to_owned(), JoinedRoomUpdate::default());
    assert_eq!(invite_echo_fingerprint(&with_join), None);

    let mut with_left = invite_only("@bob:localhost");
    with_left.rooms.left.insert(matrix_sdk::ruma::room_id!("!l:localhost").to_owned(), Default::default());
    assert_eq!(invite_echo_fingerprint(&with_left), None);

    let mut with_pres = invite_only("@bob:localhost");
    with_pres.presence.push(serde_json::from_str(r#"{"type":"m.presence","sender":"@b:localhost","content":{"presence":"online"}}"#).unwrap());
    assert_eq!(invite_echo_fingerprint(&with_pres), None);

    let mut with_acct = invite_only("@bob:localhost");
    with_acct.account_data.push(serde_json::from_str(r#"{"type":"m.push_rules","content":{}}"#).unwrap());
    assert_eq!(invite_echo_fingerprint(&with_acct), None);
}

#[test]
fn empty_response_is_not_an_echo_and_resets() {
    assert_eq!(invite_echo_fingerprint(&resp()), None, "a plain empty long-poll timeout is normal");
    let a = invite_echo_fingerprint(&invite_only("@bob:localhost"));
    let s = echo_step(echo_step(EchoState::default(), a), a);
    assert_eq!(s.count, 1);
    assert_eq!(echo_step(s, None), EchoState { count: 0, fp: None });
}

#[test]
fn pace_schedule_is_0_0_then_flat_5() {
    let secs: Vec<u64> = (0..9).map(|n| echo_pace_delay(n).as_secs()).collect();
    assert_eq!(secs, vec![0, 0, 5, 5, 5, 5, 5, 5, 5]);
    assert_eq!(echo_pace_delay(u32::MAX).as_secs(), 5);
}

#[test]
fn early_empty_round_is_an_echo_full_long_poll_is_not() {
    assert_eq!(round_echo_fingerprint(&resp(), Duration::from_millis(100)), Some(EARLY_EMPTY_FINGERPRINT));
    assert_eq!(round_echo_fingerprint(&resp(), Duration::from_secs(20)), None);
    assert_eq!(round_echo_fingerprint(&resp(), SYNC_LONG_POLL), None);
    let mut with_join = resp();
    with_join.rooms.joined.insert(matrix_sdk::ruma::room_id!("!j:localhost").to_owned(), JoinedRoomUpdate::default());
    assert_eq!(round_echo_fingerprint(&with_join, Duration::from_millis(100)), None);
}

#[test]
fn three_early_empties_are_paced_0_0_5() {
    let fp = round_echo_fingerprint(&resp(), Duration::from_millis(50));
    let mut s = EchoState::default();
    let mut delays = Vec::new();
    for _ in 0..3 {
        s = echo_step(s, fp);
        delays.push(echo_pace_delay(s.count).as_secs());
    }
    assert_eq!(delays, vec![0, 0, 5]);
}

#[test]
fn early_empty_then_invite_echo_resets_and_slow_empty_resets() {
    let e = round_echo_fingerprint(&resp(), Duration::from_millis(50));
    let i = round_echo_fingerprint(&invite_only("@bob:localhost"), Duration::from_millis(50));
    assert_ne!(e, i);
    let s = echo_step(echo_step(EchoState::default(), e), e);
    assert_eq!(s.count, 1);
    assert_eq!(echo_step(s, i).count, 0);
    let slow = round_echo_fingerprint(&resp(), Duration::from_secs(25));
    assert_eq!(echo_step(s, slow).count, 0);
}

#[test]
fn echo_rounds_publish_only_as_a_heartbeat() {
    assert!(echo_publishes(false, Duration::ZERO));
    assert!(echo_publishes(false, Duration::from_secs(100)));
    assert!(!echo_publishes(true, Duration::from_secs(3)));
    assert!(echo_publishes(true, Duration::from_secs(25)));
}

mod loop_tests {
    use super::*;
    use std::ffi::{CStr, CString};
    use std::sync::atomic::{AtomicUsize, Ordering as AO};
    use std::sync::Arc;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Answers every /sync at once with the same pending invite (a fresh
    /// next_batch each time), everything else with a versions document.
    async fn serve(listener: TcpListener, syncs: Arc<AtomicUsize>, empty: bool, stamps: Arc<std::sync::Mutex<Vec<std::time::Instant>>>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let syncs = syncs.clone();
            let stamps = stamps.clone();
            tokio::spawn(async move {
                let mut pending: Vec<u8> = Vec::new();
                let mut buf = vec![0u8; 8192];
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    };
                    let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let clen: usize = head.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    }
                    pending.drain(..header_end + clen);
                    let path = head.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("");
                    let out = if path.contains("/sync") {
                        let n = syncs.fetch_add(1, AO::SeqCst) + 1;
                        stamps.lock().unwrap().push(std::time::Instant::now());
                        if empty {
                            serde_json::json!({"next_batch": format!("s{n}")}).to_string()
                        } else { serde_json::json!({
                            "next_batch": format!("s{n}"),
                            "rooms": {"invite": {"!inv:localhost": {"invite_state": {"events": [{
                                "type": "m.room.member", "state_key": "@alice:localhost",
                                "sender": "@bob:localhost", "content": {"membership": "invite"},
                            }]}}}},
                        }).to_string() }
                    } else if path.contains("/keys/upload") {
                        "{\"one_time_key_counts\":{}}".to_owned()
                    } else {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_owned()
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{}",
                        out.len(), out
                    );
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn repeated_invite_answers_are_paced_and_publish_once() {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let syncs = Arc::new(AtomicUsize::new(0));
        let server = tokio::spawn(serve(listener, syncs.clone(), false, Default::default()));

        let store = std::env::temp_dir().join(format!(
            "bc_sync_echo_{}",
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir_all(&store).unwrap();
        let store_s = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: "ECHODEV".into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_echo".to_owned(), refresh_token: None },
        };
        save_session(&store_s, &hs_url, &session, None);
        let s2 = store_s.clone();
        let handle = tokio::task::spawn_blocking(move || {
            let db = CString::new(s2).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(handle != 0, "barechat_init must succeed");
        let rc = tokio::task::spawn_blocking(move || {
            barechat_sync_start(handle as *mut BareChatClient, std::ptr::null())
        }).await.unwrap();
        assert_eq!(rc, 0);

        // Drain the payload slot once a second, as Dart does.
        let mut payloads = 0usize;
        for _ in 0..12 {
            tokio::time::sleep(Duration::from_secs(1)).await;
            let got = unsafe {
                let ptr = barechat_sync_poll(handle as *mut BareChatClient);
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            // Only payloads that carry a room count as the invite reaching
            // Dart; a heartbeat carries next_batch and no rooms.
            let v: serde_json::Value = serde_json::from_str(&got).unwrap_or_default();
            if v.get("rooms").and_then(|r| r.as_array()).map_or(false, |r| !r.is_empty()) { payloads += 1; }
        }
        let n = syncs.load(AO::SeqCst);
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(handle as *mut BareChatClient)).await;
        server.abort();
        let _ = std::fs::remove_dir_all(&store);

        assert!(n <= 6, "{n} /sync requests in 12 s against a server that repeats one invite");
        assert!(n >= 3, "the loop must keep syncing, only slower (got {n})");
        assert_eq!(payloads, 1, "the repeated invite must reach Dart once, not every round");
    }

    /// Answers every /sync at once with the same joined room whose whole
    /// update is one repeated read receipt (an echoing server).
    async fn serve_receipt_echo(listener: TcpListener, syncs: Arc<AtomicUsize>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let c2 = syncs.clone();
            tokio::spawn(async move {
                let mut pending: Vec<u8> = Vec::new();
                let mut buf = vec![0u8; 8192];
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(k) => pending.extend_from_slice(&buf[..k]),
                        }
                    };
                    let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let clen: usize = head.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(k) => pending.extend_from_slice(&buf[..k]),
                        }
                    }
                    pending.drain(..header_end + clen);
                    let path = head.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("");
                    let out = if path.contains("/sync") {
                        let k = c2.fetch_add(1, AO::SeqCst) + 1;
                        serde_json::json!({
                            "next_batch": format!("s{k}"),
                            "rooms": {"join": {"!r:localhost": {"ephemeral": {"events": [{
                                "type": "m.receipt",
                                "content": {"$seen:localhost": {"m.read": {"@bob:localhost": {"ts": 1000 + k}}}},
                            }]}}}},
                        }).to_string()
                    } else if path.contains("/keys/upload") {
                        "{\"one_time_key_counts\":{}}".to_owned()
                    } else {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_owned()
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{}",
                        out.len(), out
                    );
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    /// An event the SDK redecrypted (its key landed late) waits in the core's
    /// buffer for the next rebuild of its room. Against a server that keeps
    /// repeating a receipt, every round after the second is an echo round that
    /// does not rebuild the room: the event must still reach Dart.
    #[tokio::test(flavor = "multi_thread")]
    async fn redecrypted_event_is_delivered_while_receipt_echo_rounds_run() {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let syncs = Arc::new(AtomicUsize::new(0));
        let server = tokio::spawn(serve_receipt_echo(listener, syncs.clone()));

        let store = std::env::temp_dir().join(format!(
            "bc_sync_echo_redecrypt_{}",
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir_all(&store).unwrap();
        let store_s = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: "ECHODEV".into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_echo".to_owned(), refresh_token: None },
        };
        save_session(&store_s, &hs_url, &session, None);
        let s2 = store_s.clone();
        let handle = tokio::task::spawn_blocking(move || {
            let db = CString::new(s2).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(handle != 0, "barechat_init must succeed");
        let rc = tokio::task::spawn_blocking(move || {
            barechat_sync_start(handle as *mut BareChatClient, std::ptr::null())
        }).await.unwrap();
        assert_eq!(rc, 0);

        let poll = move || unsafe {
            let ptr = barechat_sync_poll(handle as *mut BareChatClient);
            let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
            barechat_free_string(ptr);
            serde_json::from_str::<serde_json::Value>(&s).unwrap_or_default()
        };
        // Let the loop settle into echo rounds: round 1 rebuilds, round 2 is the
        // first echo, from round 3 on the loop is paced. Wait for the third
        // request itself, draining the slot as Dart does.
        let settle = std::time::Instant::now();
        while syncs.load(AO::SeqCst) < 3 {
            assert!(settle.elapsed() < Duration::from_secs(120), "the loop never made 3 /sync requests");
            tokio::time::sleep(Duration::from_millis(50)).await;
            let _ = poll();
        }
        unsafe { &*(handle as *const BareChatClient) }.redecrypted.lock().unwrap().push((
            "!r:localhost".to_owned(),
            serde_json::json!({"event_id": "$late:localhost", "event_type": "m.room.message",
                "sender": "@bob:localhost", "body": "late"}),
        ));
        // Wait for the event itself. The deadline is only a hang guard: the
        // event is delivered by the first rebuild round after the queue, one
        // pace period (5 s) plus the round's own time, however slow the host.
        let mut delivered = false;
        let waiting = std::time::Instant::now();
        while !delivered && waiting.elapsed() < Duration::from_secs(120) {
            tokio::time::sleep(Duration::from_millis(50)).await;
            let v = poll();
            delivered |= v.get("rooms").and_then(|r| r.as_array()).map_or(false, |rs| rs.iter().any(|r| {
                r["new_events"].as_array().map_or(false, |ev| ev.iter().any(|e| e["event_id"] == "$late:localhost"))
            }));
        }
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(handle as *mut BareChatClient)).await;
        server.abort();
        let _ = std::fs::remove_dir_all(&store);
        assert!(delivered, "a redecrypted event queued during receipt echo rounds never reached Dart (waited 120 s as a hang guard)");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn early_empty_answers_are_paced_and_heartbeat_publishes() {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let syncs = Arc::new(AtomicUsize::new(0));
        let stamps: Arc<std::sync::Mutex<Vec<std::time::Instant>>> = Default::default();
        let server = tokio::spawn(serve(listener, syncs.clone(), true, stamps.clone()));

        let store = std::env::temp_dir().join(format!(
            "bc_sync_early_empty_{}",
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir_all(&store).unwrap();
        let store_s = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: "ECHODEV".into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_echo".to_owned(), refresh_token: None },
        };
        save_session(&store_s, &hs_url, &session, None);
        let s2 = store_s.clone();
        let handle = tokio::task::spawn_blocking(move || {
            let db = CString::new(s2).unwrap();
            barechat_init(db.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(handle != 0, "barechat_init must succeed");
        let rc = tokio::task::spawn_blocking(move || {
            barechat_sync_start(handle as *mut BareChatClient, std::ptr::null())
        }).await.unwrap();
        assert_eq!(rc, 0);

        // Drain the payload slot as Dart does, until what the test checks has
        // happened: at least 2 published payloads (the first round's and a
        // heartbeat) and 6 /sync requests seen by the server. The deadline is
        // only a hang guard.
        let mut payloads = 0usize;
        let waiting = std::time::Instant::now();
        while (payloads < 2 || syncs.load(AO::SeqCst) < 6) && waiting.elapsed() < Duration::from_secs(120) {
            tokio::time::sleep(Duration::from_millis(100)).await;
            let got = unsafe {
                let ptr = barechat_sync_poll(handle as *mut BareChatClient);
                let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
                barechat_free_string(ptr);
                s
            };
            let v: serde_json::Value = serde_json::from_str(&got).unwrap_or_default();
            if v.get("next_batch").is_some() { payloads += 1; }
        }
        let n = syncs.load(AO::SeqCst);
        let stamps = stamps.lock().unwrap().clone();
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(handle as *mut BareChatClient)).await;
        server.abort();
        let _ = std::fs::remove_dir_all(&store);

        assert!(payloads >= 2, "echo rounds must still publish next_batch heartbeats (got {payloads})");
        assert!(n >= 6, "the loop must keep syncing, only slower (got {n})");
        // Pacing, measured on the requests themselves: requests 1-3 may follow
        // at once, but every request after the third is made at least one pace
        // period (5 s) after the previous one. A slow host only lengthens the
        // gaps, so this lower bound does not depend on load.
        let gaps: Vec<Duration> = stamps.windows(2).map(|w| w[1] - w[0]).collect();
        for (i, g) in gaps.iter().enumerate().skip(2) {
            assert!(*g >= Duration::from_millis(4900), "gap before /sync request {} was {g:?}, not paced; all gaps {gaps:?}", i + 2);
        }
        eprintln!("EARLY_EMPTY_SYNC_REQUESTS={n} payloads={payloads}");
    }
}

// ---- the error text of a failed round, as logged ----

#[test]
fn error_log_text_strips_an_access_token_query_value() {
    // The token is assembled at run time so no token-shaped literal sits in the source.
    let secret = ["syt", "SECRETVALUE123"].join("_");
    let t = format!("error sending request for url (http://hs.example:8008/_matrix/client/v3/sync?timeout=30000&access_token={secret}&since=s5)");
    let out = sync_error_for_log(&t);
    assert!(!out.contains(&secret), "{out}");
    assert!(!out.contains("SECRETVALUE123"), "{out}");
    assert!(out.contains("/_matrix/client/v3/sync"), "the rest of the text stays: {out}");
}

#[test]
fn error_log_text_strips_a_bearer_value_and_is_one_line() {
    let out = sync_error_for_log("denied\nAuthorization: Bearer abc.def.ghi\r\nnext");
    assert!(!out.contains("abc.def.ghi"), "{out}");
    assert!(!out.contains('\n') && !out.contains('\r'), "{out:?}");
    assert!(out.contains("denied") && out.contains("next"), "{out}");
}

#[test]
fn error_log_text_is_cut_to_300_chars_and_a_cut_token_is_still_masked() {
    let long = format!("{}access_token={}", "x ".repeat(147), "A1b2".repeat(20));
    let out = sync_error_for_log(&long);
    assert!(out.chars().count() <= SYNC_ERROR_LOG_MAX_CHARS, "{}", out.chars().count());
    assert!(!out.contains("A1b2A1b2"), "token (cut or whole) must not appear: {out}");
    let plain = sync_error_for_log(&"err ".repeat(250));
    assert_eq!(plain.chars().count(), 300);
}

#[test]
fn error_log_suffix_names_the_kind_and_the_text() {
    use crate::sync_state::SyncErrorKind;
    assert_eq!(
        sync_error_log_suffix(SyncErrorKind::Server, "M_LIMIT_EXCEEDED"),
        " error_kind=server error=M_LIMIT_EXCEEDED"
    );
    assert!(sync_error_log_suffix(SyncErrorKind::Network, "x").starts_with(" error_kind=network "));
    assert!(sync_error_log_suffix(SyncErrorKind::Auth, "x").starts_with(" error_kind=auth "));
}

fn receipt_update(ts: u64, user: &str, event: &str) -> JoinedRoomUpdate {
    let mut upd = JoinedRoomUpdate::default();
    let raw = serde_json::from_value(serde_json::json!({
        "type": "m.receipt",
        "content": {event: {"m.read": {user: {"ts": ts}}}},
    }))
    .unwrap();
    upd.ephemeral.push(raw);
    upd
}

fn invites_and_receipts(ts: u64, user: &str, event: &str) -> SyncResponse {
    let mut r = invite_only("@bob:localhost");
    r.rooms.joined.insert(matrix_sdk::ruma::room_id!("!j:localhost").to_owned(), receipt_update(ts, user, event));
    r
}

#[test]
fn repeated_invites_with_same_receipts_are_echoes_whatever_the_timestamp() {
    let a = invite_echo_fingerprint(&invites_and_receipts(1, "@bob:localhost", "$e1"));
    let b = invite_echo_fingerprint(&invites_and_receipts(2, "@bob:localhost", "$e1"));
    assert!(a.is_some());
    assert_eq!(a, b, "the receipt timestamp is not news");
    let s = echo_step(EchoState::default(), a);
    assert_eq!(s.count, 0);
    assert_eq!(echo_step(s, b).count, 1);
}

#[test]
fn receipt_for_another_event_or_user_is_news() {
    let a = invite_echo_fingerprint(&invites_and_receipts(1, "@bob:localhost", "$e1"));
    assert_ne!(a, invite_echo_fingerprint(&invites_and_receipts(1, "@bob:localhost", "$e2")));
    assert_ne!(a, invite_echo_fingerprint(&invites_and_receipts(1, "@carol:localhost", "$e1")));
}

#[test]
fn joined_update_with_anything_but_receipts_is_not_an_echo() {
    let mut typing = invites_and_receipts(1, "@bob:localhost", "$e1");
    let room = matrix_sdk::ruma::room_id!("!j:localhost").to_owned();
    typing.rooms.joined.get_mut(&room).unwrap().ephemeral.push(
        serde_json::from_str(r#"{"type":"m.typing","content":{"user_ids":["@bob:localhost"]}}"#).unwrap(),
    );
    assert_eq!(invite_echo_fingerprint(&typing), None);

    let mut acct = invites_and_receipts(1, "@bob:localhost", "$e1");
    acct.rooms.joined.get_mut(&room).unwrap().account_data.push(
        serde_json::from_str(r#"{"type":"m.fully_read","content":{"event_id":"$e1"}}"#).unwrap(),
    );
    assert_eq!(invite_echo_fingerprint(&acct), None);

    let mut limited = invites_and_receipts(1, "@bob:localhost", "$e1");
    limited.rooms.joined.get_mut(&room).unwrap().timeline.limited = true;
    assert_eq!(invite_echo_fingerprint(&limited), None);
}
