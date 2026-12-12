// START_AI_HEADER
// MODULE: tests/sync_timeline_limit.rs
// PURPOSE: Verify that initial /sync respects room.timeline.limit from the
//          sync filter JSON, returns full snapshots when no filter is given,
//          and incremental sync does not duplicate events.
// DEPENDENCIES: matrix-hs binary (crate::matrix_hs_bin()), serde_json, std
// PUBLIC_API: sync_initial_respects_filter_limit
// END_AI_HEADER

//! Sync filter respect — loopback only; no cluster, no data reuse.

use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::process::{Child, Command, Stdio};
use std::time::{Duration, Instant};

fn free_port() -> u16 {
    TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port()
}

fn get(port: u16, path: &str, token: Option<&str>) -> Option<String> {
    let mut s = TcpStream::connect(("127.0.0.1", port)).ok()?;
    s.set_read_timeout(Some(Duration::from_secs(2))).ok()?;
    let mut req = format!("GET {path} HTTP/1.1\r\nHost: x\r\n");
    if let Some(t) = token {
        req.push_str(&format!("Authorization: Bearer {t}\r\n"));
    }
    req.push_str("Connection: close\r\n\r\n");
    s.write_all(req.as_bytes()).ok()?;
    let mut b = String::new();
    let _ = s.read_to_string(&mut b);
    Some(b)
}

fn post(port: u16, path: &str, body: &str, token: Option<&str>) -> Option<String> {
    let mut s = TcpStream::connect(("127.0.0.1", port)).ok()?;
    s.set_read_timeout(Some(Duration::from_secs(5))).ok()?;
    let mut req = format!(
        "POST {path} HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: {}\r\n",
        body.len()
    );
    if let Some(t) = token {
        req.push_str(&format!("Authorization: Bearer {t}\r\n"));
    }
    req.push_str("Connection: close\r\n\r\n");
    req.push_str(body);
    s.write_all(req.as_bytes()).ok()?;
    let mut b = String::new();
    let _ = s.read_to_string(&mut b);
    Some(b)
}

/// PUT helper (same as POST but with PUT method).
fn put(port: u16, path: &str, body: &str, token: Option<&str>) -> Option<String> {
    let mut s = TcpStream::connect(("127.0.0.1", port)).ok()?;
    s.set_read_timeout(Some(Duration::from_secs(5))).ok()?;
    let mut req = format!(
        "PUT {path} HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: {}\r\n",
        body.len()
    );
    if let Some(t) = token {
        req.push_str(&format!("Authorization: Bearer {t}\r\n"));
    }
    req.push_str("Connection: close\r\n\r\n");
    req.push_str(body);
    s.write_all(req.as_bytes()).ok()?;
    let mut b = String::new();
    let _ = s.read_to_string(&mut b);
    Some(b)
}

fn body_json(raw: &str) -> serde_json::Value {
    let body = raw.split("\r\n\r\n").nth(1).unwrap_or(raw);
    serde_json::from_str(body).unwrap_or(serde_json::Value::Null)
}

// register_user_token:start
//   purpose: One-time-token registration for a fresh user, returning the access token.
//   input:  port — loopback server port; username — localpart to register; token_file — path to token file.
//   output: access token String; panics with the raw HTTP status and body on any failed/missing field.
//   sideEffects: two POST /_matrix/client/v3/register requests over loopback; no data reuse.
// register_user_token:end
fn register_user_token(port: u16, username: &str, token_value: &str) -> String {
    let step1 = format!(r#"{{"username":"{username}","password":"pw"}}"#);
    let ch = post(port, "/_matrix/client/v3/register", &step1, None)
        .unwrap_or_else(|| panic!("register step1 {username}: no HTTP response (connect/post failed)"));
    let sess = body_json(&ch)["session"].as_str().map(str::to_string).unwrap_or_else(|| {
        panic!("register step1 {username}: no session in UIA challenge; raw HTTP response:\n{ch}")
    });
    let step2 = format!(
        r#"{{"username":"{username}","password":"pw","auth":{{"type":"m.login.registration_token","token":"{token_value}","session":"{sess}"}}}}"#
    );
    let reg = post(port, "/_matrix/client/v3/register", &step2, None)
        .unwrap_or_else(|| panic!("register step2 {username}: no HTTP response (connect/post failed)"));
    body_json(&reg)["access_token"].as_str().map(str::to_string).unwrap_or_else(|| {
        panic!("register step2 {username}: no access_token after token UIA; raw HTTP response:\n{reg}")
    })
}

fn wait_up(child: &mut Child, port: u16) {
    let t0 = Instant::now();
    loop {
        if get(port, "/_matrix/client/versions", None).is_some_and(|l| l.contains(" 200")) {
            return;
        }
        assert!(child.try_wait().unwrap().is_none(), "process exited before serving");
        assert!(t0.elapsed() < Duration::from_secs(30), "server did not start");
        std::thread::sleep(Duration::from_millis(100));
    }
}

/// Helper: send a single message event to a room for an authenticated user.
fn send_message(port: u16, token: &str, room_id: &str, msg_body: &str) {
    let ev = format!(
        r#"{{"msgtype":"m.text","body":"{}"}}"#,
        msg_body
    );
    // PUT not POST; requires txnId in path.
    let txn_id = format!("txn-{}", msg_body.replace('-', "_"));
    put(
        port,
        &format!("/_matrix/client/v3/rooms/{room_id}/send/m.room.message/{txn_id}"),
        &ev,
        Some(token),
    )
    .expect("send message failed");
}

/// Count timeline.events in a join room of the sync response.
fn timeline_event_count(resp_raw: &str) -> usize {
    let resp = body_json(resp_raw);
    let rooms = resp.get("rooms").and_then(|r| r.get("join")).unwrap_or(&serde_json::Value::Null);
    let mut total = 0usize;
    if let serde_json::Value::Object(room_map) = rooms {
        for (_room_id, room_val) in room_map {
            if let Some(events) = room_val.get("timeline").and_then(|t| t.get("events")) {
                if let serde_json::Value::Array(arr) = events {
                    total += arr.len();
                }
            }
        }
    }
    total
}

/// Get next_batch token from sync response.
fn next_batch(resp_raw: &str) -> Option<String> {
    body_json(resp_raw)
        .get("next_batch")
        .and_then(|v| v.as_str())
        .map(String::from)
}

/// TEST 1: initial sync with filter limit=1 returns exactly 1 message per room.
#[test]
fn sync_initial_respects_filter_limit() {
    let port = free_port();
    let dir = std::env::temp_dir().join(format!("mrgd-sync-filter-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let tokfile = dir.join("registration.token");
    std::fs::write(&tokfile, "sync-filter-test-token").unwrap();
    let mut c = Command::new(crate::matrix_hs_bin());
    c.env_remove("MATRIX_HS_KEYS_PSK")
        .env_remove("MATRIX_HS_ZENOH_CONNECT")
        .env_remove("MATRIX_HS_ZENOH_LISTEN")
        .env_remove("MATRIX_HS_ZENOH_SCOUTING")
        .env_remove("MATRIX_HS_ZENOH_MODE")
        .env("MATRIX_HS_LISTEN", format!("127.0.0.1:{port}"))
        .env("MATRIX_HS_DATA_DIR", &dir)
        .env("MATRIX_HS_REGISTRATION_TOKEN_FILE", &tokfile)
        .stdout(Stdio::null())
        .stderr(Stdio::piped());
    let mut child = c.spawn().unwrap();
    wait_up(&mut child, port);

    // One-time-token registration.
    let token = register_user_token(port, "syncu", "sync-filter-test-token");

    // Create a room.
    let create = post(
        port,
        "/_matrix/client/v3/createRoom",
        r#"{"name":"filter-test-room"}"#,
        Some(&token),
    ).unwrap();
    let room_id = body_json(&create)["room_id"].as_str().unwrap().to_string();

    // Send 5 messages.
    for i in 1..=5 {
        send_message(port, &token, &room_id, &format!("msg-{i}"));
    }

    // Initial sync WITH filter: room.timeline.limit=1.
    let filter = serde_json::json!({
        "room": {
            "timeline": { "limit": 1 },
            "state": { "lazy_load_members": true }
        }
    });
    let filter_str = filter.to_string();
    let sync_filtered = get(
        port,
        &format!("/_matrix/client/v3/sync?filter={}", urlencoding_encode(&filter_str)),
        Some(&token),
    ).unwrap();
    let count_with_limit = timeline_event_count(&sync_filtered);
    assert_eq!(count_with_limit, 1, "with limit=1 expected 1 timeline event, got {count_with_limit}");

    // Clean up.
    drop(child);
    let _ = std::fs::remove_dir_all(&dir);
    let _ = std::fs::remove_file(&tokfile);
}

/// URL-encode a string (minimal subset for JSON filter params).
fn urlencoding_encode(s: &str) -> String {
    use std::fmt::Write;
    let mut out = String::new();
    for b in s.bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' => {
                out.push(b as char);
            }
            _ => {
                write!(out, "%{:02X}", b).unwrap();
            }
        }
    }
    out
}

/// TEST 2: initial sync WITHOUT filter returns all messages (full snapshot).
#[test]
fn sync_initial_no_filter_returns_full() {
    let port = free_port();
    let dir = std::env::temp_dir().join(format!("mrgd-sync-full-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let tokfile = dir.join("registration.token");
    std::fs::write(&tokfile, "sync-full-test-token").unwrap();
    let mut c = Command::new(crate::matrix_hs_bin());
    c.env_remove("MATRIX_HS_KEYS_PSK")
        .env_remove("MATRIX_HS_ZENOH_CONNECT")
        .env_remove("MATRIX_HS_ZENOH_LISTEN")
        .env_remove("MATRIX_HS_ZENOH_SCOUTING")
        .env_remove("MATRIX_HS_ZENOH_MODE")
        .env("MATRIX_HS_LISTEN", format!("127.0.0.1:{port}"))
        .env("MATRIX_HS_DATA_DIR", &dir)
        .env("MATRIX_HS_REGISTRATION_TOKEN_FILE", &tokfile)
        .stdout(Stdio::null())
        .stderr(Stdio::piped());
    let mut child = c.spawn().unwrap();
    wait_up(&mut child, port);

    // One-time-token registration.
    let token = register_user_token(port, "fullu", "sync-full-test-token");

    // Create room + send 3 messages.
    let create = post(
        port,
        "/_matrix/client/v3/createRoom",
        r#"{"name":"full-snapshot-room"}"#,
        Some(&token),
    ).unwrap();
    let room_id = body_json(&create)["room_id"].as_str().unwrap().to_string();
    for i in 1..=3 {
        send_message(port, &token, &room_id, &format!("full-msg-{i}"));
    }

    // Initial sync WITHOUT filter — should return all 3 messages.
    let sync_no_filter = get(
        port,
        "/_matrix/client/v3/sync?timeout=0",
        Some(&token),
    ).unwrap();
    let count_without = timeline_event_count(&sync_no_filter);
    assert_eq!(count_without, 3, "without filter expected 3 timeline events, got {count_without}");

    // Cleanup.
    drop(child);
    let _ = std::fs::remove_dir_all(&dir);
    let _ = std::fs::remove_file(&tokfile);
}

/// TEST 3: incremental sync (with since) does not duplicate events already seen.
#[test]
fn sync_incremental_no_duplicates() {
    let port = free_port();
    let dir = std::env::temp_dir().join(format!("mrgd-sync-incr-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let tokfile = dir.join("registration.token");
    std::fs::write(&tokfile, "sync-incr-test-token").unwrap();
    let mut c = Command::new(crate::matrix_hs_bin());
    c.env_remove("MATRIX_HS_KEYS_PSK")
        .env_remove("MATRIX_HS_ZENOH_CONNECT")
        .env_remove("MATRIX_HS_ZENOH_LISTEN")
        .env_remove("MATRIX_HS_ZENOH_SCOUTING")
        .env_remove("MATRIX_HS_ZENOH_MODE")
        .env("MATRIX_HS_LISTEN", format!("127.0.0.1:{port}"))
        .env("MATRIX_HS_DATA_DIR", &dir)
        .env("MATRIX_HS_REGISTRATION_TOKEN_FILE", &tokfile)
        .stdout(Stdio::null())
        .stderr(Stdio::piped());
    let mut child = c.spawn().unwrap();
    wait_up(&mut child, port);

    // One-time-token registration.
    let token = register_user_token(port, "incru", "sync-incr-test-token");

    // Create room.
    let create = post(
        port,
        "/_matrix/client/v3/createRoom",
        r#"{"name":"incr-no-dup-room"}"#,
        Some(&token),
    ).unwrap();
    let room_id = body_json(&create)["room_id"].as_str().unwrap().to_string();

    // Initial sync to get since token.
    let s0 = get(port, "/_matrix/client/v3/sync?timeout=0", Some(&token)).unwrap();
    let since = next_batch(&s0).unwrap();
    let _count_initial = timeline_event_count(&s0);

    // Send 2 new messages.
    for i in 1..=2 {
        send_message(port, &token, &room_id, &format!("incr-msg-{i}"));
    }

    // Incremental sync with since — should NOT duplicate earlier events.
    let s1 = get(
        port,
        &format!("/_matrix/client/v3/sync?timeout=0&since={since}"),
        Some(&token),
    ).unwrap();
    let count_incremental = timeline_event_count(&s1);
    // Incremental should only have the 2 NEW events, not the initial ones.
    assert_eq!(count_incremental, 2, "incremental expected 2 new timeline events, got {count_incremental}");

    // Cleanup.
    drop(child);
    let _ = std::fs::remove_dir_all(&dir);
    let _ = std::fs::remove_file(&tokfile);
}
