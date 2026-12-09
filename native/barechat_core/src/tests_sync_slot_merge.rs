// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! REQ-CHAT-091: a sync round that finds the result slot unread merges its
//! payload into the older one, so the older round's new_events are not lost.

use super::*;
use serde_json::{json, Value};

fn ev(id: &str) -> Value {
    json!({"id": id, "event_type": "m.room.message", "body": id})
}

fn room(id: &str, events: Vec<Value>) -> Value {
    json!({"id": id, "new_events": events, "limited": false, "membership": "join"})
}

fn payload(nb: &str, rooms: Vec<Value>) -> String {
    json!({"next_batch": nb, "rooms": rooms}).to_string()
}

fn parse(s: &str) -> Value {
    serde_json::from_str(s).unwrap()
}

fn ids(room: &Value) -> Vec<String> {
    room["new_events"].as_array().unwrap().iter()
        .map(|e| e["id"].as_str().unwrap().to_owned()).collect()
}

fn find<'a>(p: &'a Value, id: &str) -> &'a Value {
    p["rooms"].as_array().unwrap().iter().find(|r| r["id"] == id).unwrap()
}

#[test]
fn older_event_survives_newer_payload_for_same_room() {
    let m = parse(&merge_sync_payload(
        &payload("s1", vec![room("!r", vec![ev("$1")])]),
        &payload("s2", vec![room("!r", vec![ev("$2")])]),
    ));
    assert_eq!(m["next_batch"], "s2");
    assert_eq!(ids(find(&m, "!r")), vec!["$1", "$2"]);
}

#[test]
fn only_older_room_survives_and_only_newer_room_is_appended() {
    let m = parse(&merge_sync_payload(
        &payload("s1", vec![room("!a", vec![ev("$1")])]),
        &payload("s2", vec![room("!b", vec![ev("$2")])]),
    ));
    assert_eq!(m["rooms"].as_array().unwrap().len(), 2);
    assert_eq!(ids(find(&m, "!a")), vec!["$1"]);
    assert_eq!(ids(find(&m, "!b")), vec!["$2"]);
}

#[test]
fn duplicate_event_id_appears_once() {
    let m = parse(&merge_sync_payload(
        &payload("s1", vec![room("!r", vec![ev("$1"), ev("$2")])]),
        &payload("s2", vec![room("!r", vec![ev("$2"), ev("$3")])]),
    ));
    assert_eq!(ids(find(&m, "!r")), vec!["$1", "$2", "$3"]);
}

#[test]
fn newer_limited_room_replaces() {
    let mut newer = room("!r", vec![ev("$2")]);
    newer["limited"] = json!(true);
    newer["prev_batch"] = json!("pb_new");
    let m = parse(&merge_sync_payload(
        &payload("s1", vec![room("!r", vec![ev("$1")])]),
        &payload("s2", vec![newer]),
    ));
    let r = find(&m, "!r");
    assert_eq!(ids(r), vec!["$2"]);
    assert_eq!(r["prev_batch"], "pb_new");
    assert_eq!(r["limited"], true);
}

#[test]
fn older_limited_is_kept_with_older_prev_batch() {
    let mut older = room("!r", vec![ev("$1")]);
    older["limited"] = json!(true);
    older["prev_batch"] = json!("pb_old");
    let mut newer = room("!r", vec![ev("$2")]);
    newer["prev_batch"] = json!("pb_new");
    let m = parse(&merge_sync_payload(&payload("s1", vec![older]), &payload("s2", vec![newer])));
    let r = find(&m, "!r");
    assert_eq!(ids(r), vec!["$1", "$2"]);
    assert_eq!(r["limited"], true);
    assert_eq!(r["prev_batch"], "pb_old");
}

#[test]
fn latest_event_follows_the_larger_time_and_ties_go_to_newer() {
    let mk = |t: u64, tag: &str| {
        let mut r = room("!r", vec![]);
        r["latest_event_time"] = json!(t);
        r["latest_event"] = json!(tag);
        r
    };
    let m = parse(&merge_sync_payload(&payload("s1", vec![mk(5, "old")]), &payload("s2", vec![mk(9, "new")])));
    assert_eq!(find(&m, "!r")["latest_event"], "new");
    assert_eq!(find(&m, "!r")["latest_event_time"], 9);
    let m = parse(&merge_sync_payload(&payload("s1", vec![mk(9, "old")]), &payload("s2", vec![mk(5, "new")])));
    assert_eq!(find(&m, "!r")["latest_event"], "old");
    let m = parse(&merge_sync_payload(&payload("s1", vec![mk(7, "old")]), &payload("s2", vec![mk(7, "new")])));
    assert_eq!(find(&m, "!r")["latest_event"], "new");
}

#[test]
fn top_level_keys_newer_wins_and_older_only_kept() {
    let m = parse(&merge_sync_payload(
        r#"{"next_batch":"s1","rooms":[],"a":1,"b":1}"#,
        r#"{"next_batch":"s2","rooms":[],"b":2}"#,
    ));
    assert_eq!(m["a"], 1);
    assert_eq!(m["b"], 2);
}

#[test]
fn garbage_input_returns_newer() {
    let good = payload("s2", vec![room("!r", vec![ev("$2")])]);
    assert_eq!(merge_sync_payload("not json", &good), good);
    assert_eq!(merge_sync_payload(&good, "{{{"), "{{{");
    assert_eq!(merge_sync_payload("[1]", &good), good);
}

mod loop_tests {
    use super::*;
    use std::ffi::{CStr, CString};
    use std::sync::atomic::{AtomicUsize, Ordering as AO};
    use std::sync::Arc;
    use std::time::Duration;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    fn joined(room: &str, ev_id: &str, n: usize) -> Value {
        json!({"next_batch": format!("s{n}"), "rooms": {"join": {room: {
            "state": {"events": [
                {"type": "m.room.create", "state_key": "", "sender": "@bob:localhost",
                 "event_id": format!("$create{room}"), "origin_server_ts": 1,
                 "content": {"room_version": "10"}},
                {"type": "m.room.member", "state_key": "@alice:localhost", "sender": "@alice:localhost",
                 "event_id": format!("$m{room}"), "origin_server_ts": 2,
                 "content": {"membership": "join"}}]},
            "timeline": {"events": [{"type": "m.room.message", "sender": "@bob:localhost",
                "event_id": ev_id, "origin_server_ts": 1000 + n as u64,
                "content": {"msgtype": "m.text", "body": "hello"}}], "limited": false}
        }}}})
    }

    /// Sync 1 delivers room R with event E1, every later sync delivers a
    /// message in another room R2 (a fresh event each time).
    async fn serve(listener: TcpListener, syncs: Arc<AtomicUsize>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let syncs = syncs.clone();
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
                        if n == 1 {
                            joined("!r:localhost", "$e1", n).to_string()
                        } else if n <= 4 {
                            joined("!r2:localhost", &format!("$x{n}"), n).to_string()
                        } else {
                            // Hold the long-poll like a real server.
                            tokio::time::sleep(Duration::from_secs(20)).await;
                            json!({"next_batch": format!("s{n}")}).to_string()
                        }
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
    async fn event_of_an_unread_round_survives_the_next_round() {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let syncs = Arc::new(AtomicUsize::new(0));
        let server = tokio::spawn(serve(listener, syncs.clone()));
        let store = std::env::temp_dir().join(format!(
            "bc_sync_merge_{}",
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()
        ));
        std::fs::create_dir_all(&store).unwrap();
        let store_s = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: "MERGEDEV".into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_merge".to_owned(), refresh_token: None },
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

        // The UI is stalled: nobody polls. The loop sends its third request
        // only after round 2 was written over the unread round 1 (the drain
        // wait holds each round back while the slot is unread), so wait for
        // that event itself, not for a wall-clock span: on a loaded host
        // init and round 1 alone can take longer than any fixed span. The
        // deadline only stops a hung loop; it is not a tolerance.
        let deadline = std::time::Instant::now() + Duration::from_secs(300);
        while syncs.load(AO::SeqCst) < 3 && std::time::Instant::now() < deadline {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let got = unsafe {
            let ptr = barechat_sync_poll(handle as *mut BareChatClient);
            let s = CStr::from_ptr(ptr).to_string_lossy().to_string();
            barechat_free_string(ptr);
            s
        };
        let n = syncs.load(AO::SeqCst);
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(handle as *mut BareChatClient)).await;
        server.abort();
        let _ = std::fs::remove_dir_all(&store);

        assert!(n >= 2, "the loop must have run a second round while the slot was unread (got {n})");
        let v: Value = serde_json::from_str(&got).unwrap_or_default();
        let rooms = v["rooms"].as_array().cloned().unwrap_or_default();
        let r = rooms.iter().find(|r| r["id"] == "!r:localhost")
            .unwrap_or_else(|| panic!("room R lost from the slot, payload: {got}"));
        assert!(ids(r).contains(&"$e1".to_owned()), "E1 lost from R's new_events: {got}");
    }
}
