// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The HTTP request observer: endpoint classes, the 12-entry ring, in-flight
//! age, and the real matrix-sdk request span against a local mock server.

use crate::http_observer::{classify, HttpObserver, ObserverLayer, RING_CAP, SNAPSHOT_MAX_CHARS};
use std::sync::Arc;
use std::time::{Duration, Instant};
use tracing_subscriber::prelude::*;

#[test]
fn classify_real_endpoint_paths() {
    let c = |m: &str, p: &str| classify(m, p);
    assert_eq!(c("PUT", "/_matrix/client/v3/rooms/!r:hs/send/m.room.encrypted/txn1"), "send");
    assert_eq!(c("POST", "/_matrix/media/v3/upload"), "upload");
    assert_eq!(c("POST", "/_matrix/client/v1/media/upload"), "upload");
    assert_eq!(c("PUT", "/_matrix/media/v3/upload/hs/mediaid"), "upload");
    assert_eq!(c("POST", "/_matrix/client/v3/keys/claim"), "keys_claim");
    assert_eq!(c("POST", "/_matrix/client/v3/keys/query"), "keys_query");
    assert_eq!(c("POST", "/_matrix/client/v3/keys/upload"), "keys_upload");
    assert_eq!(c("PUT", "/_matrix/client/v3/sendToDevice/m.room.encrypted/txn2"), "to_device");
    assert_eq!(c("GET", "/_matrix/client/v3/sync"), "sync");
    assert_eq!(c("GET", "/_matrix/client/unstable/org.matrix.simplified_msc3575/sync"), "sync");
    assert_eq!(c("GET", "/_matrix/client/versions"), "other");
    assert_eq!(c("PUT", "/_matrix/client/v3/rooms/!r:hs/redact/$e/txn"), "other");
    // full URL with a query: host and query never matter
    assert_eq!(c("POST", "https://hs.example/_matrix/client/v3/keys/claim?access_token=SECRET"), "keys_claim");
}

/// Emits a span shaped exactly like matrix-sdk's `send` request span.
fn sdk_span(method: &str, uri: &str) -> tracing::Span {
    tracing::info_span!(target: "matrix_sdk::http_client", "send",
        uri = uri, method = method, status = tracing::field::Empty)
}

fn with_observer() -> (Arc<HttpObserver>, tracing::subscriber::DefaultGuard) {
    let obs = Arc::new(HttpObserver::default());
    let sub = tracing_subscriber::registry().with(ObserverLayer(obs.clone()));
    (obs, tracing::subscriber::set_default(sub))
}

#[test]
fn ring_keeps_only_the_last_twelve_with_status_and_duration() {
    let (obs, _g) = with_observer();
    for i in 0..(RING_CAP + 5) {
        let s = sdk_span("PUT", "https://hs/_matrix/client/v3/rooms/!r:hs/send/m.room.message/t");
        s.record("status", if i == RING_CAP + 4 { 429u64 } else { 200u64 });
        drop(s);
    }
    let (done, fly) = obs.recent(Instant::now());
    assert_eq!(done.len(), RING_CAP);
    assert!(fly.is_empty());
    assert_eq!(done.last().unwrap().status, Some(429));
    assert_eq!(done[0].status, Some(200));
    assert!(done.iter().all(|d| d.class == "send" && d.method == "PUT"));
    let line = obs.snapshot_at(Instant::now());
    assert!(line.starts_with("last requests: PUT send 200"), "{line}");
    assert!(line.contains("PUT send 429"), "{line}");
    assert!(line.chars().count() <= SNAPSHOT_MAX_CHARS, "{line}");
}

#[test]
fn in_flight_request_shows_its_age_and_a_missing_response() {
    let (obs, _g) = with_observer();
    let s = sdk_span("POST", "https://hs/_matrix/client/v3/keys/claim");
    std::thread::sleep(Duration::from_millis(60));
    let now = Instant::now();
    let line = obs.snapshot_at(now);
    assert!(line.contains("POST keys_claim in flight "), "{line}");
    let ms: u64 = line.split("in flight ").nth(1).unwrap().split("ms").next().unwrap().parse().unwrap();
    assert!((60..2000).contains(&ms), "{line}");
    drop(s);
    let line = obs.snapshot_at(Instant::now());
    assert!(line.contains("POST keys_claim no response "), "{line}");
    assert!(!line.contains("in flight"), "{line}");
}

#[test]
fn no_token_or_ids_reach_the_snapshot() {
    let (obs, _g) = with_observer();
    let s = sdk_span("PUT", "https://hs/_matrix/client/v3/rooms/!secretroom:hs/send/m.room.message/txnSECRET");
    s.record("status", 200u64);
    drop(s);
    let line = obs.snapshot_at(Instant::now());
    assert!(!line.contains("secret") && !line.contains("SECRET") && !line.contains("hs/"), "{line}");
}

async fn mock_hs(hold_after: usize) -> (String, tokio::task::JoinHandle<()>) {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    let l = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", l.local_addr().unwrap());
    let h = tokio::spawn(async move {
        let mut n = 0usize;
        loop {
            let Ok((mut sock, _)) = l.accept().await else { return };
            n += 1;
            let k = n;
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                loop {
                    let Ok(m) = sock.read(&mut buf).await else { return };
                    if m == 0 { return; }
                    if k > hold_after { tokio::time::sleep(Duration::from_secs(30)).await; return; }
                    let (head, body) = if k == 1 {
                        ("429 Too Many Requests", "{\"errcode\":\"M_LIMIT_EXCEEDED\",\"error\":\"slow\",\"retry_after_ms\":50}")
                    } else {
                        ("200 OK", "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}")
                    };
                    let r = format!("HTTP/1.1 {head}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
                    let _ = sock.write_all(r.as_bytes()).await;
                    return;
                }
            });
        }
    });
    (url, h)
}

#[tokio::test]
async fn real_sdk_request_is_seen_with_429_retry_then_stuck_request_in_flight() {
    let (obs, _g) = with_observer();
    let (url, server) = mock_hs(2).await;
    let client = tokio::time::timeout(Duration::from_secs(20), crate::make_client(&url, None, None))
        .await.expect("make_client timed out").expect("make_client");
    let versions = || matrix_sdk::ruma::api::client::discovery::get_supported_versions::Request::new();
    tokio::time::timeout(Duration::from_secs(20), client.send(versions())).await.expect("send timed out").expect("send");
    let (done, _) = obs.recent(Instant::now());
    let seen: Vec<_> = done.iter().map(|d| (d.method.as_str(), d.class, d.status, d.attempts)).collect();
    assert!(seen.iter().any(|d| d.0 == "GET" && d.2 == Some(200) && d.3 >= 2), "429 then 200 as one request with 2 attempts: {seen:?}");
    // The next connection is held by the mock: the request must show as in flight.
    let c2 = client.clone();
    let t = tokio::spawn(async move {
        let _ = c2.send(matrix_sdk::ruma::api::client::discovery::get_supported_versions::Request::new()).await;
    });
    tokio::time::sleep(Duration::from_millis(400)).await;
    let line = obs.snapshot_at(Instant::now());
    assert!(line.contains("GET other in flight"), "{line}");
    t.abort();
    server.abort();
}
