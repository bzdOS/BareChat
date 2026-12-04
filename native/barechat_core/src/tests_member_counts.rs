// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// The room JSON's `member_count` / `invited_member_count` after a membership
/// change in a sync that carries no room summary, through a real client
/// syncing against a raw-TCP mock homeserver whose /sync answer is switched
/// between rounds.
#[cfg(test)]
mod member_count_tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use std::time::Duration;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ROOM: &str = "!counts:localhost";

    async fn serve(listener: TcpListener, body: Arc<Mutex<String>>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let body = body.clone();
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
                        body.lock().unwrap().clone()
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

    fn member(n: u32, user: &str, membership: &str) -> serde_json::Value {
        serde_json::json!({
            "type": "m.room.member", "state_key": user, "sender": user,
            "event_id": format!("$m{n}"), "origin_server_ts": 1000 + n,
            "content": { "membership": membership },
        })
    }

    /// A sync body for the room: `state` member events in the timeline,
    /// optionally with a summary.
    fn sync_body(batch: &str, events: Vec<serde_json::Value>, summary: Option<(u64, u64)>) -> String {
        let mut room = serde_json::json!({ "timeline": { "events": events, "limited": false } });
        if let Some((j, i)) = summary {
            room["summary"] = serde_json::json!({ "m.joined_member_count": j, "m.invited_member_count": i });
        }
        serde_json::json!({ "next_batch": batch, "rooms": { "join": { ROOM: room } } }).to_string()
    }

    struct Rig { client: Client, body: Arc<Mutex<String>>, server: tokio::task::JoinHandle<()>, dir: std::path::PathBuf }

    async fn rig(label: &str) -> Rig {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let body = Arc::new(Mutex::new(String::new()));
        let server = tokio::spawn(serve(listener, body.clone()));
        let dir = std::env::temp_dir().join(format!("bc_member_counts_{label}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = Client::builder()
            .homeserver_url(&url)
            .sqlite_store(&dir, None)
            .handle_refresh_tokens()
            .build().await.unwrap();
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse("@alice:localhost").unwrap(),
                device_id: format!("MC{label}").as_str().into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_mc".into(), refresh_token: None },
        }).await.unwrap();
        Rig { client, body, server, dir }
    }

    impl Rig {
        /// One sync round with this body; returns the room JSON the sync loop
        /// would emit for the room.
        async fn tick(&self, body: String) -> serde_json::Value {
            let st = AccountState::shared();
            *self.body.lock().unwrap() = body;
            let before = member_count_snapshot(&self.client);
            let resp = tokio::time::timeout(
                Duration::from_secs(60),
                self.client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))),
            ).await.expect("sync timed out").expect("sync failed");
            let id = RoomId::parse(ROOM).unwrap();
            let update = resp.rooms.joined.get(&id).expect("room in delta");
            let room = self.client.get_room(&id).expect("room");
            joined_room_json_async(&st, &self.client, &room, update, before.get(&id).copied()).await
        }
        fn done(self) { self.server.abort(); let _ = std::fs::remove_dir_all(&self.dir); }
    }

    #[tokio::test]
    async fn join_without_summary_raises_member_count() {
        let r = rig("join").await;
        let j1 = r.tick(sync_body("s1", vec![member(1, "@alice:localhost", "join")], Some((1, 0)))).await;
        assert_eq!(j1["member_count"], 1);
        let j2 = r.tick(sync_body("s2", vec![member(2, "@bob:localhost", "join")], None)).await;
        assert_eq!(j2["member_count"], 2, "second user joined, no summary");
        assert_eq!(j2["invited_member_count"], 0);
        r.done();
    }

    #[tokio::test]
    async fn invite_then_join_moves_invited_to_joined() {
        let r = rig("invite").await;
        let j1 = r.tick(sync_body("s1", vec![
            member(1, "@alice:localhost", "join"), member(2, "@bob:localhost", "invite"),
        ], Some((1, 1)))).await;
        assert_eq!((j1["member_count"].as_u64(), j1["invited_member_count"].as_u64()), (Some(1), Some(1)));
        let j2 = r.tick(sync_body("s2", vec![member(3, "@bob:localhost", "join")], None)).await;
        assert_eq!(j2["member_count"], 2);
        assert_eq!(j2["invited_member_count"], 0);
        r.done();
    }

    #[tokio::test]
    async fn leave_without_summary_lowers_member_count() {
        let r = rig("leave").await;
        r.tick(sync_body("s1", vec![
            member(1, "@alice:localhost", "join"), member(2, "@bob:localhost", "join"),
        ], Some((2, 0)))).await;
        let j2 = r.tick(sync_body("s2", vec![member(3, "@bob:localhost", "leave")], None)).await;
        assert_eq!(j2["member_count"], 1);
        r.done();
    }

    #[tokio::test]
    async fn summary_in_the_same_sync_wins() {
        let r = rig("summary").await;
        r.tick(sync_body("s1", vec![member(1, "@alice:localhost", "join")], Some((1, 0)))).await;
        let j2 = r.tick(sync_body("s2", vec![member(2, "@bob:localhost", "join")], Some((5, 0)))).await;
        assert_eq!(j2["member_count"], 5, "the server's summary count is authoritative");
        r.done();
    }

    #[tokio::test]
    async fn room_without_member_events_keeps_sdk_count() {
        let r = rig("quiet").await;
        r.tick(sync_body("s1", vec![member(1, "@alice:localhost", "join")], Some((7, 0)))).await;
        let j2 = r.tick(sync_body("s2", vec![], None)).await;
        assert_eq!(j2["member_count"], 7, "no member event in the delta: nothing recomputed");
        r.done();
    }

    #[test]
    fn incomplete_local_list_never_lowers_below_summary() {
        let join = |u: &str| (u.to_owned(), "join".to_owned());
        let leave = |u: &str| (u.to_owned(), "leave".to_owned());
        // lazy-loaded: summary said 50, only 3 known locally, one more joins
        assert_eq!(reconciled_member_counts(50, 0, 4, 0, &[join("@x:s")]), (50, 0));
        // a leave lowers by one per leaving user even when the list is incomplete
        assert_eq!(reconciled_member_counts(50, 0, 3, 0, &[leave("@x:s")]), (49, 0));
        // complete list is exact
        assert_eq!(reconciled_member_counts(2, 0, 1, 0, &[leave("@x:s")]), (1, 0));
    }
}
