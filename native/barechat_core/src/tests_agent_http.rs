// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// REQ-MISC-035: the agent chat's HTTP transport, against a local fake provider
// (an in-test TCP server). Behaviour only: each test makes a real request and
// reads the answer JSON.
#[cfg(test)]
mod agent_http_tests {
    use super::*;
    use serde_json::{json, Value};
    use std::ffi::CString;
    use std::time::{Duration, Instant};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Routes by request path:
    /// /ok 200 JSON; /echo 200 JSON of the received x-api-key header and body;
    /// /401 /403 /500 empty answers with that status; /silent never answers;
    /// /stall sends the headers and half a body, then nothing.
    async fn serve(listener: TcpListener) {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else { return };
            tokio::spawn(async move {
                let mut pending: Vec<u8> = Vec::new();
                let mut buf = vec![0u8; 8192];
                let header_end = loop {
                    if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                    match sock.read(&mut buf).await {
                        Ok(0) | Err(_) => return,
                        Ok(n) => pending.extend_from_slice(&buf[..n]),
                    }
                };
                let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
                let clen: usize = head.lines()
                    .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                    .and_then(|v| v.parse().ok()).unwrap_or(0);
                while pending.len() < header_end + clen {
                    match sock.read(&mut buf).await {
                        Ok(0) | Err(_) => return,
                        Ok(n) => pending.extend_from_slice(&buf[..n]),
                    }
                }
                let body = String::from_utf8_lossy(&pending[header_end..header_end + clen]).to_string();
                let path = head.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("").to_owned();
                let key = head.lines()
                    .find_map(|l| l.to_lowercase().strip_prefix("x-api-key:").map(|v| v.trim().to_owned()))
                    .unwrap_or_default();
                let reply = |status: &str, out: &str| format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{out}",
                    out.len());
                let resp = match path.as_str() {
                    "/ok" => reply("200 OK", r#"{"content":[{"type":"text","text":"hi"}]}"#),
                    "/echo" => reply("200 OK", &json!({"key": key, "body": body}).to_string()),
                    "/notjson" => reply("200 OK", "<html>nope</html>"),
                    "/401" => reply("401 Unauthorized", r#"{"error":"secret-body"}"#),
                    "/403" => reply("403 Forbidden", "{}"),
                    "/500" => reply("500 Internal Server Error", "{}"),
                    "/moved" => "HTTP/1.1 307 Temporary Redirect\r\nLocation: /ok\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_string(),
                    "/silent" => { tokio::time::sleep(Duration::from_secs(60)).await; return; }
                    "/stall" => {
                        let _ = sock.write_all(
                            b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 100\r\n\r\n{\"a\":").await;
                        tokio::time::sleep(Duration::from_secs(60)).await;
                        return;
                    }
                    _ => reply("404 Not Found", "{}"),
                };
                let _ = sock.write_all(resp.as_bytes()).await;
            });
        }
    }

    async fn server() -> u16 {
        // The call honors the environment's proxy (as the Dart client did); the
        // fake provider is on loopback and must not be sent through one.
        // SAFETY: set before any request of this process reads it, same value always.
        unsafe { std::env::set_var("NO_PROXY", "127.0.0.1,localhost") };
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(serve(listener));
        port
    }

    fn request(port: u16, path: &str, headers_ms: u64, idle_ms: u64, go: bool) -> String {
        json!({
            "method": "POST",
            "url": format!("http://127.0.0.1:{port}{path}"),
            "headers": {"x-api-key": "sk-test-key", "content-type": "application/json"},
            "body": {"model": "m"},
            "headers_timeout_ms": headers_ms,
            "idle_timeout_ms": idle_ms,
            "no_subscription_on_403": go,
        }).to_string()
    }

    async fn call(port: u16, path: &str, headers_ms: u64, idle_ms: u64, go: bool) -> Value {
        let out = run_agent_http(request(port, path, headers_ms, idle_ms, go)).await;
        serde_json::from_str(&out).expect("the answer is always JSON")
    }

    #[tokio::test]
    async fn success_returns_the_json_body_and_forwards_key_and_body() {
        let port = server().await;
        let a = call(port, "/ok", 5000, 5000, false).await;
        assert_eq!(a["ok"], true);
        assert_eq!(a["status"], 200);
        assert_eq!(a["body"]["content"][0]["text"], "hi");
        assert!(a["error_kind"].is_null());
        let e = call(port, "/echo", 5000, 5000, false).await;
        assert_eq!(e["body"]["key"], "sk-test-key", "the header reaches the server");
        let sent: Value = serde_json::from_str(e["body"]["body"].as_str().unwrap()).unwrap();
        assert_eq!(sent, json!({"model": "m"}), "the request body reaches the server");
    }

    #[tokio::test]
    async fn a_2xx_that_is_not_json_is_ok_with_a_null_body() {
        let port = server().await;
        let a = call(port, "/notjson", 5000, 5000, false).await;
        assert_eq!(a["ok"], true);
        assert!(a["body"].is_null());
    }

    #[tokio::test]
    async fn status_401_is_bad_key_and_the_error_body_is_not_returned() {
        let port = server().await;
        let a = call(port, "/401", 5000, 5000, false).await;
        assert_eq!(a["ok"], false);
        assert_eq!(a["status"], 401);
        assert_eq!(a["error_kind"], "bad_key");
        assert!(a["body"].is_null());
        let text = a.to_string();
        assert!(!text.contains("secret-body") && !text.contains("sk-test-key"), "{text}");
    }

    #[tokio::test]
    async fn status_403_is_bad_key_but_no_subscription_for_opencode_go() {
        let port = server().await;
        let plain = call(port, "/403", 5000, 5000, false).await;
        assert_eq!(plain["error_kind"], "bad_key");
        assert_eq!(plain["status"], 403);
        let go = call(port, "/403", 5000, 5000, true).await;
        assert_eq!(go["error_kind"], "no_subscription");
        assert_eq!(go["status"], 403);
        // the marker changes nothing for 401
        let go401 = call(port, "/401", 5000, 5000, true).await;
        assert_eq!(go401["error_kind"], "bad_key");
    }

    #[tokio::test]
    async fn a_redirect_is_the_answer_and_is_not_followed() {
        let port = server().await;
        let a = call(port, "/moved", 5000, 5000, false).await;
        assert_eq!(a["ok"], false, "{a}");
        assert_eq!(a["status"], 307, "{a}");
    }

    #[tokio::test]
    async fn status_500_is_http_with_its_status() {
        let port = server().await;
        let a = call(port, "/500", 5000, 5000, false).await;
        assert_eq!(a["ok"], false);
        assert_eq!(a["error_kind"], "http");
        assert_eq!(a["status"], 500);
        let nf = call(port, "/nowhere", 5000, 5000, false).await;
        assert_eq!(nf["error_kind"], "http");
        assert_eq!(nf["status"], 404);
    }

    #[tokio::test]
    async fn headers_that_never_arrive_time_out_within_the_headers_limit() {
        let port = server().await;
        let t = Instant::now();
        let a = call(port, "/silent", 300, 60_000, false).await;
        let took = t.elapsed();
        assert_eq!(a["ok"], false);
        assert_eq!(a["error_kind"], "timeout");
        assert_eq!(a["error_detail"], "headers");
        assert!(took >= Duration::from_millis(300), "{took:?}");
        assert!(took < Duration::from_secs(5), "{took:?}");
    }

    #[tokio::test]
    async fn a_body_that_stalls_mid_stream_times_out_by_the_idle_limit() {
        let port = server().await;
        let t = Instant::now();
        // the headers limit is long: only the idle limit can end this call
        let a = call(port, "/stall", 60_000, 300, false).await;
        let took = t.elapsed();
        assert_eq!(a["ok"], false);
        assert_eq!(a["error_kind"], "timeout");
        assert_eq!(a["error_detail"], "idle");
        assert_eq!(a["status"], 200, "the headers had arrived");
        assert!(took < Duration::from_secs(5), "{took:?}");
    }

    #[tokio::test]
    async fn connection_refused_is_network() {
        let port = {
            let l = TcpListener::bind("127.0.0.1:0").await.unwrap();
            l.local_addr().unwrap().port()
        };
        let a = call(port, "/ok", 5000, 5000, false).await;
        assert_eq!(a["ok"], false);
        assert_eq!(a["error_kind"], "network");
        assert!(a["status"].is_null());
    }

    #[tokio::test]
    async fn an_unreadable_request_is_a_network_failure_not_a_panic() {
        let a: Value = serde_json::from_str(&run_agent_http("not json".to_owned()).await).unwrap();
        assert_eq!(a["error_kind"], "network");
    }

    /// The FFI path: start as a job, poll the result; cancel by job id.
    fn handle(rt: tokio::runtime::Runtime) -> *mut BareChatClient {
        Box::into_raw(Box::new(BareChatClient::for_tests(rt, None)))
    }

    fn poll(h: *mut BareChatClient, op: &str) -> Value {
        let o = CString::new(op).unwrap();
        let p = barechat_job_poll(h, o.as_ptr());
        let s = unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
        serde_json::from_str(&s).unwrap()
    }

    fn poll_until_done(h: *mut BareChatClient, op: &str) -> Value {
        for _ in 0..200 {
            let v = poll(h, op);
            if v.as_object().is_some_and(|o| !o.is_empty()) { return v; }
            std::thread::sleep(Duration::from_millis(25));
        }
        panic!("job {op} never finished");
    }

    #[test]
    fn the_job_returns_the_answer_through_job_poll() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let port = rt.block_on(server());
        let h = handle(rt);
        let req = CString::new(request(port, "/ok", 5000, 5000, false)).unwrap();
        let op = CString::new("agent_http:1").unwrap();
        assert_eq!(barechat_agent_http_start(h, req.as_ptr(), op.as_ptr()), 0);
        let a = poll_until_done(h, "agent_http:1");
        assert_eq!(a["ok"], true);
        assert_eq!(a["body"]["content"][0]["text"], "hi");
        // nothing to cancel once it has finished
        assert_eq!(barechat_agent_http_cancel(h, op.as_ptr()), 0);
        drop(unsafe { Box::from_raw(h) });
    }

    #[test]
    fn cancel_by_job_id_aborts_a_running_call() {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let port = rt.block_on(server());
        let h = handle(rt);
        let req = CString::new(request(port, "/silent", 60_000, 60_000, false)).unwrap();
        let op = CString::new("agent_http:2").unwrap();
        assert_eq!(barechat_agent_http_start(h, req.as_ptr(), op.as_ptr()), 0);
        assert_eq!(poll(h, "agent_http:2").as_object().unwrap().len(), 0, "still running");
        let t = Instant::now();
        assert_eq!(barechat_agent_http_cancel(h, op.as_ptr()), 1);
        let a = poll_until_done(h, "agent_http:2");
        assert!(t.elapsed() < Duration::from_secs(5));
        assert_eq!(a["ok"], false);
        assert_eq!(a["error_kind"], "aborted");
        let unknown = CString::new("agent_http:none").unwrap();
        assert_eq!(barechat_agent_http_cancel(h, unknown.as_ptr()), 0);
        drop(unsafe { Box::from_raw(h) });
    }

    #[test]
    fn status_kind_table() {
        use AgentHttpErrorKind::*;
        assert_eq!(status_kind(200, false), None);
        assert_eq!(status_kind(204, true), None);
        assert_eq!(status_kind(401, false), Some(BadKey));
        assert_eq!(status_kind(403, false), Some(BadKey));
        assert_eq!(status_kind(403, true), Some(NoSubscription));
        assert_eq!(status_kind(429, false), Some(Http));
        assert_eq!(status_kind(301, false), Some(Http));
        assert_eq!(status_kind(500, true), Some(Http));
    }
}
