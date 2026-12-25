// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ERRCODE_KIND_BEGIN
/// purpose: The dedicated auth-lost decision owned by the core: a 401
///   M_UNKNOWN_TOKEN means the access token was revoked and the call lost its
///   authentication. The broad [`errcode_kind`] classifies the whole failure
///   for the UI; this is the single token-dead predicate behind both the
///   `session_expired` kind and the error payload's typed `auth_lost` flag, so
///   Dart never matches a Matrix errcode itself.
pub(crate) fn is_auth_lost(msg: &str) -> bool {
    msg.contains("M_UNKNOWN_TOKEN")
}

/// Classifies a failure by the Matrix error code (or the word `timeout`) in its
/// text, for the `"kind"` field of the `barechat_job_poll` and
/// `barechat_sync_poll` error JSON. Names are the `error_kinds:` of
/// ffi_spec.yaml (Dart: `CoreErrorKind`); `None` means "not classified" and
/// Dart then reads the text. Rule for rule what `friendlyError`
/// (lib/barechat/ui/utils.dart) matched before: error codes are case-sensitive,
/// they win over `timeout`, and only the exact word `timeout` counts.
pub(crate) fn errcode_kind(msg: &str) -> Option<&'static str> {
    if msg.contains(crate::client_build::NO_ROOT_CERTIFICATES) {
        return Some("no_root_certificates");
    }
    if msg.starts_with(POINTED_TO_PREFIX) {
        return Some("discovered_homeserver_failed");
    }
    if http_5xx_status(msg).is_some() {
        return Some("server_error");
    }
    if msg.contains("M_FORBIDDEN") {
        return Some(if msg.to_lowercase().contains("wrong password") {
            "wrong_password"
        } else {
            "forbidden"
        });
    }
    if is_auth_lost(msg) {
        return Some("session_expired");
    }
    if msg.contains("M_UNRECOGNIZED") {
        return Some("unrecognized");
    }
    if msg.contains("M_NOT_FOUND") {
        return Some("not_found");
    }
    if msg.contains("M_LIMIT_EXCEEDED") {
        return Some("limit_exceeded");
    }
    if msg.contains("M_USER_IN_USE") {
        return Some("user_in_use");
    }
    // A rate limit whose errcode text was stripped still shows its status.
    if msg.contains("[429") {
        return Some("limit_exceeded");
    }
    if msg.contains("timeout") {
        return Some("timeout");
    }
    None
}

/// FFI face of [errcode_kind] for a failure that did not come as error JSON
/// (a blocking call's `barechat_last_error` text, or one read on a background
/// isolate). Pure: no handle, no IO. Returns the kind name from the
/// `error_kinds:` of ffi_spec.yaml, or an empty string for "not classified".
#[unsafe(no_mangle)]
pub extern "C" fn barechat_error_kind(text: *const c_char) -> *mut c_char {
    if text.is_null() {
        return to_c_string("");
    }
    to_c_string(errcode_kind(unsafe { cstr(text) }).unwrap_or(""))
}

#[cfg(test)]
mod errcode_kind_tests {
    use super::errcode_kind;

    #[test]
    fn each_errcode_has_its_kind() {
        for (m, k) in [
            ("M_UNKNOWN_TOKEN: Unknown token", "session_expired"),
            ("M_UNRECOGNIZED: Unrecognized request", "unrecognized"),
            ("M_NOT_FOUND: Room not found", "not_found"),
            ("M_LIMIT_EXCEEDED: Too many requests", "limit_exceeded"),
            ("M_USER_IN_USE: User ID already taken", "user_in_use"),
        ] {
            assert_eq!(errcode_kind(m), Some(k), "{m}");
        }
    }

    #[test]
    fn a_429_status_without_its_errcode_is_a_rate_limit() {
        assert_eq!(errcode_kind("Redact failed: [429] rate limited"), Some("limit_exceeded"));
        assert_eq!(errcode_kind("[429 / M_LIMIT_EXCEEDED] slow down"), Some("limit_exceeded"));
        assert_eq!(errcode_kind("[403 / M_FORBIDDEN] no"), Some("forbidden"));
    }

    #[test]
    fn the_ffi_face_answers_the_kind_name_or_empty() {
        use std::ffi::{CStr, CString};
        let ask = |t: &str| {
            let c = CString::new(t).unwrap();
            let p = super::barechat_error_kind(c.as_ptr());
            let out = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_owned();
            unsafe { drop(CString::from_raw(p)) };
            out
        };
        assert_eq!(ask("Redact failed: [429 / M_LIMIT_EXCEEDED] x"), "limit_exceeded");
        assert_eq!(ask("M_UNKNOWN_TOKEN"), "session_expired");
        assert_eq!(ask("boom"), "");
        assert!(unsafe { CStr::from_ptr(super::barechat_error_kind(std::ptr::null())) }.to_bytes().is_empty());
    }

    #[test]
    fn forbidden_is_wrong_password_only_when_the_text_says_so() {
        assert_eq!(errcode_kind("M_FORBIDDEN: Wrong password"), Some("wrong_password"));
        assert_eq!(errcode_kind("M_FORBIDDEN: You do not have permission"), Some("forbidden"));
    }

    #[test]
    fn timeout_is_the_exact_word_and_errcodes_win() {
        assert_eq!(errcode_kind("request timeout after 30s"), Some("timeout"));
        // "timed out" was never matched by friendlyError; it stays unclassified
        assert_eq!(errcode_kind("operation timed out"), None);
        assert_eq!(errcode_kind("M_NOT_FOUND: gone (timeout)"), Some("not_found"));
    }

    #[test]
    fn error_codes_are_case_sensitive_and_unknown_text_is_unclassified() {
        assert_eq!(errcode_kind("m_forbidden"), None);
        assert_eq!(errcode_kind("M_WEIRD: quorum loss"), None);
    }
}
// ERRCODE_KIND_END

/// The `{"error": ..., "kind"?: ..., "auth_lost"?: true}` JSON of a job or sync
/// poll failure, serde-encoded so quotes and backslashes in the text cannot
/// break it. `auth_lost` is the dedicated token-revoked signal: set when the
/// failure is a 401 M_UNKNOWN_TOKEN, the call that lost its authentication;
/// the Dart side reads this typed flag instead of matching the errcode itself.
pub(crate) fn error_payload(e: &str) -> String {
    let mut payload = serde_json::json!({"error": e});
    let kind = errcode_kind(e);
    if let Some(k) = kind {
        payload["kind"] = serde_json::Value::from(k);
    }
    if is_auth_lost(e) {
        payload["auth_lost"] = serde_json::Value::Bool(true);
    }
    payload.to_string()
}

#[cfg(test)]
mod error_payload_tests {
    use super::error_payload;

    #[test]
    fn error_payload_is_valid_json_with_the_kind_only_when_classified() {
        let p: serde_json::Value =
            serde_json::from_str(&error_payload("M_NOT_FOUND: a \"quoted\" \\ room")).unwrap();
        assert_eq!(p["error"], "M_NOT_FOUND: a \"quoted\" \\ room");
        assert_eq!(p["kind"], "not_found");
        let q: serde_json::Value = serde_json::from_str(&error_payload("boom")).unwrap();
        assert_eq!(q["error"], "boom");
        assert!(q.get("kind").is_none());
    }

    #[test]
    fn an_unknown_token_payload_carries_the_typed_auth_lost_signal() {
        let p: serde_json::Value =
            serde_json::from_str(&error_payload("M_UNKNOWN_TOKEN: Unknown access token")).unwrap();
        assert_eq!(p["kind"], "session_expired");
        assert_eq!(p["auth_lost"], true);
        let q: serde_json::Value =
            serde_json::from_str(&error_payload("M_NOT_FOUND: gone")).unwrap();
        assert!(q.get("auth_lost").is_none());
    }
}

/// Classifies a login/register failure for the `"kind"` field of the
/// `barechat_auth_poll` error JSON. The names are the `error_kinds:` of
/// ffi_spec.yaml (Dart: `CoreErrorKind`); `None` means "not classified", and
/// Dart then falls back to reading the text. This is the one place that reads
/// the SDK's error text for it; it mirrors what `loginErrorText`
/// (lib/barechat/ui/utils.dart) matched before, rule for rule.
pub(crate) fn auth_error_kind(msg: &str) -> Option<&'static str> {
    if msg.contains(crate::client_build::NO_ROOT_CERTIFICATES) {
        return Some("no_root_certificates");
    }
    let lower = msg.to_lowercase();
    if lower.contains("m_forbidden") {
        if lower.contains("wrong password") {
            return Some("wrong_password");
        }
        if lower.contains("invalid password")
            || lower.contains("invalid username or password")
            || lower.contains("invalid credentials")
        {
            return Some("bad_credentials");
        }
        return Some("forbidden");
    }
    if lower.contains("m_unknown_token") {
        return Some("session_expired");
    }
    if http_5xx_status(msg).is_some() {
        return Some("server_error");
    }
    let timed_out = lower.contains("timeout") || lower.contains("timed out");
    // A connect-phase timeout means the address never answered at all; the
    // native bound's own "Timed out contacting the homeserver" is the other one.
    let connect_phase = lower.contains("connect") && !lower.contains("contacting");
    if timed_out && connect_phase {
        return Some("unreachable");
    }
    if timed_out {
        return Some("timeout");
    }
    if lower.contains("connection refused")
        || lower.contains("connect error")
        || lower.contains("dns error")
        || lower.contains("network is unreachable")
        || lower.contains("failed to lookup address")
    {
        return Some("unreachable");
    }
    None
}

#[cfg(test)]
mod auth_error_kind_tests {
    use super::auth_error_kind;

    #[test]
    fn wrong_password_is_named_only_when_the_text_says_so() {
        assert_eq!(auth_error_kind("M_FORBIDDEN: Wrong password"), Some("wrong_password"));
    }

    #[test]
    fn credential_refusals_blame_neither_user_nor_password() {
        for m in [
            "M_FORBIDDEN: Invalid username or password",
            "M_FORBIDDEN: invalid password",
            "M_FORBIDDEN: Invalid credentials",
        ] {
            assert_eq!(auth_error_kind(m), Some("bad_credentials"), "{m}");
        }
    }

    #[test]
    fn any_other_forbidden_is_plain_forbidden() {
        assert_eq!(auth_error_kind("M_FORBIDDEN: Registration is disabled"), Some("forbidden"));
    }

    #[test]
    fn unknown_token_is_session_expired() {
        assert_eq!(auth_error_kind("M_UNKNOWN_TOKEN: Unknown token"), Some("session_expired"));
    }

    #[test]
    fn the_native_bound_is_a_timeout_not_unreachable() {
        // "contacting" is what keeps the word "connect" in it from reading as
        // a connect-phase failure.
        assert_eq!(
            auth_error_kind("Timed out contacting the homeserver — check your connection and try again"),
            Some("timeout")
        );
    }

    #[test]
    fn a_connect_phase_timeout_is_unreachable() {
        assert_eq!(
            auth_error_kind("error trying to connect: operation timed out"),
            Some("unreachable")
        );
    }

    #[test]
    fn refused_and_dns_failures_are_unreachable() {
        for m in [
            "error sending request: Connection refused (os error 111)",
            "error trying to connect: dns error: failed to lookup address information",
            "Network is unreachable (os error 101)",
        ] {
            assert_eq!(auth_error_kind(m), Some("unreachable"), "{m}");
        }
    }

    #[test]
    fn an_unanticipated_error_is_not_classified() {
        assert_eq!(auth_error_kind("M_WEIRD: quorum loss on node-7"), None);
    }
}
