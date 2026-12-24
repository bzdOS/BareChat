// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

// START_AI_HEADER
// module: tests_sync_cut
// purpose: A sync delta the SDK has already saved reaches the app exactly once,
//   whether the round budget runs out or the loop is replaced while the answer
//   is being applied, and when the store is ahead of the loop.
// END_AI_HEADER

use super::*;
use matrix_sdk::config::SyncSettings;
use matrix_sdk::ruma::events::room::message::SyncRoomMessageEvent;
use matrix_sdk::{SessionMeta, SessionTokens};
use std::ffi::CStr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};

const ROOM: &str = "!cut:localhost";

fn event(id: &str, kind: &str, content: serde_json::Value) -> serde_json::Value {
    serde_json::json!({"type": kind, "event_id": id, "sender": "@bob:localhost",
        "origin_server_ts": 1_700_000_000_000u64, "content": content})
}

fn sync_body(next_batch: &str, timeline: Vec<serde_json::Value>) -> String {
    let mut name = event("$name", "m.room.name", serde_json::json!({"name": "cut"}));
    name["state_key"] = serde_json::json!("");
    serde_json::json!({"next_batch": next_batch, "rooms": {"join": {ROOM: {
        "state": {"events": [name]}, "timeline": {"events": timeline}}}}})
    .to_string()
}

fn missed() -> serde_json::Value {
    event(
        "$missed",
        "m.room.message",
        serde_json::json!({"msgtype": "m.text", "body": "offline"}),
    )
}

/// The mock homeserver: nothing before `s1`, `$missed` for `since=s1` (answered
/// after `delay`), a held request for `since=s2`.
async fn serve(mut socket: TcpStream, delay: Duration) {
    let mut pending = Vec::new();
    let mut buf = [0u8; 8192];
    loop {
        let (path, total) = loop {
            if let Some(end) = pending.windows(4).position(|w| w == b"\r\n\r\n") {
                let head = String::from_utf8_lossy(&pending[..end]).to_lowercase();
                let body = head
                    .lines()
                    .find_map(|l| {
                        l.strip_prefix("content-length:")?
                            .trim()
                            .parse::<usize>()
                            .ok()
                    })
                    .unwrap_or(0);
                if pending.len() >= end + 4 + body {
                    let path = head.split_whitespace().nth(1).unwrap_or("").to_owned();
                    break (path, end + 4 + body);
                }
            }
            match socket.read(&mut buf).await {
                Ok(n) if n > 0 => pending.extend_from_slice(&buf[..n]),
                _ => return,
            }
        };
        pending.drain(..total);
        let body = if path.contains("/sync") {
            if path.contains("since=s1") {
                tokio::time::sleep(delay).await;
                sync_body("s2", vec![missed()])
            } else if path.contains("since=s2") {
                tokio::time::sleep(Duration::from_secs(60)).await;
                serde_json::json!({"next_batch": "s2"}).to_string()
            } else {
                sync_body("s1", vec![])
            }
        } else if path.contains("/messages") {
            serde_json::json!({"start": "s2", "chunk": [missed()]}).to_string()
        } else {
            r#"{"versions":["v1.1"],"one_time_key_counts":{"signed_curve25519":50},"device_keys":{}}"#.to_owned()
        };
        let head = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\n\r\n",
            body.len()
        );
        if socket.write_all(head.as_bytes()).await.is_err()
            || socket.write_all(body.as_bytes()).await.is_err()
        {
            return;
        }
    }
}

struct Fixture {
    handle: usize,
    port: u16,
    store: String,
    /// The event handler of `$missed` has started: the answer is saved.
    applying: Arc<AtomicBool>,
    server: tokio::task::JoinHandle<()>,
}

/// A handle restored against the mock, whose apply of `$missed` takes `slow`.
async fn fixture(tag: &str, delay: Duration, slow: Duration) -> Fixture {
    let listener = TcpListener::bind("127.0.0.1:0")
        .await
        .expect("bind mock hs");
    let port = listener.local_addr().expect("local_addr").port();
    let hs = format!("http://127.0.0.1:{port}");
    let server = tokio::spawn(async move {
        while let Ok((socket, _)) = listener.accept().await {
            tokio::spawn(serve(socket, delay));
        }
    });
    let dir = std::env::temp_dir().join(format!("bc_sync_cut_{tag}_{}_{port}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let store = dir.to_str().unwrap().to_owned();
    let session = MatrixSession {
        meta: SessionMeta {
            user_id: UserId::parse("@alice:localhost").unwrap(),
            device_id: "CUTDEVICE".into(),
        },
        tokens: SessionTokens {
            access_token: "tok".to_owned(),
            refresh_token: None,
        },
    };
    save_session(&store, &hs, &session, None);
    let db = CString::new(store.as_str()).unwrap();
    let handle =
        tokio::task::spawn_blocking(move || barechat_init(db.as_ptr(), std::ptr::null()) as usize)
            .await
            .unwrap();
    assert!(handle != 0, "barechat_init must succeed");
    let applying = Arc::new(AtomicBool::new(false));
    let entered = applying.clone();
    let client = unsafe { &*(handle as *const BareChatClient) }
        .client
        .clone()
        .expect("restored client");
    client.add_event_handler(move |ev: SyncRoomMessageEvent| {
        let entered = entered.clone();
        async move {
            if ev.event_id().as_str() == "$missed" {
                entered.store(true, Ordering::SeqCst);
                tokio::time::sleep(slow).await;
            }
        }
    });
    Fixture {
        handle,
        port,
        store,
        applying,
        server,
    }
}

async fn start(handle: usize) {
    let rc = tokio::task::spawn_blocking(move || {
        barechat_sync_start(handle as *mut BareChatClient, std::ptr::null())
    })
    .await
    .unwrap();
    assert_eq!(rc, 0, "barechat_sync_start");
}

/// How many times `$missed` comes out of the poll within `window`.
async fn delivered(handle: usize, window: Duration) -> usize {
    let started = std::time::Instant::now();
    let mut seen = 0;
    while started.elapsed() < window {
        let payload = unsafe {
            let ptr = barechat_sync_poll(handle as *mut BareChatClient);
            let s = CStr::from_ptr(ptr).to_string_lossy().into_owned();
            barechat_free_string(ptr);
            s
        };
        let v: serde_json::Value = serde_json::from_str(&payload).expect("poll JSON");
        for room in v["rooms"].as_array().into_iter().flatten() {
            seen += room["new_events"]
                .as_array()
                .into_iter()
                .flatten()
                .filter(|e| e["id"] == "$missed" || e["event_id"] == "$missed")
                .count();
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    seen
}

async fn close(f: Fixture) {
    let handle = f.handle;
    let _ =
        tokio::task::spawn_blocking(move || barechat_destroy(handle as *mut BareChatClient)).await;
    f.server.abort();
    let _ = std::fs::remove_dir_all(&f.store);
}

#[tokio::test(flavor = "multi_thread")]
async fn round_budget_running_out_during_apply_keeps_the_message() {
    let f = fixture("budget", Duration::from_secs(2), Duration::from_secs(12)).await;
    // The answer arrives at 2 s of a 10 s round; applying it takes 12 s. The
    // gap before the handler leaves a loaded host room to reach it.
    crate::sync_loop::TEST_ROUND_BUDGETS
        .lock()
        .unwrap()
        .insert(f.port, Duration::from_secs(10));
    start(f.handle).await;
    let seen = delivered(f.handle, Duration::from_secs(60)).await;
    assert!(
        f.applying.load(Ordering::SeqCst),
        "the slow apply never ran"
    );
    assert_eq!(
        seen, 1,
        "the message of the answer applied across the budget"
    );
    close(f).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn loop_restart_during_apply_keeps_the_message() {
    let f = fixture(
        "restart",
        Duration::from_millis(200),
        Duration::from_secs(3),
    )
    .await;
    start(f.handle).await;
    // A generous wait: round 2 starts after the loop's own pause, and on a
    // loaded host the apply takes seconds to reach the handler.
    for _ in 0..3000 {
        if f.applying.load(Ordering::SeqCst) {
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    assert!(
        f.applying.load(Ordering::SeqCst),
        "the slow apply never ran"
    );
    start(f.handle).await;
    let seen = delivered(f.handle, Duration::from_secs(30)).await;
    assert_eq!(
        seen, 1,
        "the message of the answer applied across a restart"
    );
    close(f).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn delta_saved_but_never_published_is_read_back() {
    let f = fixture("ahead", Duration::ZERO, Duration::ZERO).await;
    let client = unsafe { &*(f.handle as *const BareChatClient) }
        .client
        .clone()
        .expect("client");
    client
        .sync_once(SyncSettings::default().timeout(Duration::ZERO))
        .await
        .expect("first sync");
    // Saved by the SDK, published by nobody; the loop still asks from s1.
    client
        .sync_once(SyncSettings::default().token("s1").timeout(Duration::ZERO))
        .await
        .expect("second sync");
    let slot = crate::sync_apply::slot("tests_sync_cut ahead");
    let response = crate::sync_apply::round(
        &client,
        &slot,
        Some("s1"),
        SyncSettings::default().token("s1").timeout(Duration::ZERO),
        Duration::from_secs(30),
    )
    .await
    .expect("within budget")
    .expect("sync");
    let ids: Vec<String> = response
        .rooms
        .joined
        .values()
        .flat_map(|r| &r.timeline.events)
        .filter_map(|e| e.event_id().map(|i| i.to_string()))
        .collect();
    assert_eq!(ids, ["$missed"], "the delta must be read back");
    close(f).await;
}
