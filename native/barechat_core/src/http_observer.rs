// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The one observer of the matrix HTTP client's requests.
//!
//! purpose: when a send "is being sent" and shows no progress, say which
//!   request the core is actually on (send / upload / keys_claim / to_device
//!   ...), how long it has been in flight, the status it last got, and how the
//!   latest finished requests went. Measured facts only, no behaviour change.
//! hook: matrix-sdk wraps every request in an `info` span `send` (target
//!   `matrix_sdk::http_client`) that records `method`, the query-free `uri`
//!   and, per attempt, `status`; a `debug` event `Sending request` carries
//!   `num_attempt`. [`ObserverLayer`] is a tracing layer on exactly that span,
//!   installed by `init_logging` (the one init both the console binary and the
//!   app FFI call), so it needs no second client builder and no vendor edit.
//! limit: the SDK does not record the Retry-After header anywhere, so a 429 is
//!   visible only as status 429 plus the attempt count, never as seconds.
//! privacy: only the endpoint class derived from the path is kept; no host,
//!   query, token, user/room/event id ever reaches the observer's state.

use std::collections::{HashMap, VecDeque};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

/// How many finished requests the observer remembers.
pub(crate) const RING_CAP: usize = 12;
/// Longest snapshot text, in characters.
pub(crate) const SNAPSHOT_MAX_CHARS: usize = 400;

const SDK_TARGET: &str = "matrix_sdk::http_client";
const SDK_SPAN: &str = "send";

/// purpose: the endpoint class of a request, from its method and path only.
/// input: HTTP method, request path (a full URL is accepted; scheme, host and
///   query are dropped).
/// output: one of send, upload, keys_claim, keys_query, keys_upload, to_device,
///   sync, other.
pub(crate) fn classify(method: &str, uri_or_path: &str) -> &'static str {
    let p = path_only(uri_or_path);
    if p.contains("/keys/claim") {
        "keys_claim"
    } else if p.contains("/keys/query") {
        "keys_query"
    } else if p.contains("/keys/upload") {
        "keys_upload"
    } else if p.contains("/sendToDevice/") {
        "to_device"
    } else if p.contains("/media/") && p.ends_with("/upload") || p.contains("/media/") && p.contains("/upload/") {
        "upload"
    } else if p.ends_with("/sync") {
        "sync"
    } else if method.eq_ignore_ascii_case("PUT") && p.contains("/rooms/") && p.contains("/send/") {
        "send"
    } else {
        "other"
    }
}

fn path_only(uri: &str) -> &str {
    let no_query = uri.split(['?', '#']).next().unwrap_or("");
    match no_query.find("://") {
        Some(i) => {
            let rest = &no_query[i + 3..];
            rest.find('/').map_or("/", |j| &rest[j..])
        }
        None => no_query,
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Finished {
    pub method: String,
    pub class: &'static str,
    pub status: Option<u16>,
    pub millis: u64,
    pub attempts: u64,
}

#[derive(Debug)]
struct InFlight {
    method: String,
    class: &'static str,
    started: Instant,
    attempts: u64,
    last_status: Option<u16>,
}

#[derive(Default)]
struct State {
    done: VecDeque<Finished>,
    flying: HashMap<u64, InFlight>,
}

/// purpose: the request log; one per process via [`global`], or standalone in tests.
#[derive(Default)]
pub(crate) struct HttpObserver {
    state: Mutex<State>,
}

impl HttpObserver {
    fn lock(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|p| p.into_inner())
    }

    fn open(&self, span: u64, now: Instant) {
        self.lock().flying.insert(span, InFlight { method: String::new(), class: "other", started: now, attempts: 0, last_status: None });
    }

    fn set_request(&self, span: u64, method: Option<&str>, uri: Option<&str>) {
        if let Some(f) = self.lock().flying.get_mut(&span) {
            if let Some(m) = method { f.method = m.to_owned(); }
            if let Some(u) = uri { f.class = classify(&f.method, u); }
        }
    }

    fn set_status(&self, span: u64, status: u16) {
        if let Some(f) = self.lock().flying.get_mut(&span) { f.last_status = Some(status); }
    }

    fn attempt(&self, span: u64, n: u64) {
        if let Some(f) = self.lock().flying.get_mut(&span) { f.attempts = f.attempts.max(n); }
    }

    fn close(&self, span: u64, now: Instant) {
        let mut st = self.lock();
        if let Some(f) = st.flying.remove(&span) {
            if st.done.len() == RING_CAP { st.done.pop_front(); }
            st.done.push_back(Finished {
                method: f.method, class: f.class, status: f.last_status,
                millis: now.saturating_duration_since(f.started).as_millis() as u64,
                attempts: f.attempts,
            });
        }
    }

    /// purpose: the finished requests (oldest first) and the in-flight ones
    ///   with their age at `now`.
    pub(crate) fn recent(&self, now: Instant) -> (Vec<Finished>, Vec<(String, &'static str, u64, u64, Option<u16>)>) {
        let st = self.lock();
        let mut fly: Vec<_> = st.flying.values()
            .map(|f| (f.method.clone(), f.class, now.saturating_duration_since(f.started).as_millis() as u64, f.attempts, f.last_status))
            .collect();
        fly.sort_by_key(|f| std::cmp::Reverse(f.2));
        (st.done.iter().cloned().collect(), fly)
    }

    /// purpose: ", last requests: ..." text for a stalled-send message, oldest
    ///   first, in-flight last; the oldest entries drop out to stay within
    ///   [`SNAPSHOT_MAX_CHARS`].
    pub(crate) fn snapshot_at(&self, now: Instant) -> String {
        let (done, fly) = self.recent(now);
        let mut items: Vec<String> = done.iter().map(|d| {
            let status = d.status.map_or("no response".to_string(), |s| s.to_string());
            let tries = if d.attempts > 1 { format!(" x{}", d.attempts) } else { String::new() };
            format!("{} {} {}{} {}ms", d.method, d.class, status, tries, d.millis)
        }).collect();
        items.extend(fly.iter().map(|(m, c, ms, tries, last)| {
            let mut extra = Vec::new();
            if *tries > 1 { extra.push(format!("try {tries}")); }
            if let Some(s) = last { extra.push(format!("last status {s}")); }
            let extra = if extra.is_empty() { String::new() } else { format!(" ({})", extra.join(", ")) };
            format!("{m} {c} in flight {ms}ms{extra}")
        }));
        if items.is_empty() { return "last requests: none seen".to_string(); }
        let head = "last requests: ";
        let mut kept: Vec<&str> = Vec::new();
        let mut len = head.chars().count();
        for it in items.iter().rev() {
            let add = it.chars().count() + if kept.is_empty() { 0 } else { 2 };
            if len + add > SNAPSHOT_MAX_CHARS { break; }
            len += add;
            kept.push(it);
        }
        if kept.is_empty() { kept.push(&items[items.len() - 1]); }
        kept.reverse();
        let text = format!("{head}{}", kept.join("; "));
        text.chars().take(SNAPSHOT_MAX_CHARS).collect()
    }
}

/// purpose: the process-wide observer the installed layer feeds.
pub(crate) fn global() -> &'static Arc<HttpObserver> {
    static G: OnceLock<Arc<HttpObserver>> = OnceLock::new();
    G.get_or_init(|| Arc::new(HttpObserver::default()))
}

/// purpose: snapshot of the process-wide observer, for stalled-send messages.
pub fn recent_requests_line() -> String {
    global().snapshot_at(Instant::now())
}

/// purpose: tracing layer feeding an [`HttpObserver`] from the SDK's request span.
pub(crate) struct ObserverLayer(pub(crate) Arc<HttpObserver>);

#[derive(Default)]
struct Fields { method: Option<String>, uri: Option<String>, status: Option<u64>, attempt: Option<u64> }

impl tracing::field::Visit for Fields {
    fn record_str(&mut self, f: &tracing::field::Field, v: &str) {
        match f.name() { "uri" => self.uri = Some(v.to_owned()), "method" => self.method = Some(v.to_owned()), _ => {} }
    }
    fn record_u64(&mut self, f: &tracing::field::Field, v: u64) {
        match f.name() { "status" => self.status = Some(v), "num_attempt" => self.attempt = Some(v), _ => {} }
    }
    fn record_debug(&mut self, f: &tracing::field::Field, v: &dyn std::fmt::Debug) {
        if f.name() == "method" { self.method = Some(format!("{v:?}")); }
    }
}

fn is_request_span(meta: &tracing::Metadata<'_>) -> bool {
    meta.name() == SDK_SPAN && meta.target() == SDK_TARGET
}

impl<S> tracing_subscriber::Layer<S> for ObserverLayer
where
    S: tracing::Subscriber + for<'a> tracing_subscriber::registry::LookupSpan<'a>,
{
    fn on_new_span(&self, attrs: &tracing::span::Attributes<'_>, id: &tracing::span::Id, _ctx: tracing_subscriber::layer::Context<'_, S>) {
        if !is_request_span(attrs.metadata()) { return; }
        self.0.open(id.into_u64(), Instant::now());
        let mut f = Fields::default();
        attrs.record(&mut f);
        self.0.set_request(id.into_u64(), f.method.as_deref(), f.uri.as_deref());
    }

    fn on_record(&self, id: &tracing::span::Id, values: &tracing::span::Record<'_>, ctx: tracing_subscriber::layer::Context<'_, S>) {
        if !ctx.span(id).is_some_and(|s| is_request_span(s.metadata())) { return; }
        let mut f = Fields::default();
        values.record(&mut f);
        self.0.set_request(id.into_u64(), f.method.as_deref(), f.uri.as_deref());
        if let Some(s) = f.status { self.0.set_status(id.into_u64(), s as u16); }
    }

    fn on_event(&self, event: &tracing::Event<'_>, ctx: tracing_subscriber::layer::Context<'_, S>) {
        let mut f = Fields::default();
        event.record(&mut f);
        let Some(n) = f.attempt else { return };
        if let Some(span) = ctx.event_span(event) {
            for s in span.scope() {
                if is_request_span(s.metadata()) { self.0.attempt(s.id().into_u64(), n); break; }
            }
        }
    }

    fn on_close(&self, id: tracing::span::Id, _ctx: tracing_subscriber::layer::Context<'_, S>) {
        self.0.close(id.into_u64(), Instant::now());
    }
}
