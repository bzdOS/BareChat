// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── last error ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_last_error(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let msg = bc.last_error.lock().unwrap_or_else(|p| p.into_inner()).clone();
    CString::new(msg).unwrap_or_default().into_raw()
}

// ──────────────── init ────────────────

// Debug-only: set RUST_LOG (e.g. matrix_sdk_crypto=debug,matrix_sdk::encryption=trace)
// to trace exactly which internal await point a hang is stuck at. An explicit
// RUST_LOG always wins over the default below — `try_from_default_env()`
// only fails (triggering the fallback) when RUST_LOG is unset or unparsable.
//
// REQ-E2EE-022: without RUST_LOG, the crate-wide tracing_subscriber default
// passes ERROR only, so matrix-sdk's own warn!-level crypto-request failures
// (the exact class of bug behind REQ-E2EE-016/020 — a dropped verification
// request logged only at warn!) never reached the log at all. A prior pass
// (REDACTED-80) fixed this with a blanket `warn` fallback, which does raise
// the crypto warnings but also elevates every OTHER dependency's warn! (sqlx,
// hyper, rustls, tokio, ...) — noise that makes the real signal harder to
// find, which is its own way of hiding a warning. Narrowed here to per-target
// directives so only the two crates that actually emit the crypto-relevant
// warnings are raised, while everything else stays at the quiet ERROR-only
// default:
//   - `matrix_sdk_crypto` (matrix-sdk-crypto crate root: verification
//     machine, gossiping/key-request machine, session manager, identity
//     manager — where REQ-E2EE-016/020's dropped-request warn!s live)
//   - `matrix_sdk::encryption` (matrix-sdk's own encryption glue: backup
//     enable/download, key-bundle handling, one-time-key claiming)
//
// Checked for secret material before widening anything (required by
// REQ-E2EE-022): read every warn! call site in the vendored
// matrix-sdk-crypto-0.18.0/src/ and matrix-sdk-0.18.0/src/ (under the cargo
// registry checkout for this crate's pinned versions).
// None interpolate a private/secret value. The two sites that look closest —
// backups/mod.rs's `backup_key = ?key` (crypto crate, `enable_backup_v1`) and
// `derived_key`/`downloaded_key` (matrix-sdk crate, backup-mismatch warning)
// — both log `MegolmV1BackupKey`/`.megolm_v1_public_key()`, which its own
// doc comment calls "the public part of a backup key" (uploaded to the
// server as-is); everything else logged is a user/device/session/room id,
// a curve25519/ed25519 *identity* key (public by protocol design, published
// via /keys/upload) or an error value. Secret material (recovery keys,
// session/room keys, cross-signing private keys) is either never in scope
// of a warn! call, or explicitly zeroized before any log point
// (matrix-sdk's secret_storage/secret_store.rs calls `secret.zeroize()`
// right after logging the *error*, never the secret).
pub(crate) static INIT_LOGGING: std::sync::Once = std::sync::Once::new();
pub(crate) const DEFAULT_LOG_FILTER: &str =
    "error,matrix_sdk_crypto=warn,matrix_sdk::encryption=warn,barechat_core=info";
pub fn init_logging() {
    INIT_LOGGING.call_once(|| {
        use tracing_subscriber::prelude::*;
        // One EnvFilter per output layer (not a global one): the request
        // observer below needs the SDK's `matrix_sdk::http_client` spans and
        // debug events enabled for itself without raising what the log shows.
        let make_filter = || tracing_subscriber::EnvFilter::try_from_default_env()
            .unwrap_or_else(|_| tracing_subscriber::EnvFilter::new(DEFAULT_LOG_FILTER));
        #[cfg(target_os = "android")]
        let out_layer = tracing_subscriber::fmt::layer()
            .with_ansi(false)
            .with_writer(android_logcat::LogcatMake);
        #[cfg(not(target_os = "android"))]
        let out_layer = tracing_subscriber::fmt::layer().with_writer(std::io::stderr);
        let ring_layer = tracing_subscriber::fmt::layer()
            .with_ansi(false)
            .with_writer(RingMake);
        let observer = crate::http_observer::ObserverLayer(crate::http_observer::global().clone())
            .with_filter(tracing_subscriber::filter::Targets::new()
                .with_target("matrix_sdk::http_client", tracing::Level::DEBUG));
        let _ = tracing_subscriber::registry()
            .with(out_layer.with_filter(make_filter()))
            .with(ring_layer.with_filter(make_filter()))
            .with(observer)
            .try_init();
    });
}

/// purpose: how many formatted log lines the in-memory ring keeps.
pub(crate) const LOG_RING_CAPACITY: usize = 500;

/// purpose: bounded in-memory ring of recent formatted log lines, each with a
/// strictly increasing sequence number (first line is 1), so a poller can ask
/// for "everything after N".
pub struct LogRing {
    pub(crate) cap: usize,
    pub(crate) next_seq: u64,
    pub(crate) lines: std::collections::VecDeque<(u64, String)>,
}

impl LogRing {
    /// purpose: make an empty ring holding at most `cap` lines.
    pub fn new(cap: usize) -> Self {
        LogRing { cap: cap.max(1), next_seq: 1, lines: std::collections::VecDeque::new() }
    }

    /// purpose: append a line (trailing newlines dropped, empty lines ignored),
    /// dropping the oldest when over capacity.
    pub fn push(&mut self, line: &str) {
        let line = line.trim_end_matches(['\n', '\r']);
        if line.is_empty() {
            return;
        }
        // Idempotent: RingWriter already masked, direct pushers get it here.
        let line = crate::log_mask::mask_log_line(line);
        if self.lines.len() == self.cap {
            self.lines.pop_front();
        }
        self.lines.push_back((self.next_seq, line));
        self.next_seq += 1;
    }

    /// purpose: sequence number of the newest line, 0 when nothing was logged.
    pub fn latest_seq(&self) -> u64 {
        self.next_seq - 1
    }

    /// purpose: lines with a sequence number greater than `after`, oldest first.
    pub fn since(&self, after: u64) -> Vec<(u64, String)> {
        self.lines.iter().filter(|(q, _)| *q > after).cloned().collect()
    }
}

pub(crate) fn log_ring() -> &'static std::sync::Mutex<LogRing> {
    static RING: std::sync::OnceLock<std::sync::Mutex<LogRing>> = std::sync::OnceLock::new();
    RING.get_or_init(|| std::sync::Mutex::new(LogRing::new(LOG_RING_CAPACITY)))
}

/// purpose: MakeWriter feeding formatted tracing lines into the global ring.
pub(crate) struct RingMake;

/// purpose: collects one formatted event and pushes it into the ring on drop.
pub(crate) struct RingWriter(pub(crate) Vec<u8>);

impl std::io::Write for RingWriter {
    fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
        self.0.extend_from_slice(data);
        Ok(data.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Drop for RingWriter {
    fn drop(&mut self) {
        let text = crate::log_mask::mask_log_line(&String::from_utf8_lossy(&self.0));
        log_ring().lock().unwrap_or_else(|p| p.into_inner()).push(&text);
    }
}

impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for RingMake {
    type Writer = RingWriter;
    fn make_writer(&'a self) -> RingWriter {
        RingWriter(Vec::new())
    }
}

/// purpose: JSON `{"latest":N,"lines":[{"seq":n,"text":"..."}]}` with the core
/// log lines newer than `after_seq`. Free the result with
/// `barechat_free_string`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_log_since(after_seq: u64) -> *mut c_char {
    let ring = log_ring().lock().unwrap_or_else(|p| p.into_inner());
    let lines: Vec<serde_json::Value> = ring
        .since(after_seq)
        .into_iter()
        .map(|(q, t)| serde_json::json!({"seq": q, "text": t}))
        .collect();
    to_c_string(&serde_json::json!({"latest": ring.latest_seq(), "lines": lines}).to_string())
}

/// purpose: sequence number of the newest core log line, 0 when none yet.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_log_latest_seq() -> u64 {
    log_ring().lock().unwrap_or_else(|p| p.into_inner()).latest_seq()
}

#[cfg(test)]
mod log_ring_tests {
    use super::*;

    #[test]
    fn lines_appear_in_order_with_increasing_seq() {
        let mut r = LogRing::new(10);
        r.push("a\n");
        r.push("b");
        assert_eq!(r.since(0), vec![(1, "a".to_string()), (2, "b".to_string())]);
        assert_eq!(r.latest_seq(), 2);
    }

    #[test]
    fn oldest_dropped_past_capacity() {
        let mut r = LogRing::new(3);
        for i in 0..5 {
            r.push(&format!("l{i}"));
        }
        let got: Vec<String> = r.since(0).into_iter().map(|(_, t)| t).collect();
        assert_eq!(got, vec!["l2", "l3", "l4"]);
        assert_eq!(r.latest_seq(), 5);
    }

    #[test]
    fn since_returns_only_newer_lines() {
        let mut r = LogRing::new(10);
        for i in 0..4 {
            r.push(&format!("l{i}"));
        }
        assert_eq!(r.since(2), vec![(3, "l2".to_string()), (4, "l3".to_string())]);
        assert!(r.since(4).is_empty());
    }

    #[test]
    fn ring_bounded_at_capacity() {
        let mut r = LogRing::new(LOG_RING_CAPACITY);
        for i in 0..LOG_RING_CAPACITY + 50 {
            r.push(&format!("line {i}"));
        }
        let got = r.since(0);
        assert_eq!(got.len(), LOG_RING_CAPACITY);
        assert_eq!(got[0].0, 51);
    }

    #[test]
    fn push_masks_secrets_but_keeps_context() {
        let mut r = LogRing::new(10);
        r.push("login ok access_token=syt_abc123 user @alice:example.org");
        r.push("Authorization: Bearer eyJ.abc.def");
        r.push("password: \"hunter2\"");
        r.push("room !r1:example.org event $evt1");
        let all: String = r.since(0).into_iter().map(|(_, t)| t).collect::<Vec<_>>().join("\n");
        for bad in ["syt_abc123", "alice", "hunter2", "eyJ.abc.def"] {
            assert!(!all.contains(bad), "{bad} leaked: {all}");
        }
        assert!(all.contains("login ok"), "{all}");
        assert!(all.contains("!r1:example.org") && all.contains("$evt1"), "{all}");
    }

    #[test]
    fn tracing_token_is_masked_through_ffi() {
        init_logging();
        let before = barechat_log_latest_seq();
        tracing::error!(target: "barechat_core", "probe access_token=syt_probe99 ok");
        let p = barechat_log_since(before);
        let s = unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
        barechat_free_string(p);
        assert!(s.contains("probe"), "{s}");
        assert!(!s.contains("syt_probe99"), "{s}");
    }

    #[test]
    fn tracing_event_reaches_ring_and_ffi() {
        init_logging();
        let before = barechat_log_latest_seq();
        tracing::error!(target: "barechat_core", "ring-probe-xyz");
        let p = barechat_log_since(before);
        let s = unsafe { std::ffi::CStr::from_ptr(p) }.to_string_lossy().into_owned();
        barechat_free_string(p);
        assert!(s.contains("ring-probe-xyz"), "{s}");
    }
}

#[cfg(test)]
mod logcat_line_tests {
    use super::*;

    #[test]
    fn short_line_is_one_chunk_trailing_newline_dropped() {
        assert_eq!(logcat_chunks("hello\n", 4000), vec!["hello".to_string()]);
    }

    #[test]
    fn long_line_is_split_within_limit_on_char_boundaries() {
        let line = "é".repeat(3000); // 6000 bytes
        let chunks = logcat_chunks(&line, 4000);
        assert!(chunks.len() >= 2);
        assert!(chunks.iter().all(|c| c.len() <= 4000));
        assert_eq!(chunks.concat(), line);
    }

    #[test]
    fn empty_input_gives_no_chunks() {
        assert!(logcat_chunks("\n", 4000).is_empty());
    }

    #[test]
    fn level_maps_to_android_priority() {
        assert_eq!(logcat_priority(&tracing::Level::ERROR), 6);
        assert_eq!(logcat_priority(&tracing::Level::WARN), 5);
        assert_eq!(logcat_priority(&tracing::Level::INFO), 4);
        assert_eq!(logcat_priority(&tracing::Level::DEBUG), 3);
        assert_eq!(logcat_priority(&tracing::Level::TRACE), 2);
    }

    #[test]
    fn default_filter_enables_app_info_and_keeps_rest() {
        assert!(DEFAULT_LOG_FILTER.contains("barechat_core=info"));
        assert!(DEFAULT_LOG_FILTER.starts_with("error,"));
        assert!(DEFAULT_LOG_FILTER.contains("matrix_sdk_crypto=warn"));
        assert!(DEFAULT_LOG_FILTER.contains("matrix_sdk::encryption=warn"));
    }
}

/// Max bytes handed to one `__android_log_write` call (logcat truncates
/// around 4000).
pub(crate) const LOGCAT_MAX_BYTES: usize = 4000;

/// Split a formatted log line into logcat-sized pieces (char-boundary safe,
/// trailing newlines dropped, empty input gives nothing).
pub(crate) fn logcat_chunks(line: &str, max: usize) -> Vec<String> {
    let line = line.trim_end_matches(['\n', '\r']);
    let mut out = Vec::new();
    let mut cur = String::new();
    for ch in line.chars() {
        if cur.len() + ch.len_utf8() > max {
            out.push(std::mem::take(&mut cur));
        }
        cur.push(ch);
    }
    if !cur.is_empty() {
        out.push(cur);
    }
    out
}

/// Android log priority for a tracing level.
pub(crate) fn logcat_priority(level: &tracing::Level) -> i32 {
    match *level {
        tracing::Level::ERROR => 6,
        tracing::Level::WARN => 5,
        tracing::Level::INFO => 4,
        tracing::Level::DEBUG => 3,
        tracing::Level::TRACE => 2,
    }
}

#[cfg(target_os = "android")]
mod android_logcat {
    use std::ffi::{c_char, c_int, CString};
    use std::io::Write;

    #[link(name = "log")]
    unsafe extern "C" {
        fn __android_log_write(prio: c_int, tag: *const c_char, text: *const c_char) -> c_int;
    }

    pub struct LogcatWriter {
        prio: i32,
        buf: Vec<u8>,
    }

    impl Write for LogcatWriter {
        fn write(&mut self, data: &[u8]) -> std::io::Result<usize> {
            self.buf.extend_from_slice(data);
            Ok(data.len())
        }
        fn flush(&mut self) -> std::io::Result<()> {
            if self.buf.is_empty() {
                return Ok(());
            }
            let text = String::from_utf8_lossy(&self.buf).into_owned();
            self.buf.clear();
            let tag = CString::new("barechat_core").unwrap();
            for chunk in super::logcat_chunks(&text, super::LOGCAT_MAX_BYTES) {
                let c = CString::new(chunk.replace('\0', " ")).unwrap();
                unsafe { __android_log_write(self.prio, tag.as_ptr(), c.as_ptr()) };
            }
            Ok(())
        }
    }

    impl Drop for LogcatWriter {
        fn drop(&mut self) {
            let _ = self.flush();
        }
    }

    pub struct LogcatMake;

    impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for LogcatMake {
        type Writer = LogcatWriter;
        fn make_writer(&'a self) -> LogcatWriter {
            LogcatWriter { prio: 4, buf: Vec::new() }
        }
        fn make_writer_for(&'a self, meta: &tracing::Metadata<'_>) -> LogcatWriter {
            LogcatWriter { prio: super::logcat_priority(meta.level()), buf: Vec::new() }
        }
    }
}
