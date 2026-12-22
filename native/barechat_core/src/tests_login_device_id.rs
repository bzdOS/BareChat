// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Every NEW session must carry a client-chosen, unique device_id.
//
// A test stand was measured answering `DEVICE1` to every login that did not
// send a device_id. The second login of the same user then reused DEVICE1
// with brand-new E2EE keys, and peers (matrix-sdk-crypto) rightly refused the
// "changed" keys of a known device: after log-out/log-in nothing decrypted.
// The fix is client-side: password login, SSO login token and registration
// each send their own random device_id.
//
// The fake homeserver below behaves like that stand: no device_id in the
// request -> "DEVICE1"; otherwise the id sent is echoed back.
//
// Run with http_proxy/https_proxy unset (127.0.0.1 only, no external network).

use std::ffi::{CStr, CString};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::process::Command;
use std::ptr;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::{
    barechat_auth_poll, barechat_destroy, barechat_free_string, barechat_init, barechat_login,
    barechat_login_with_token, barechat_register,
};

/// (path, parsed JSON body) of every POST the fake server saw.
type Seen = Arc<Mutex<Vec<(String, serde_json::Value)>>>;

fn handle_conn(mut sock: TcpStream, seen: Seen) {
    let mut buf: Vec<u8> = Vec::new();
    let mut chunk = [0u8; 4096];
    loop {
        let head_end = loop {
            if let Some(i) = buf.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
            match sock.read(&mut chunk) {
                Ok(0) | Err(_) => return,
                Ok(n) => buf.extend_from_slice(&chunk[..n]),
            }
        };
        let head = String::from_utf8_lossy(&buf[..head_end]).to_string();
        let len = head
            .lines()
            .find_map(|l| l.to_ascii_lowercase().strip_prefix("content-length:").map(|v| v.trim().parse::<usize>().unwrap_or(0)))
            .unwrap_or(0);
        while buf.len() < head_end + len {
            match sock.read(&mut chunk) {
                Ok(0) | Err(_) => return,
                Ok(n) => buf.extend_from_slice(&chunk[..n]),
            }
        }
        let body_bytes = buf[head_end..head_end + len].to_vec();
        buf.drain(..head_end + len);
        let mut first = head.lines().next().unwrap_or("").split_whitespace();
        let method = first.next().unwrap_or("");
        let path = first.next().unwrap_or("").to_string();
        let body_json: serde_json::Value = serde_json::from_slice(&body_bytes).unwrap_or(serde_json::Value::Null);
        let reply = if method == "POST" && (path.contains("/login") || path.contains("/register")) {
            seen.lock().unwrap().push((path.clone(), body_json.clone()));
            // A slow answer, as on a loaded machine: the poll sees the request
            // in flight ({"phase":"request"}) before it sees the outcome.
            std::thread::sleep(Duration::from_millis(500));
            let device = body_json.get("device_id").and_then(|d| d.as_str()).unwrap_or("DEVICE1");
            serde_json::json!({"user_id": "@u:localhost", "access_token": "tok", "device_id": device}).to_string()
        } else if path.contains("/login") {
            r#"{"flows":[{"type":"m.login.password"}]}"#.to_string()
        } else {
            r#"{"versions":["v1.1"],"unstable_features":{}}"#.to_string()
        };
        let resp = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{}",
            reply.len(), reply
        );
        if sock.write_all(resp.as_bytes()).is_err() { return; }
    }
}

fn start_server() -> (String, Seen) {
    let listener = TcpListener::bind("127.0.0.1:0").expect("bind fake homeserver");
    let url = format!("http://{}", listener.local_addr().unwrap());
    let seen: Seen = Arc::new(Mutex::new(Vec::new()));
    let seen2 = seen.clone();
    std::thread::spawn(move || {
        for s in listener.incoming().flatten() {
            let seen = seen2.clone();
            std::thread::spawn(move || handle_conn(s, seen));
        }
    });
    (url, seen)
}

/// Poll the FFI until the auth task finishes; returns the JSON it reported.
/// `{}` and `{"phase":...}` are progress reports, not the outcome: the task is
/// finished only when the poll says `ok` or `error`.
fn wait_auth(handle: *mut crate::BareChatClient) -> serde_json::Value {
    let deadline = Instant::now() + Duration::from_secs(40);
    loop {
        let p = barechat_auth_poll(handle);
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
        barechat_free_string(p);
        let v: serde_json::Value = serde_json::from_str(&s).expect("poll json");
        if v.get("ok").is_some() || v.get("error").is_some() { return v; }
        assert!(Instant::now() < deadline, "auth did not finish");
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn session_device_id(handle: *mut crate::BareChatClient) -> String {
    let bc = unsafe { &*handle };
    bc.client.as_ref().expect("client attached").device_id().expect("device id").to_string()
}

/// Log in through the real FFI export; returns the device_id the session got.
fn ffi_login(hs: &str) -> String {
    let handle = barechat_init(ptr::null(), ptr::null());
    let (h, u, p) = (CString::new(hs).unwrap(), CString::new("u").unwrap(), CString::new("pw").unwrap());
    assert_eq!(barechat_login(handle, h.as_ptr(), u.as_ptr(), p.as_ptr()), 0);
    let r = wait_auth(handle);
    assert_eq!(r["ok"], serde_json::json!(true), "{r}");
    let id = session_device_id(handle);
    barechat_destroy(handle);
    id
}

fn sent_ids(seen: &Seen, path_part: &str) -> Vec<Option<String>> {
    seen.lock().unwrap().iter()
        .filter(|(p, _)| p.contains(path_part))
        .map(|(_, b)| b.get("device_id").and_then(|d| d.as_str()).map(str::to_owned))
        .collect()
}

#[test]
fn login_sends_device_id_and_two_logins_get_different_ones() {
    let (hs, seen) = start_server();
    let first = ffi_login(&hs);
    let second = ffi_login(&hs);
    let sent = sent_ids(&seen, "/login");
    assert_eq!(sent.len(), 2, "two POST /login expected: {sent:?}");
    // (a) the request carries a device_id, and the session got exactly it.
    let a = sent[0].clone().expect("first login request has no device_id");
    let b = sent[1].clone().expect("second login request has no device_id");
    assert!(!a.is_empty() && !b.is_empty());
    assert_eq!(first, a, "session must carry the id the client sent");
    assert_eq!(second, b);
    // (b) fresh id per login, so a peer never sees a known device_id with new keys.
    assert_ne!(a, b, "two logins sent the same device_id");
    assert_ne!(first, second, "two sessions ended up with the same device_id (stand's DEVICE1 bug)");
    assert_ne!(first, "DEVICE1");
}

#[test]
fn sso_login_token_and_register_send_a_device_id_too() {
    let (hs, seen) = start_server();
    let h = CString::new(hs.as_str()).unwrap();

    let handle = barechat_init(ptr::null(), ptr::null());
    let t = CString::new("logintoken").unwrap();
    assert_eq!(barechat_login_with_token(handle, h.as_ptr(), t.as_ptr()), 0);
    let r = wait_auth(handle);
    assert_eq!(r["ok"], serde_json::json!(true), "{r}");
    let sso = session_device_id(handle);
    barechat_destroy(handle);

    let handle = barechat_init(ptr::null(), ptr::null());
    let (u, p) = (CString::new("newuser").unwrap(), CString::new("pw").unwrap());
    assert_eq!(barechat_register(handle, h.as_ptr(), u.as_ptr(), p.as_ptr()), 0);
    let r = wait_auth(handle);
    assert_eq!(r["ok"], serde_json::json!(true), "{r}");
    let reg = session_device_id(handle);
    barechat_destroy(handle);

    let login_ids = sent_ids(&seen, "/login");
    let reg_ids = sent_ids(&seen, "/register");
    assert_eq!(login_ids.len(), 1, "{login_ids:?}");
    assert_eq!(reg_ids.len(), 1, "{reg_ids:?}");
    assert_eq!(login_ids[0].as_deref(), Some(sso.as_str()), "SSO login must send its own device_id");
    assert_eq!(reg_ids[0].as_deref(), Some(reg.as_str()), "registration must send its own device_id");
    assert_ne!(sso, "DEVICE1");
    assert_ne!(reg, "DEVICE1");
    assert_ne!(sso, reg);
}

// (c) the console keeps honouring an explicit --device-id.
#[test]
fn console_explicit_device_id_is_sent_verbatim() {
    let (hs, seen) = start_server();
    let out = Command::new(crate::console_repro::bc_console_bin())
        .args(["login", "u", "pw", "--device-id", "MYCONSOLE9"])
        .env("BARECHAT_HS", &hs)
        .env_remove("BARECHAT_DB_PATH")
        .output()
        .expect("run bc_console");
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    assert!(out.status.success(), "bc_console failed: {stdout} {}", String::from_utf8_lossy(&out.stderr));
    assert_eq!(sent_ids(&seen, "/login"), vec![Some("MYCONSOLE9".to_string())], "{stdout}");
    assert!(stdout.contains("MYCONSOLE9"), "{stdout}");
}
