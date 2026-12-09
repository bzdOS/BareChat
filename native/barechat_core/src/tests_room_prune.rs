// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The room cleanup against a fake homeserver: an old room of the account, an old room of a named
//! peer and an invite of the peer are left and forgotten; an old room of a stranger and a fresh
//! room of the account are kept.

use crate::room_prune::{prune_rooms, should_prune, PruneCounts, RoomFacts};
use matrix_sdk::{authentication::matrix::MatrixSession, Client, SessionMeta, SessionTokens, config::SyncSettings};
use ruma::UserId;
use serde_json::Value;
use std::sync::{Arc, Mutex};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;

const H: u64 = 3_600_000;
const OLD_TS: u64 = 1_700_000_000_000;
const ME: &str = "@me:localhost";
const PEER: &str = "@peer:localhost";
const STRANGER: &str = "@stranger:localhost";

fn f(creator: Option<&str>, ago_h: Option<u64>, now: u64) -> RoomFacts {
    RoomFacts { creator: creator.map(String::from), last_activity_ms: ago_h.map(|h| now - h * H) }
}

#[test]
fn only_old_rooms_of_the_account_or_its_peers_are_selected() {
    let now = 1_000 * H;
    let who = vec![ME.to_string(), PEER.to_string()];
    assert!(should_prune(&f(Some(ME), Some(100), now), &who, now, 24 * H));
    assert!(should_prune(&f(Some(PEER), Some(100), now), &who, now, 24 * H));
    assert!(!should_prune(&f(Some(STRANGER), Some(100), now), &who, now, 24 * H), "a stranger's room is never touched");
    assert!(!should_prune(&f(None, Some(100), now), &who, now, 24 * H), "unknown creator is never touched");
    assert!(!should_prune(&f(Some(ME), Some(2), now), &who, now, 24 * H), "a fresh room stays");
    assert!(should_prune(&f(Some(PEER), None, now), &who, now, 24 * H), "no known activity (an invite) counts as old");
}

fn create_ev(room: &str, creator: &str) -> Value {
    serde_json::json!({"type": "m.room.create", "state_key": "", "sender": creator, "event_id": format!("$c{room}:localhost"),
        "origin_server_ts": OLD_TS, "content": {"creator": creator, "room_version": "10"}})
}

fn member_ev(room: &str, who: &str) -> Value {
    serde_json::json!({"type": "m.room.member", "state_key": who, "sender": who, "event_id": format!("$m{room}:localhost"),
        "origin_server_ts": OLD_TS, "content": {"membership": "join"}})
}

fn joined(room: &str, creator: &str) -> Value {
    serde_json::json!({"state": {"events": [create_ev(room, creator), member_ev(room, ME)]},
        "timeline": {"limited": false, "events": []}, "summary": {"m.joined_member_count": 1}})
}

fn sync_body() -> String {
    serde_json::json!({"next_batch": "s_rp_0", "rooms": {
        "join": {
            "!ownold:localhost": joined("ownold", ME),
            "!peerold:localhost": joined("peerold", PEER),
            "!strangerold:localhost": joined("strangerold", STRANGER),
            "!ownfresh:localhost": joined("ownfresh", ME),
        },
        "invite": {"!peerinv:localhost": {"invite_state": {"events": [
            {"type": "m.room.create", "state_key": "", "sender": PEER, "content": {"creator": PEER, "room_version": "10"}},
            {"type": "m.room.member", "state_key": ME, "sender": PEER, "content": {"membership": "invite"}},
        ]}}},
    }}).to_string()
}

fn messages_body(ts: u64) -> String {
    serde_json::json!({"start": "a", "end": "b", "chunk": [{"type": "m.room.message", "sender": PEER, "event_id": "$last:localhost",
        "origin_server_ts": ts, "content": {"msgtype": "m.text", "body": "x"}}], "state": []}).to_string()
}

async fn serve(listener: TcpListener, calls: Arc<Mutex<Vec<String>>>, fresh_ts: u64) {
    loop {
        let Ok((mut socket, _)) = listener.accept().await else { return };
        let calls = calls.clone();
        tokio::spawn(async move {
            let mut buf = vec![0u8; 16384];
            let mut pending: Vec<u8> = Vec::new();
            loop {
                let header_end = loop {
                    if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                    match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                };
                let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
                let clen: usize = head.lines()
                    .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                    .and_then(|v| v.parse().ok()).unwrap_or(0);
                while pending.len() < header_end + clen {
                    match socket.read(&mut buf).await { Ok(0) | Err(_) => return, Ok(n) => pending.extend_from_slice(&buf[..n]) }
                }
                pending.drain(..header_end + clen);
                let mut it = head.lines().next().unwrap_or("").split_whitespace();
                let method = it.next().unwrap_or("").to_string();
                let path = it.next().unwrap_or("").to_string();
                let mut status = "200 OK";
                let body = if path.starts_with("/_matrix/client/v3/sync") { sync_body() }
                    else if method == "GET" && path.contains("/messages") {
                        if path.contains("ownfresh") { messages_body(fresh_ts) } else { messages_body(OLD_TS) }
                    } else if method == "POST" && (path.ends_with("/leave") || path.ends_with("/forget")) {
                        calls.lock().unwrap().push(format!("{} {}", path.rsplit('/').next().unwrap_or(""),
                            ["ownold", "peerold", "strangerold", "ownfresh", "peerinv"].iter().find(|r| path.contains(*r)).unwrap_or(&"?")));
                        "{}".to_string()
                    } else if path.contains("/keys/upload") { "{\"one_time_key_counts\":{}}".to_string() }
                    else if path.contains("/keys/query") { "{\"device_keys\":{}}".to_string() }
                    else if path.contains("/versions") { "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".to_string() }
                    else if path.contains("/state/") || path.contains("/account_data/") { status = "404 Not Found"; "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"nf\"}".to_string() }
                    else { "{}".to_string() };
                let resp = format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}", body.len());
                if socket.write_all(resp.as_bytes()).await.is_err() { return; }
            }
        });
    }
}

#[tokio::test]
async fn own_and_peer_old_rooms_are_left_strangers_and_fresh_rooms_are_kept() {
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let url = format!("http://{}", listener.local_addr().unwrap());
    let calls = Arc::new(Mutex::new(Vec::new()));
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_millis() as u64;
    let server = tokio::spawn(serve(listener, calls.clone(), now - 3_600_000));
    let dir = std::env::temp_dir().join(format!("bc_roomprune_{}", std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos()));
    std::fs::create_dir_all(&dir).unwrap();
    let client = Client::builder().homeserver_url(&url).sqlite_store(&dir, None).build().await.unwrap();
    client.restore_session(MatrixSession {
        meta: SessionMeta { user_id: UserId::parse(ME).unwrap(), device_id: "RPDEV".into() },
        tokens: SessionTokens { access_token: "tok_rp".into(), refresh_token: None },
    }).await.unwrap();
    client.sync_once(SyncSettings::default().timeout(std::time::Duration::from_millis(100))).await.unwrap();

    let counts = prune_rooms(&client, &[PEER.to_string()], 24, false).await.unwrap();
    server.abort();
    let mut got = calls.lock().unwrap().clone();
    got.sort();
    assert_eq!(got, vec!["forget ownold", "forget peerinv", "forget peerold", "leave ownold", "leave peerinv", "leave peerold"]);
    assert_eq!(counts, PruneCounts { joined: 4, invited: 1, matched: 3, left: 3, forgotten: 3, failed: 0 });
}
