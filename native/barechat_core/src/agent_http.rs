// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;
use std::time::Duration;

// START_AGENT_HTTP
// purpose: The HTTP transport of the agent chat (REQ-MISC-035): ONE request to
//   an LLM provider with a wait for the response headers, a silence limit
//   between body chunks, and an abort by job id. It moved here from
//   lib/barechat/agent/domain/agent_client.dart; Dart keeps the request
//   shapes, the tool loop and the reading of the reply body.
// context: the API key travels only inside the request's `headers`, in memory.
//   Nothing here logs, traces or returns a header or a body of an error
//   response; `error_detail` is a fixed word, never text of the failure.
// END_AGENT_HTTP

/// Request of one provider call, the JSON `barechat_agent_http_start` takes.
#[derive(serde::Deserialize)]
struct AgentHttpRequest {
    method: String,
    url: String,
    #[serde(default)]
    headers: std::collections::BTreeMap<String, String>,
    #[serde(default)]
    body: Option<serde_json::Value>,
    headers_timeout_ms: u64,
    idle_timeout_ms: u64,
    /// True for OpenCode Go: its HTTP 403 means "no active Go subscription",
    /// for every other provider a 403 is a bad key.
    #[serde(default)]
    no_subscription_on_403: bool,
}

/// How a call failed. The wire names are the `error_kind` of the answer.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum AgentHttpErrorKind {
    BadKey,
    Network,
    Http,
    NoSubscription,
    Timeout,
    Aborted,
}

impl AgentHttpErrorKind {
    fn wire(self) -> &'static str {
        match self {
            Self::BadKey => "bad_key",
            Self::Network => "network",
            Self::Http => "http",
            Self::NoSubscription => "no_subscription",
            Self::Timeout => "timeout",
            Self::Aborted => "aborted",
        }
    }
}

/// purpose: The one rule that turns an HTTP status into a failure kind (ported
///   from AgentClient._call: 403 of OpenCode Go -> no subscription; 401 and any
///   other 403 -> bad key; any other status outside 200..=299 -> http).
/// input: status: u16; go_403: the request's `no_subscription_on_403`.
/// output: None for a 2xx status, else the kind.
/// sideEffects: none.
pub(crate) fn status_kind(status: u16, go_403: bool) -> Option<AgentHttpErrorKind> {
    if status == 403 && go_403 {
        return Some(AgentHttpErrorKind::NoSubscription);
    }
    if status == 401 || status == 403 {
        return Some(AgentHttpErrorKind::BadKey);
    }
    if !(200..300).contains(&status) {
        return Some(AgentHttpErrorKind::Http);
    }
    None
}

fn failure(kind: AgentHttpErrorKind, status: Option<u16>, detail: &str) -> String {
    serde_json::json!({
        "ok": false,
        "status": status,
        "body": serde_json::Value::Null,
        "error_kind": kind.wire(),
        "error_detail": detail,
    })
    .to_string()
}

/// A fixed word for a transport failure; never the error's own text (it can
/// name the URL).
fn transport_detail(e: &reqwest::Error) -> &'static str {
    if e.is_timeout() { "timeout" }
    else if e.is_connect() { "connect" }
    else if e.is_builder() { "request" }
    else if e.is_body() || e.is_decode() { "body" }
    else { "request" }
}

/// purpose: Perform ONE provider request and answer as JSON `{ok, status,
///   body, error_kind, error_detail}`. Waits at most `headers_timeout_ms` for
///   the response headers and `idle_timeout_ms` between two body chunks (the
///   timer restarts on every chunk); on expiry the request is dropped (the
///   connection closes) and the answer is `timeout`. No retry. A body that is
///   not JSON is `null` with ok true; an error response never carries its body.
/// input: request_json: the request (see [`AgentHttpRequest`]).
/// output: the answer JSON; always valid, never an Err.
/// sideEffects: one network request; dropped (aborted) when the job is.
pub(crate) async fn run_agent_http(request_json: String) -> String {
    let req: AgentHttpRequest = match serde_json::from_str(&request_json) {
        Ok(r) => r,
        Err(_) => return failure(AgentHttpErrorKind::Network, None, "bad request"),
    };
    let Ok(method) = reqwest::Method::from_bytes(req.method.as_bytes()) else {
        return failure(AgentHttpErrorKind::Network, None, "bad request");
    };
    // A local agent over http:// works on a system without root certificates.
    // A redirect is returned as the answer, not followed.
    let builder = || reqwest::Client::builder().redirect(reqwest::redirect::Policy::none());
    let client = match crate::client_build::build_http(&req.url, builder) {
        Ok(client) => client,
        Err(why) => return failure(AgentHttpErrorKind::Network, None, &why),
    };
    let mut builder = client.request(method, req.url.as_str());
    for (k, v) in &req.headers {
        builder = builder.header(k.as_str(), v.as_str());
    }
    if let Some(b) = &req.body {
        match serde_json::to_vec(b) {
            Ok(bytes) => builder = builder.body(bytes),
            Err(_) => return failure(AgentHttpErrorKind::Network, None, "bad request"),
        }
    }
    let headers_wait = Duration::from_millis(req.headers_timeout_ms);
    let idle_wait = Duration::from_millis(req.idle_timeout_ms);
    let mut resp = match tokio::time::timeout(headers_wait, builder.send()).await {
        Err(_) => return failure(AgentHttpErrorKind::Timeout, None, "headers"),
        Ok(Err(e)) => {
            let kind = if e.is_timeout() { AgentHttpErrorKind::Timeout } else { AgentHttpErrorKind::Network };
            return failure(kind, None, transport_detail(&e));
        }
        Ok(Ok(r)) => r,
    };
    let status = resp.status().as_u16();
    let mut bytes: Vec<u8> = Vec::new();
    loop {
        match tokio::time::timeout(idle_wait, resp.chunk()).await {
            Err(_) => return failure(AgentHttpErrorKind::Timeout, Some(status), "idle"),
            Ok(Err(e)) => return failure(AgentHttpErrorKind::Network, Some(status), transport_detail(&e)),
            Ok(Ok(None)) => break,
            Ok(Ok(Some(c))) => bytes.extend_from_slice(&c),
        }
    }
    if let Some(kind) = status_kind(status, req.no_subscription_on_403) {
        return failure(kind, Some(status), "status");
    }
    let body = serde_json::from_slice::<serde_json::Value>(&bytes).ok();
    serde_json::json!({
        "ok": true,
        "status": status,
        "body": body,
        "error_kind": serde_json::Value::Null,
        "error_detail": serde_json::Value::Null,
    })
    .to_string()
}

/// Non-blocking provider call: copies the request, returns 0 at once and runs
/// the request as a job under `op` (unique per call), polled with
/// `barechat_job_poll`; the result is the JSON of [`run_agent_http`]. Needs a
/// handle but no signed-in account.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_agent_http_start(
    handle: *mut BareChatClient,
    request_json: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = unsafe { cstr(op) }.to_owned();
    let request = unsafe { cstr(request_json) }.to_owned();
    spawn_async_job(bc, &op_name, async move { Ok(run_agent_http(request).await) })
}

/// Aborts the provider call running under `op`: the request is dropped, its
/// connection closes, and the job's result becomes `error_kind:"aborted"`.
/// Returns 1 when a running call was aborted, 0 when there was none (unknown
/// op, or already finished).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_agent_http_cancel(handle: *mut BareChatClient, op: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = unsafe { cstr(op) }.to_owned();
    cancel_agent_http(bc, &op_name)
}

pub(crate) fn cancel_agent_http(bc: &BareChatClient, op: &str) -> i32 {
    let Ok(jobs) = bc.jobs.lock() else { return 0 };
    let Some(slot) = jobs.get(op) else { return 0 };
    let Ok(mut st) = slot.state.lock() else { return 0 };
    if st.result.is_some() || st.error.is_some() {
        return 0;
    }
    slot.task.abort();
    st.result = Some(failure(AgentHttpErrorKind::Aborted, None, "aborted"));
    1
}
