// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

#[cfg(test)]
mod member_name_tests {
    use super::disambiguate_member_names;

    fn m(id: &str, n: Option<&str>, amb: bool) -> (String, Option<String>, bool) {
        (id.to_owned(), n.map(str::to_owned), amb)
    }

    #[test]
    fn spec_rule() {
        let got = disambiguate_member_names(&[
            m("@alice:example.org", Some("Alice"), false),
            m("@mallory:example.org", Some("Alice"), false),
            m("@bob:example.org", Some("Bob"), false),
            m("@eve:example.org", Some("@bob:example.org"), false),
            m("@carol:example.org", None, false),
            m("@dan:example.org", Some(""), false),
            m("@sdk:example.org", Some("Sam"), true),
        ]);
        assert_eq!(got[0].as_deref(), Some("Alice (@alice:example.org)"));
        assert_eq!(got[1].as_deref(), Some("Alice (@mallory:example.org)"));
        assert_eq!(got[2].as_deref(), Some("Bob"));
        assert_eq!(got[3].as_deref(), Some("@bob:example.org (@eve:example.org)"));
        assert_eq!(got[4], None);
        assert_eq!(got[5], None);
        assert_eq!(got[6].as_deref(), Some("Sam (@sdk:example.org)"));
    }
}

#[cfg(test)]
mod resolve_homeserver_tests {
    use super::{errcode_kind, resolve_homeserver};
    use std::sync::Arc;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    type Router = Arc<dyn Fn(&str) -> (u16, String) + Send + Sync>;

    /// A local HTTP server answering every request through `route(path)`.
    async fn serve(route: Router) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else { return };
                let route = route.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let mut got = String::new();
                    while !got.contains("\r\n\r\n") {
                        match sock.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => got.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    }
                    let path = got.split_whitespace().nth(1).unwrap_or("/").to_string();
                    let (code, body) = route(&path);
                    let resp = format!(
                        "HTTP/1.1 {code} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                });
            }
        });
        format!("http://{addr}")
    }

    const VERSIONS: &str = r#"{"versions":["v1.1"]}"#;

    /// A server whose well-known names `target` and which itself serves the API.
    async fn typed_server(target: String, versions_code: u16) -> String {
        serve(Arc::new(move |p: &str| {
            if p.starts_with("/.well-known/matrix/client") {
                (200, format!(r#"{{"m.homeserver":{{"base_url":"{target}"}}}}"#))
            } else if p.contains("/_matrix/client/versions") {
                (versions_code, if versions_code == 200 { VERSIONS.into() } else { "{}".into() })
            } else {
                (404, "{}".into())
            }
        }))
        .await
    }

    async fn forbidden_server() -> String {
        serve(Arc::new(|_: &str| (403, r#"{"errcode":"M_FORBIDDEN","error":"no"}"#.into()))).await
    }

    #[tokio::test]
    async fn typed_url_is_used_when_well_known_points_at_a_403_address() {
        let dead = forbidden_server().await;
        let typed = typed_server(dead.clone(), 200).await;
        let got = resolve_homeserver(&typed).await.expect("typed URL answers /versions");
        assert_eq!(got.trim_end_matches('/'), typed, "must keep the typed URL, not {dead}");
    }

    #[tokio::test]
    async fn both_failing_names_the_pointed_to_address_and_the_status() {
        let dead = forbidden_server().await;
        let typed = typed_server(dead.clone(), 403).await;
        let err = resolve_homeserver(&typed).await.expect_err("nothing answers");
        assert!(err.contains(&format!("The server pointed to {dead}")), "{err}");
        assert!(err.contains("HTTP 403"), "{err}");
        assert_eq!(errcode_kind(&err), Some("discovered_homeserver_failed"));
    }

    #[tokio::test]
    async fn http_5xx_text_is_classified_as_server_error() {
        use super::auth_error_kind;
        let m = "the server returned an error: [502] <non-json bytes>";
        assert_eq!(errcode_kind(m), Some("server_error"));
        assert_eq!(auth_error_kind(m), Some("server_error"));
        assert_eq!(errcode_kind("the server returned an error: [404] x"), None);
        assert_eq!(auth_error_kind("M_FORBIDDEN: Wrong password"), Some("wrong_password"));
    }

    #[tokio::test]
    async fn a_working_well_known_target_is_still_followed() {
        let good = serve(Arc::new(|p: &str| {
            if p.contains("/_matrix/client/versions") { (200, VERSIONS.into()) } else { (404, "{}".into()) }
        }))
        .await;
        let typed = typed_server(good.clone(), 200).await;
        let got = resolve_homeserver(&typed).await.expect("resolves");
        assert_eq!(got.trim_end_matches('/'), good);
    }
}

// REQ-ROOM-045: two overlapping calls of one op, each under its own caller-supplied job slot,
// both deliver their own result through the real exported entry point. The shared-slot case keeps
// its documented replacement behaviour.
#[cfg(test)]
mod job_slot_per_call_tests {
    use std::ffi::{CStr, CString};
    use std::io::{Read, Write};
    use std::net::TcpListener;

    /// A local homeserver stub: every connection is answered with a valid
    /// `/versions` body after `delay_ms`. Returns its base URL.
    fn stub_server(delay_ms: u64) -> String {
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        std::thread::spawn(move || {
            for conn in listener.incoming() {
                let Ok(mut sock) = conn else { return };
                std::thread::spawn(move || {
                    let mut buf = [0u8; 8192];
                    let mut got = String::new();
                    while !got.contains("\r\n\r\n") {
                        match sock.read(&mut buf) {
                            Ok(0) | Err(_) => return,
                            Ok(n) => got.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    }
                    std::thread::sleep(std::time::Duration::from_millis(delay_ms));
                    let body = r#"{"versions":["v1.1"]}"#;
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = sock.write_all(resp.as_bytes());
                });
            }
        });
        format!("http://{addr}")
    }

    fn start(h: *mut crate::BareChatClient, url: &str, op: &str) {
        let (u, o) = (CString::new(url).unwrap(), CString::new(op).unwrap());
        assert_eq!(crate::barechat_discover_homeserver(h, u.as_ptr(), o.as_ptr()), 0);
    }

    fn poll(h: *mut crate::BareChatClient, op: &str, wait_ms: u64) -> String {
        let c = CString::new(op).unwrap();
        for _ in 0..(wait_ms / 10) {
            let p = crate::sync_loop::barechat_job_poll(h, c.as_ptr());
            let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
            crate::ffi_util::barechat_free_string(p);
            if s != "{}" { return s; }
            std::thread::sleep(std::time::Duration::from_millis(10));
        }
        "{}".to_string()
    }

    #[test]
    fn discover_homeserver_with_own_slots_delivers_each_calls_own_result() {
        let slow = stub_server(400);
        let fast = stub_server(0);
        let h = crate::store::barechat_init(std::ptr::null(), std::ptr::null());
        start(h, &slow, "discover_homeserver:1");
        start(h, &fast, "discover_homeserver:2");
        let second = poll(h, "discover_homeserver:2", 5000);
        let first = poll(h, "discover_homeserver:1", 5000);
        crate::store::barechat_destroy(h);
        assert!(second.contains(fast.trim_start_matches("http://")), "second call got {second}");
        assert!(first.contains(slow.trim_start_matches("http://")), "first call got {first}");
    }

    #[test]
    fn discover_homeserver_under_one_shared_slot_keeps_replacing_the_older_job() {
        let slow = stub_server(400);
        let fast = stub_server(0);
        let h = crate::store::barechat_init(std::ptr::null(), std::ptr::null());
        start(h, &slow, "discover_homeserver");
        start(h, &fast, "discover_homeserver");
        let got = poll(h, "discover_homeserver", 5000);
        std::thread::sleep(std::time::Duration::from_millis(600));
        let late = poll(h, "discover_homeserver", 100);
        crate::store::barechat_destroy(h);
        assert!(got.contains(fast.trim_start_matches("http://")), "got {got}");
        assert!(!late.contains(slow.trim_start_matches("http://")), "older job must stay aborted, got {late}");
    }
}

#[cfg(test)]
mod session_file_write_tests {
    use super::*;

    fn sample() -> MatrixSession {
        MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: matrix_sdk::ruma::user_id!("@u:example.org").to_owned(),
                device_id: "DEV".into(),
            },
            tokens: matrix_sdk::SessionTokens {
                access_token: "tok-a".to_owned(),
                refresh_token: Some("tok-r".to_owned()),
            },
        }
    }

    fn tmp_dir(tag: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("bc_sessw_{tag}_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&d);
        std::fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn a_save_that_fails_keeps_the_previous_session_readable() {
        let d = tmp_dir("keep");
        let p = d.to_str().unwrap();
        save_session(p, "https://hs.example", &sample(), None);
        assert!(load_session(p, None).is_some(), "first save must load");
        // Block the temp file's name: the new write cannot even start.
        std::fs::create_dir(d.join("session.json.tmp")).unwrap();
        let mut newer = sample();
        newer.tokens.access_token = "tok-new".into();
        save_session(p, "https://hs.example", &newer, None);
        let kept = load_session(p, None).expect("previous session must survive a failed save");
        assert_eq!(kept.session.tokens.access_token, "tok-a");
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn a_successful_save_replaces_the_file_and_leaves_no_temp() {
        let d = tmp_dir("ok");
        let p = d.to_str().unwrap();
        save_session(p, "https://hs.example", &sample(), None);
        let mut newer = sample();
        newer.tokens.access_token = "tok-new".into();
        save_session(p, "https://hs.example", &newer, None);
        assert_eq!(load_session(p, None).unwrap().session.tokens.access_token, "tok-new");
        assert!(!d.join("session.json.tmp").exists());
        let _ = std::fs::remove_dir_all(&d);
    }

    #[test]
    fn a_failed_save_is_reported_with_its_reason() {
        let d = tmp_dir("err");
        std::fs::create_dir(d.join("session.json.tmp")).unwrap();
        let r = try_save_session(&d.join("session.json"), "https://hs.example", &sample(), None);
        assert!(r.is_err(), "blocked temp file must be an error, not silence");
        let _ = std::fs::remove_dir_all(&d);
    }
}

/// Joining a room through the homeserver names the servers to ask
/// (`server_name` query parameters of `POST /join/{roomIdOrAlias}`), and the
/// space hierarchy hands those names over per child. A hand-rolled raw-TCP
/// homeserver (the technique of `make_client_tests::serve_forever`) records the
/// request line of every call.
#[cfg(test)]
mod join_via_tests {
    use super::*;
    use serde_json::json;
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    async fn serve(listener: TcpListener, request_lines: Arc<Mutex<Vec<String>>>) {
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let request_lines = request_lines.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let mut pending = String::new();
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.find("\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    };
                    let head = pending[..header_end].to_string();
                    let len: usize = head.lines()
                        .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                        .and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + len {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.push_str(&String::from_utf8_lossy(&buf[..n])),
                        }
                    }
                    pending.drain(..header_end + len);
                    let line = head.lines().next().unwrap_or("").to_string();
                    request_lines.lock().unwrap().push(line.clone());
                    let body = if line.contains("/join/") {
                        "{\"room_id\":\"!child:far.example\"}"
                    } else {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}"
                    };
                    let resp = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{}",
                        body.len(), body);
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    async fn logged_in_client(hs: &str) -> Client {
        let client = Client::builder().homeserver_url(hs).build().await.expect("client builds offline");
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse("@joiner:near.example").unwrap(),
                device_id: "JOINDEV".into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok_join".to_owned(), refresh_token: None },
        }).await.expect("restore_session");
        client
    }

    // Matrix spec, "Joining rooms": a room the homeserver does not know is
    // joined over federation only when the request carries `server_name`.
    #[tokio::test]
    async fn join_request_carries_every_via_as_server_name() {
        let st = AccountState::shared();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs = format!("http://{}", listener.local_addr().unwrap());
        let seen = Arc::new(Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, seen.clone()));
        let client = logged_in_client(&hs).await;
        let via = vec!["far.example".to_string(), "other.example:8448".to_string(), "not a server".to_string()];
        let out = tokio::time::timeout(
            std::time::Duration::from_secs(30),
            join_with_via(&st, &client, "!child:far.example", &via),
        ).await.unwrap_or_else(|_| panic!("join hung; requests seen: {:?}", seen.lock().unwrap()));
        server.abort();
        assert!(out.is_ok(), "join failed: {:?}", out.err());
        let lines = seen.lock().unwrap();
        let join = lines.iter().find(|l| l.contains("/join/")).expect("a /join request was made");
        assert!(join.starts_with("POST "), "{join}");
        assert!(join.contains("server_name=far.example"), "{join}");
        assert!(join.contains("server_name=other.example:8448") || join.contains("server_name=other.example%3A8448"), "{join}");
        assert!(!join.contains("not%20a%20server") && !join.contains("not a server"), "invalid via must be dropped: {join}");
    }

    #[tokio::test]
    async fn join_without_via_sends_no_server_name() {
        let st = AccountState::shared();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs = format!("http://{}", listener.local_addr().unwrap());
        let seen = Arc::new(Mutex::new(Vec::new()));
        let server = tokio::spawn(serve(listener, seen.clone()));
        let client = logged_in_client(&hs).await;
        let out = tokio::time::timeout(
            std::time::Duration::from_secs(30),
            join_with_via(&st, &client, "!child:far.example", &[]),
        ).await.expect("join must not hang");
        server.abort();
        assert!(out.is_ok(), "join failed: {:?}", out.err());
        let lines = seen.lock().unwrap();
        let join = lines.iter().find(|l| l.contains("/join/")).expect("a /join request was made");
        assert!(!join.contains("server_name"), "{join}");
    }

    #[test]
    fn hierarchy_gives_each_child_the_via_of_its_parents_space_child_event() {
        let rooms: Vec<ruma::api::client::space::SpaceHierarchyRoomsChunk> = serde_json::from_value(json!([
            {"room_id": "!space:near.example", "num_joined_members": 1, "world_readable": false,
             "guest_can_join": false, "room_type": "m.space", "children_state": [
                {"type": "m.space.child", "state_key": "!far:far.example", "sender": "@a:s",
                 "origin_server_ts": 1, "content": {"via": ["far.example", "mirror.example"]}},
                {"type": "m.space.child", "state_key": "!bare:near.example", "sender": "@a:s",
                 "origin_server_ts": 1, "content": {}}]},
            {"room_id": "!far:far.example", "num_joined_members": 2, "world_readable": false,
             "guest_can_join": false, "children_state": []},
            {"room_id": "!bare:near.example", "num_joined_members": 2, "world_readable": false,
             "guest_can_join": false, "children_state": []}
        ])).unwrap();
        let out = hierarchy_to_json(&rooms, None, |_| false);
        let r = out["rooms"].as_array().unwrap();
        assert_eq!(r[0]["via"], json!([]));
        assert_eq!(r[1]["via"], json!(["far.example", "mirror.example"]));
        assert_eq!(r[2]["via"], json!([]));
    }
}

/// The first sync round must reach the poll slot without waiting for the
/// outgoing E2EE requests (keys upload, keys query). Own mock server on
/// 127.0.0.1: /sync answers at once with one invited room, /keys/upload and
/// /keys/query are held until the test releases them. The assertion is an
/// ordering, not a number of seconds: the payload must be published while the
/// crypto responses are still held, so a loaded host cannot make it flaky.
#[cfg(test)]
mod first_sync_publish_tests {
    use super::*;
    use std::ffi::CStr;
    use std::sync::{Arc, Mutex};
    use std::time::{Duration, Instant};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;
    use matrix_sdk::{SessionMeta, SessionTokens};

    /// Upper bound of a hold, only so a failing run cannot hang the mock.
    const HOLD_CAP: Duration = Duration::from_secs(40);
    /// How long the test waits for the payload while the crypto responses are held.
    const PAYLOAD_WAIT: Duration = Duration::from_secs(25);
    const INVITED: &str = "!invited:localhost";

    type Seen = Arc<Mutex<Vec<(Instant, String)>>>;

    fn sync_body(n: u64) -> String {
        if n > 1 {
            return format!("{{\"next_batch\":\"s{n}\"}}");
        }
        serde_json::json!({
            "next_batch": "s1",
            "rooms": { "invite": { INVITED: { "invite_state": { "events": [
                { "type": "m.room.name", "state_key": "", "sender": "@bob:localhost",
                  "content": { "name": "Invited room" } },
                { "type": "m.room.member", "state_key": "@alice:localhost", "sender": "@bob:localhost",
                  "content": { "membership": "invite" } }
            ] } } } }
        }).to_string()
    }

    async fn hold(released: &std::sync::atomic::AtomicBool) {
        let until = Instant::now() + HOLD_CAP;
        while !released.load(std::sync::atomic::Ordering::SeqCst) && Instant::now() < until {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
    }

    async fn serve(listener: TcpListener, seen: Seen, released: Arc<std::sync::atomic::AtomicBool>) {
        let counter = Arc::new(std::sync::atomic::AtomicU64::new(0));
        loop {
            let (mut socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            let seen = seen.clone();
            let counter = counter.clone();
            let released = released.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let mut pending: Vec<u8> = Vec::new();
                loop {
                    let header_end = loop {
                        if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    };
                    let headers = String::from_utf8_lossy(&pending[..header_end]).to_string();
                    let clen: usize = headers.lines().find_map(|l| {
                        l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned())
                    }).and_then(|v| v.parse().ok()).unwrap_or(0);
                    while pending.len() < header_end + clen {
                        match socket.read(&mut buf).await {
                            Ok(0) | Err(_) => return,
                            Ok(n) => pending.extend_from_slice(&buf[..n]),
                        }
                    }
                    pending.drain(..header_end + clen);
                    let path = headers.lines().next().unwrap_or("").split_whitespace().nth(1).unwrap_or("").to_string();
                    seen.lock().unwrap().push((Instant::now(), path.clone()));
                    let mut status = "200 OK";
                    let body: String = if path.contains("/sync") {
                        sync_body(counter.fetch_add(1, std::sync::atomic::Ordering::SeqCst) + 1)
                    } else if path.contains("/keys/upload") {
                        hold(&released).await;
                        "{\"one_time_key_counts\":{\"signed_curve25519\":50}}".into()
                    } else if path.contains("/keys/query") {
                        hold(&released).await;
                        "{\"device_keys\":{}}".into()
                    } else if path.contains("/versions") {
                        "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}".into()
                    } else {
                        status = "404 Not Found";
                        "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".into()
                    };
                    let resp = format!(
                        "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
                        body.len());
                    if socket.write_all(resp.as_bytes()).await.is_err() { return; }
                }
            });
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn first_round_is_published_without_waiting_for_crypto_requests() {
        init_logging();
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let hs_url = format!("http://{}", listener.local_addr().unwrap());
        let seen: Seen = Arc::new(Mutex::new(Vec::new()));
        let released = Arc::new(std::sync::atomic::AtomicBool::new(false));
        let server = tokio::spawn(serve(listener, seen.clone(), released.clone()));
        let store = std::env::temp_dir().join(format!("bc_first_sync_{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&store);
        std::fs::create_dir_all(&store).unwrap();
        let store = store.to_str().unwrap().to_owned();
        let session = MatrixSession {
            meta: SessionMeta { user_id: UserId::parse("@alice:localhost").unwrap(), device_id: "FIRSTSYNC".into() },
            tokens: SessionTokens { access_token: "tok_first_sync".to_owned(), refresh_token: None },
        };
        save_session(&store, &hs_url, &session, None);
        let store_c = store.clone();
        let h = tokio::task::spawn_blocking(move || {
            let db_c = CString::new(store_c.as_str()).unwrap();
            barechat_init(db_c.as_ptr(), std::ptr::null()) as usize
        }).await.unwrap();
        assert!(h != 0, "barechat_init must succeed");

        let t0 = Instant::now();
        let rc = tokio::task::spawn_blocking(move || barechat_sync_start(h as *mut BareChatClient, std::ptr::null()))
            .await.unwrap();
        assert_eq!(rc, 0);
        let mut published: Option<String> = None;
        while t0.elapsed() < PAYLOAD_WAIT {
            let s = tokio::task::spawn_blocking(move || unsafe {
                let p = barechat_sync_poll(h as *mut BareChatClient);
                let s = CStr::from_ptr(p).to_string_lossy().to_string();
                barechat_free_string(p);
                s
            }).await.unwrap();
            if !s.is_empty() && s != "{}" { published = Some(s); break; }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let waited = t0.elapsed();
        // Ordering evidence: nothing has released the crypto responses yet.
        let payload_while_held = !released.load(std::sync::atomic::Ordering::SeqCst);
        let sync_at = seen.lock().unwrap().iter().find(|(_, p)| p.contains("/sync")).map(|(at, _)| at.duration_since(t0));
        eprintln!("[first-sync] /sync request at {sync_at:?}, payload at {waited:?}");
        released.store(true, std::sync::atomic::Ordering::SeqCst);
        // The crypto requests must still go out, only beside the round.
        let upload_deadline = Instant::now() + Duration::from_secs(5);
        while Instant::now() < upload_deadline
            && !seen.lock().unwrap().iter().any(|(_, p)| p.contains("/keys/upload"))
        {
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        let crypto_seen = seen.lock().unwrap().iter().any(|(_, p)| p.contains("/keys/upload"));
        let _ = tokio::task::spawn_blocking(move || barechat_destroy(h as *mut BareChatClient)).await;
        server.abort();
        let _ = std::fs::remove_dir_all(&store);

        let payload = published.unwrap_or_else(|| panic!(
            "no payload within {PAYLOAD_WAIT:?} while /keys/upload and /keys/query are held \
             (/sync request at {sync_at:?}); the first sync is held behind crypto requests"));
        assert!(payload.contains(INVITED), "payload lacks the invited room: {payload}");
        assert!(payload_while_held, "payload only after the crypto responses were released");
        assert!(crypto_seen, "keys/upload was never sent: E2EE keys must still go out");
        eprintln!("[first-sync] payload published after {waited:?}");
    }
}
