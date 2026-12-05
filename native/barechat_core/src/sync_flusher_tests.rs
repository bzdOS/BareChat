// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! A sync restart must not abort an E2EE request that is in flight.
//!
//! `barechat_sync_start` aborts the running sync task on every restart. The
//! flusher used to live inside that task, so the abort dropped it and cancelled
//! a running `/keys/upload` (device keys, one-time keys, room keys) mid-request.
//! The flusher is now owned by the client handle and fetched through
//! `flusher_for`. These tests use a mock homeserver whose `/keys/upload`
//! answers after a delay.

use super::*;
use std::sync::atomic::{AtomicBool, AtomicUsize};
use tokio::io::{AsyncReadExt, AsyncWriteExt};

struct Hs {
    slow: AtomicBool,
    upload_started: AtomicUsize,
    upload_done: AtomicUsize,
}

fn respond(body: &str) -> String {
    format!(
        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
        body.len()
    )
}

async fn serve(listener: tokio::net::TcpListener, hs: Arc<Hs>) {
    loop {
        let (socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
        tokio::spawn(conn(socket, hs.clone()));
    }
}

async fn conn(mut socket: tokio::net::TcpStream, hs: Arc<Hs>) {
    let mut buf = vec![0u8; 16384];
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
        let len: usize = head.lines()
            .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
            .and_then(|v| v.parse().ok()).unwrap_or(0);
        while pending.len() < header_end + len {
            match socket.read(&mut buf).await {
                Ok(0) | Err(_) => return,
                Ok(n) => pending.extend_from_slice(&buf[..n]),
            }
        }
        pending.drain(..header_end + len);
        let path = head.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
        let out = if path.contains("/keys/upload") {
            if !hs.slow.load(Ordering::SeqCst) {
                respond("{\"one_time_key_counts\":{\"signed_curve25519\":0}}")
            } else {
            hs.upload_started.fetch_add(1, Ordering::SeqCst);
            tokio::time::sleep(Duration::from_millis(1500)).await;
            hs.upload_done.fetch_add(1, Ordering::SeqCst);
            respond("{\"one_time_key_counts\":{\"signed_curve25519\":0}}")
            }
        } else if path.contains("/keys/query") {
            respond("{\"device_keys\":{},\"failures\":{}}")
        } else if path.contains("/sync") {
            respond("{\"next_batch\":\"s1\",\"rooms\":{\"join\":{}}}")
        } else {
            respond("{\"versions\":[\"v1.1\"],\"unstable_features\":{}}")
        };
        if socket.write_all(out.as_bytes()).await.is_err() { return; }
        let _ = socket.flush().await;
    }
}

async fn until(what: &str, mut cond: impl FnMut() -> bool) {
    for _ in 0..200 {
        if cond() { return; }
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    panic!("timed out waiting for: {what}");
}

#[tokio::test]
async fn sync_restart_keeps_the_flusher_and_its_running_keys_upload() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
    let url = format!("http://{}", listener.local_addr().unwrap());
    let hs = Arc::new(Hs { slow: AtomicBool::new(false), upload_started: AtomicUsize::new(0), upload_done: AtomicUsize::new(0) });
    let server = tokio::spawn(serve(listener, hs.clone()));
    let dir = std::env::temp_dir().join("bc_flusher_restart");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    let client = matrix_sdk::Client::builder()
        .homeserver_url(&url)
        .sqlite_store(&dir, None)
        .build().await.expect("client builds offline");
    client.restore_session(matrix_sdk::authentication::matrix::MatrixSession {
        meta: matrix_sdk::SessionMeta {
            user_id: matrix_sdk::ruma::UserId::parse("@flush:localhost").unwrap(),
            device_id: "FLUSHDEV".into(),
        },
        tokens: matrix_sdk::SessionTokens { access_token: "tok".into(), refresh_token: None },
    }).await.expect("restore session");

    // The first sync (as the app's loop does) initialises the crypto machine.
    let _ = tokio::time::timeout(Duration::from_secs(30),
        client.sync_once(matrix_sdk::config::SyncSettings::default().timeout(Duration::from_secs(1)))).await;
    hs.slow.store(true, Ordering::SeqCst);
    let mut slot: Option<Arc<CryptoFlusher>> = None;
    // First sync start: its loop kicks a flush of the fresh account's keys.
    let first = flusher_for(&mut slot, &client);
    first.kick();
    until("keys upload request reaches the server", || hs.upload_started.load(Ordering::SeqCst) > 0).await;
    assert_eq!(hs.upload_done.load(Ordering::SeqCst), 0, "precondition: the upload is still in flight");
    assert!(first.running.load(Ordering::SeqCst));

    // Restart: the old loop's clone goes away (task aborted), a new loop asks
    // for the flusher of the same client.
    let first_ptr = Arc::as_ptr(&first);
    // The first flusher's own flag: an aborted flush never clears it.
    let first_running = first.running.clone();
    drop(first);
    let second = flusher_for(&mut slot, &client);
    assert_eq!(Arc::as_ptr(&second), first_ptr, "a restart must reuse the handle's flusher");

    until("the in-flight upload completes", || hs.upload_done.load(Ordering::SeqCst) > 0).await;
    until("the flusher clears its running flag", || !first_running.load(Ordering::SeqCst)).await;
    assert_eq!(hs.upload_started.load(Ordering::SeqCst), 1, "the restart must not resend the upload");

    drop(second);
    server.abort();
    drop(slot);
    let _ = std::fs::remove_dir_all(&dir);
}
