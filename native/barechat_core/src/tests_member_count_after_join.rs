// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// Member counts right after the user accepted an invite: B created the room
/// and invited A, A joined, the room has 2 joined members. Both the list row
/// (`room_to_json_async`) and the sync tick JSON (`joined_room_json_async`)
/// must say 2, with and without a room summary on the join sync.
#[cfg(test)]
mod member_count_after_join_tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use std::time::Duration;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    const ROOM: &str = "!afterjoin:localhost";

    async fn serve(listener: TcpListener, body: Arc<Mutex<String>>, members_delay: Arc<Mutex<Duration>>, members_hits: Arc<std::sync::atomic::AtomicUsize>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let body = body.clone();
            let members_delay = members_delay.clone();
            let members_hits = members_hits.clone();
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
                    let is_members = path.contains("/members");
                    if is_members {
                        members_hits.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                        let d = *members_delay.lock().unwrap();
                        if !d.is_zero() { tokio::time::sleep(d).await; }
                    }
                    let out = if is_members {
                        // GET /rooms/{id}/members: the server's full member list.
                        // Unlike sync events, these carry a room_id.
                        let mut a = member(1, "@bob:localhost", "join");
                        let mut b = member(2, "@alice:localhost", "join");
                        a["room_id"] = serde_json::json!(ROOM);
                        b["room_id"] = serde_json::json!(ROOM);
                        serde_json::json!({ "chunk": [a, b] }).to_string()
                    } else if path.contains("/sync") {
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

    fn stripped(user: &str, membership: &str) -> serde_json::Value {
        serde_json::json!({
            "type": "m.room.member", "state_key": user, "sender": user,
            "content": { "membership": membership },
        })
    }

    fn invite_body() -> String {
        serde_json::json!({ "next_batch": "s1", "rooms": { "invite": { ROOM: { "invite_state": { "events": [
            stripped("@bob:localhost", "join"),
            serde_json::json!({ "type": "m.room.member", "state_key": "@alice:localhost", "sender": "@bob:localhost",
                "content": { "membership": "invite" } }),
        ] } } } } }).to_string()
    }

    /// The join sync as a server sends it: B join, A join; `summary` is the
    /// joined count (None = summary omitted).
    fn join_body(summary: Option<u64>, state_members: bool) -> String {
        let evs = vec![
            member(1, "@bob:localhost", "join"),
            member(2, "@alice:localhost", "join"),
        ];
        let mut room = if state_members {
            serde_json::json!({ "state": { "events": evs }, "timeline": { "events": [], "limited": false } })
        } else {
            serde_json::json!({ "timeline": { "events": evs, "limited": false } })
        };
        if let Some(j) = summary {
            room["summary"] = serde_json::json!({ "m.joined_member_count": j, "m.invited_member_count": 0 });
        }
        serde_json::json!({ "next_batch": "s2", "rooms": { "join": { ROOM: room } } }).to_string()
    }

    /// The join sync of a lazy-loading server: only the joiner's own member
    /// event (plus no summary), the creator B is not listed.
    fn join_body_lazy_own_only() -> String {
        serde_json::json!({ "next_batch": "s2", "rooms": { "join": { ROOM: {
            "timeline": { "events": [member(2, "@alice:localhost", "join")], "limited": false }
        } } } }).to_string()
    }

    struct Rig { client: Client, body: Arc<Mutex<String>>, members_delay: Arc<Mutex<Duration>>, members_hits: Arc<std::sync::atomic::AtomicUsize>, server: tokio::task::JoinHandle<()>, dir: std::path::PathBuf }

    async fn rig(label: &str) -> Rig {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let body = Arc::new(Mutex::new(String::new()));
        let members_delay = Arc::new(Mutex::new(Duration::ZERO));
        let members_hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let server = tokio::spawn(serve(listener, body.clone(), members_delay.clone(), members_hits.clone()));
        let dir = std::env::temp_dir().join(format!("bc_mc_after_join_{label}"));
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
                device_id: format!("AJ{label}").as_str().into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_aj".into(), refresh_token: None },
        }).await.unwrap();
        Rig { client, body, members_delay, members_hits, server, dir }
    }

    /// Invite sync, then the join sync. Returns (sync-tick JSON, list-row JSON,
    /// SDK joined count) after the join.
    async fn invite_then_join(label: &str, join: String) -> (serde_json::Value, serde_json::Value, u64) {
        let r = rig(label).await;
        let st = AccountState::shared();
        let id = RoomId::parse(ROOM).unwrap();
        *r.body.lock().unwrap() = invite_body();
        tokio::time::timeout(Duration::from_secs(60),
            r.client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))))
            .await.expect("sync timed out").expect("sync failed");
        let inv = r.client.get_room(&id).expect("invited room");
        eprintln!("INVITED state={:?} joined={}", inv.state(), inv.joined_members_count());
        *r.body.lock().unwrap() = join;
        let before = member_count_snapshot(&r.client);
        let resp = tokio::time::timeout(Duration::from_secs(60),
            r.client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))))
            .await.expect("sync timed out").expect("sync failed");
        let update = resp.rooms.joined.get(&id).expect("room in join delta");
        let room = r.client.get_room(&id).expect("room");
        let tick = joined_room_json_async(&st, &r.client, &room, update, before.get(&id).copied()).await;
        let row = room_to_json_async(&st, &r.client, &room).await;
        let sdk = room.joined_members_count();
        eprintln!("AFTERJOIN[{label}] sdk_joined={sdk} tick={} row={} local_join={:?}",
            tick["member_count"], row["member_count"],
            room.members_no_sync(RoomMemberships::JOIN).await.map(|m| m.len()));
        r.server.abort();
        let _ = std::fs::remove_dir_all(&r.dir);
        (tick, row, sdk)
    }

    #[tokio::test]
    async fn join_with_summary_of_two_counts_two() {
        let (tick, row, _) = invite_then_join("sum2", join_body(Some(2), false)).await;
        assert_eq!(tick["member_count"], 2, "sync tick JSON");
        assert_eq!(row["member_count"], 2, "list row JSON");
    }

    #[tokio::test]
    async fn join_with_summary_of_one_still_counts_the_two_members_listed() {
        // a server whose summary lags the membership by one (own join not yet counted)
        let (tick, row, _) = invite_then_join("sum1", join_body(Some(1), false)).await;
        assert_eq!(tick["member_count"], 2, "sync tick JSON");
        assert_eq!(row["member_count"], 2, "list row JSON");
    }

    #[tokio::test]
    async fn join_without_summary_counts_two() {
        let (tick, row, _) = invite_then_join("nosum", join_body(None, false)).await;
        assert_eq!(tick["member_count"], 2, "sync tick JSON");
        assert_eq!(row["member_count"], 2, "list row JSON");
    }

    #[tokio::test]
    async fn join_without_summary_members_in_state_counts_two() {
        let (tick, row, _) = invite_then_join("nosumstate", join_body(None, true)).await;
        assert_eq!(tick["member_count"], 2, "sync tick JSON");
        assert_eq!(row["member_count"], 2, "list row JSON");
    }

    /// Invite sync, then the join sync; returns the rig, the join response and
    /// the tick JSON with how long the tick took.
    async fn join_tick(label: &str, join: String, delay: Duration)
        -> (Rig, matrix_sdk::sync::SyncResponse, serde_json::Value, Duration)
    {
        let r = rig(label).await;
        *r.members_delay.lock().unwrap() = delay;
        let id = RoomId::parse(ROOM).unwrap();
        *r.body.lock().unwrap() = invite_body();
        tokio::time::timeout(Duration::from_secs(60),
            r.client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))))
            .await.expect("sync timed out").expect("sync failed");
        *r.body.lock().unwrap() = join;
        let before = member_count_snapshot(&r.client);
        let resp = tokio::time::timeout(Duration::from_secs(60),
            r.client.sync_once(SyncSettings::default().timeout(Duration::from_secs(2))))
            .await.expect("sync timed out").expect("sync failed");
        let update = resp.rooms.joined.get(&id).expect("room in join delta");
        let room = r.client.get_room(&id).expect("room");
        let t0 = std::time::Instant::now();
        let tick = joined_room_json_async(&AccountState::shared(), &r.client, &room, update, before.get(&id).copied()).await;
        let took = t0.elapsed();
        (r, resp, tick, took)
    }

    /// The join sync lists only the joiner and has no summary, and the server
    /// answers /members after 3 s. The tick returns at once (no network), and
    /// the background recount then puts count 2 into the result slot and the
    /// list row; a second start for the same room while one is in flight is
    /// refused.
    #[tokio::test]
    async fn lazy_join_tick_does_not_wait_and_background_recount_counts_two() {
        let (r, resp, tick, took) = join_tick("lazyown", join_body_lazy_own_only(), Duration::from_secs(3)).await;
        let id = RoomId::parse(ROOM).unwrap();
        assert!(took < Duration::from_secs(1), "the tick waited {took:?} for /members");
        assert_eq!(r.members_hits.load(std::sync::atomic::Ordering::SeqCst), 0, "the tick itself asked the server");
        let room = r.client.get_room(&id).unwrap();
        assert!(member_fetch_wanted(&room, resp.rooms.joined.get(&id).unwrap(), &tick), "tick row {tick}");
        let st = AccountState::shared();
        let slot = Arc::new(Mutex::new(SyncState { next_batch: Some("s2".into()), result: None, error: None, status: Default::default(), wake_port: 0 }));
        let t0 = std::time::Instant::now();
        let handle = crate::sync_loop::spawn_member_recount(st.clone(), r.client.clone(), id.clone(), Some(slot.clone()), None)
            .expect("first recount starts");
        assert!(crate::sync_loop::spawn_member_recount(st.clone(), r.client.clone(), id.clone(), None, None).is_none(),
            "a second fetch for the same room must not start");
        tokio::time::timeout(Duration::from_secs(8), handle).await.expect("recount within 8 s").unwrap();
        assert!(t0.elapsed() >= Duration::from_secs(2), "the mock delay was not exercised");
        let payload: serde_json::Value = serde_json::from_str(slot.lock().unwrap().result.as_ref().expect("a room update was published")).unwrap();
        let row = payload["rooms"].as_array().unwrap().iter().find(|x| x["id"] == ROOM).expect("room in update").clone();
        assert_eq!(row["member_count"], 2, "published room update {payload}");
        assert_eq!(r.members_hits.load(std::sync::atomic::Ordering::SeqCst), 1, "one /members request");
        let list_row = room_to_json_async(&st, &r.client, &room).await;
        assert_eq!(list_row["member_count"], 2, "list row JSON");
        r.server.abort();
        let _ = std::fs::remove_dir_all(&r.dir);
    }

    /// A tick whose delta has no membership change makes no /members request
    /// and asks for none.
    #[tokio::test]
    async fn tick_without_a_membership_change_makes_no_members_request() {
        let body = serde_json::json!({ "next_batch": "s2", "rooms": { "join": { ROOM: {
            "timeline": { "events": [{
                "type": "m.room.message", "sender": "@bob:localhost", "event_id": "$msg1",
                "origin_server_ts": 1500, "content": { "msgtype": "m.text", "body": "hi" },
            }], "limited": false }
        } } } }).to_string();
        let (r, resp, tick, took) = join_tick("nochange", body, Duration::ZERO).await;
        let id = RoomId::parse(ROOM).unwrap();
        let room = r.client.get_room(&id).unwrap();
        assert!(!member_fetch_wanted(&room, resp.rooms.joined.get(&id).unwrap(), &tick), "tick row {tick}");
        tokio::time::sleep(Duration::from_millis(500)).await;
        assert_eq!(r.members_hits.load(std::sync::atomic::Ordering::SeqCst), 0, "a /members request was made (tick took {took:?})");
        r.server.abort();
        let _ = std::fs::remove_dir_all(&r.dir);
    }
}
