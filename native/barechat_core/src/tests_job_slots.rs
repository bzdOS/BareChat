// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// REQ-ROOM-046: the core keeps one result slot per job name, and a start under
// a name replaces (aborts) the older job of that name. A per-call name carries
// a ':' (`discover_homeserver:7`), so two overlapping calls of one operation
// use two slots and never replace or read each other's result; a fixed name
// still serializes by replacement. This is the core/FFI half of the map
// verify: through the exported `barechat_discover_homeserver` entry, two jobs
// against two local stub servers (the first one slower), each slot yields its
// own server's answer; under one shared slot name the older job is aborted and
// the newer answer is the one the slot yields. The Dart-side half (a fake core
// modeling the same slot semantics for every converted method) lives in
// test/barechat/backend_behaviour_job_gate_test.dart.

use crate::*;
use serde_json::json;
use std::ffi::{CStr, CString};
use std::ptr;
use std::time::{Duration, Instant};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;

/// A minimal Matrix-ish HTTP stub. It answers `/.well-known/matrix/client`
/// with its own base_url and `/versions` with a valid version set; every
/// response is delayed by `delay_ms` so one server can be held slow. The stub
/// handles one request per connection and closes it (`Connection: close`).
async fn spawn_stub(delay_ms: u64) -> (String, tokio::task::JoinHandle<()>) {
    let listener = TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind stub listener");
    let port = listener.local_addr().expect("stub local addr").port();
    let base = format!("http://127.0.0.1:{port}");
    let handle = tokio::spawn(async move {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else {
                break;
            };
            tokio::spawn(async move {
                let mut buf = Vec::new();
                let mut chunk = [0u8; 4096];
                // A discovery GET has no body: read until the head terminator.
                while !buf.windows(4).any(|w| w == b"\r\n\r\n") {
                    let n = match sock.read(&mut chunk).await {
                        Ok(0) | Err(_) => return,
                        Ok(n) => n,
                    };
                    buf.extend_from_slice(&chunk[..n]);
                    if buf.len() > 65536 {
                        return;
                    }
                }
                let request = String::from_utf8_lossy(&buf);
                let path = request
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("/")
                    .to_owned();

                if delay_ms > 0 {
                    tokio::time::sleep(Duration::from_millis(delay_ms)).await;
                }

                let body = if path.contains(".well-known/matrix/client") {
                    json!({"m.homeserver": {"base_url": format!("http://127.0.0.1:{port}")}})
                        .to_string()
                } else if path.contains("/versions") {
                    json!({"versions": ["r0.6.0", "v1.1"], "unstable_features": {}}).to_string()
                } else {
                    "{}".to_string()
                };
                let len = body.len();
                let response = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {len}\r\nConnection: close\r\n\r\n{body}",
                );
                let _ = sock.write_all(response.as_bytes()).await;
                let _ = sock.shutdown().await;
            });
        }
    });
    (base, handle)
}

fn init_handle() -> *mut BareChatClient {
    // No db path and no key: a logged-out handle with its own runtime and job
    // map, exactly like the null-argument FFI test's child_case uses. Discovery
    // is pre-login and only needs the runtime + jobs, not a matrix Client.
    let h = barechat_init(ptr::null(), ptr::null());
    assert!(!h.is_null(), "barechat_init returned a null handle");
    h
}

fn start_discover(h: *mut BareChatClient, url: &str, slot: &str) {
    let url_c = CString::new(url).expect("url cstring");
    let slot_c = CString::new(slot).expect("slot cstring");
    let rc = barechat_discover_homeserver(h, url_c.as_ptr(), slot_c.as_ptr());
    assert_eq!(rc, 0, "barechat_discover_homeserver start returned {rc}");
}

fn poll_once(h: *mut BareChatClient, slot: &str) -> String {
    let slot_c = CString::new(slot).expect("slot cstring");
    let p = barechat_job_poll(h, slot_c.as_ptr());
    assert!(!p.is_null(), "barechat_job_poll returned null");
    let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
    barechat_free_string(p);
    s
}

/// Poll a job slot until it leaves the pending `"{}"` state. An
/// `{"error": ...}` answer is returned too so the assertion failure shows the
/// real core error text.
async fn wait_finished(h: *mut BareChatClient, slot: &str, timeout: Duration) -> String {
    let start = Instant::now();
    loop {
        let s = poll_once(h, slot);
        if s != "{}" && !s.contains("\"no such job\"") {
            return s;
        }
        if start.elapsed() > timeout {
            panic!("slot {slot} did not finish within {timeout:?}; last poll: {s}");
        }
        tokio::time::sleep(Duration::from_millis(40)).await;
    }
}

// REQ-ROOM-046 map verify, part 1: two overlapping discover calls under
// per-call slots (`:1`, `:2`), the first server slower. Both run at once and
// each slot yields its own server's answer — the slow first call is never
// handed the fast second call's result, with no Dart-side queue.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn req_room_046_per_call_slots_keep_each_servers_answer() {
    let (slow_url, _slow_srv) = spawn_stub(500).await;
    let (fast_url, _fast_srv) = spawn_stub(0).await;
    let h = init_handle();

    // Slow server started first, fast server second; distinct per-call slots.
    start_discover(h, &slow_url, "discover_homeserver:1");
    start_discover(h, &fast_url, "discover_homeserver:2");

    let fast_answer = wait_finished(h, "discover_homeserver:2", Duration::from_secs(25)).await;
    let slow_answer = wait_finished(h, "discover_homeserver:1", Duration::from_secs(25)).await;

    assert!(
        fast_answer.contains(&fast_url),
        "fast slot must answer with the fast server {fast_url}, got {fast_answer}"
    );
    assert!(
        slow_answer.contains(&slow_url),
        "slow slot must keep its own slow server answer {slow_url}, got {slow_answer}"
    );
    assert!(
        !slow_answer.contains(&fast_url),
        "the slow call was handed the fast server's answer (slot swap): {slow_answer}"
    );
}

// REQ-ROOM-046 map verify, part 2: under one shared fixed slot name the second
// start replaces the first. The older slow job is aborted and the newer fast
// job's state replaces it, so the shared slot yields only the new answer.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn req_room_046_shared_slot_second_start_replaces_and_aborts_first() {
    let (slow_url, _slow_srv) = spawn_stub(700).await;
    let (fast_url, _fast_srv) = spawn_stub(0).await;
    let h = init_handle();

    // Same fixed slot name (no ':') for both starts.
    start_discover(h, &slow_url, "discover_homeserver");
    // The slow request is held server-side (700ms delay); the immediate second
    // start under the same name aborts that task and replaces the slot state
    // with the fast job before the slow answer can ever be stored.
    start_discover(h, &fast_url, "discover_homeserver");

    let answer = wait_finished(h, "discover_homeserver", Duration::from_secs(25)).await;

    assert!(
        answer.contains(&fast_url),
        "shared slot must end with the newer fast answer {fast_url}, got {answer}"
    );
    assert!(
        !answer.contains(&slow_url),
        "the aborted older slow job's answer must not be returned, got {answer}"
    );
}
