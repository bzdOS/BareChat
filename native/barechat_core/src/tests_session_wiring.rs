// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Tests of the wiring between the session model and the client:
//!   the sync error path, the listener re-attach, the login poll and the
//!   sync state JSON. They drive the same helpers the sync loop and the
//!   listener call (no network).

use super::*;
use crate::session_model::{SessionEvent, SyncFailure};
use matrix_sdk::ruma::api::error::{ErrorKind as ApiKind, UnknownTokenErrorData};
use std::ffi::CStr;

fn unknown_token(soft_logout: bool) -> ApiKind {
    let mut d = UnknownTokenErrorData::new();
    d.soft_logout = soft_logout;
    ApiKind::UnknownToken(d)
}

/// A handle with no client and a signed-in (Active) session model.
fn handle() -> *mut BareChatClient {
    let rt = Runtime::new().expect("runtime");
    let h = Box::into_raw(Box::new(BareChatClient::for_tests(rt, None)));
    session_event(unsafe { &(*h).account }, SessionEvent::LoginStarted);
    session_event(unsafe { &(*h).account }, SessionEvent::LoginOk);
    h
}

fn state_json(h: *mut BareChatClient) -> serde_json::Value {
    let p = barechat_sync_state(h);
    let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
    barechat_free_string(p);
    serde_json::from_str(&s).expect("sync state is JSON")
}

/// One failed /sync round the way the loop reports it; true = stop the loop.
fn sync_round_fails(h: *mut BareChatClient, kind: &ApiKind, status: u16) -> bool {
    let account = unsafe { &(*h).account };
    session_sync_failed(account, sync_failure_of(Some(kind), Some(status), true), 1_000)
}

#[test]
fn unknown_token_on_the_sync_error_path_ends_the_session_and_routes_to_sign_in() {
    let h = handle();
    let before = state_json(h);
    assert_eq!(before["session_ended"], false);
    assert_eq!(before["session"]["route"], "chats");
    assert!(sync_round_fails(h, &unknown_token(false), 401), "a hard unknown token stops the loop");
    let s = state_json(h);
    assert_eq!(s["session_ended"], true, "{s}");
    assert_eq!(s["session"]["route"], "sign_in", "{s}");
    assert_eq!(s["session"]["status"]["kind"], "ended");
    assert_eq!(s["session"]["keep_account"], false);
    assert_eq!(barechat_session_ended(h), 1, "the legacy FFI reads the model");
    barechat_destroy(h);
}

#[test]
fn listener_reattach_and_loop_restart_do_not_revive_an_ended_session() {
    let h = handle();
    assert!(sync_round_fails(h, &unknown_token(false), 401));
    let bc = unsafe { &mut *h };
    // A client attached again (listener re-spawned) and the loop started
    // again, both without a login in between.
    spawn_session_listener(bc);
    sync_status_update(&bc.sync, |s| s.loop_started());
    let s = state_json(h);
    assert_eq!(s["session_ended"], true, "re-attach revived the session: {s}");
    assert_eq!(s["session"]["route"], "sign_in");
    assert_eq!(barechat_session_ended(h), 1);
    // A late good round does not show "synced" either.
    session_event(&bc.account, SessionEvent::SyncOk { now_ms: 5, rooms_count: 0 });
    assert_eq!(state_json(h)["session"]["status"]["kind"], "ended");
    barechat_destroy(h);
}

#[test]
fn login_ok_after_ended_returns_to_chats() {
    let h = handle();
    assert!(sync_round_fails(h, &unknown_token(false), 401));
    assert_eq!(state_json(h)["session_ended"], true);
    let bc = unsafe { &mut *h };
    // A failed login leaves nothing active; then a real login through the
    // poll the UI calls attaches a client.
    session_event(&bc.account, SessionEvent::LoginStarted);
    bc.auth.lock().unwrap().error = Some("bad password".into());
    let p = barechat_auth_poll(h);
    barechat_free_string(p);
    assert_eq!(state_json(h)["session"]["route"], "sign_in");
    session_event(&bc.account, SessionEvent::LoginStarted);
    let client = bc.rt.block_on(async {
        matrix_sdk::Client::builder().homeserver_url("http://127.0.0.1:1").build().await.expect("client")
    });
    bc.auth.lock().unwrap().client = Some(client);
    let p = barechat_auth_poll(h);
    let ok = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
    barechat_free_string(p);
    assert_eq!(ok, r#"{"ok":true}"#);
    let s = state_json(h);
    assert_eq!(s["session_ended"], false, "{s}");
    assert_eq!(s["session"]["route"], "chats");
    assert_eq!(barechat_session_ended(h), 0);
    barechat_destroy(h);
}

#[test]
fn soft_logout_ends_the_session_keeps_the_account_and_stops_the_loop() {
    let h = handle();
    assert!(sync_round_fails(h, &unknown_token(true), 401), "a soft logout stops the loop too");
    let s = state_json(h);
    assert_eq!(s["session_ended"], false, "legacy flag is hard-end only");
    assert_eq!(s["session"]["keep_account"], true);
    assert_eq!(s["session"]["ended_reason"]["kind"], "unknown_token");
    assert_eq!(s["session"]["ended_reason"]["soft_logout"], true);
    assert_eq!(s["session"]["route"], "sign_in");
    barechat_destroy(h);
}

#[test]
fn other_failures_do_not_stop_the_loop() {
    let h = handle();
    let account = unsafe { &(*h).account };
    assert!(!session_sync_failed(account, SyncFailure::Network, 1));
    assert!(!session_sync_failed(account, SyncFailure::Timeout, 2));
    assert!(!sync_round_fails(h, &ApiKind::LimitExceeded(Default::default()), 429));
    let s = state_json(h);
    assert_eq!(s["session_ended"], false);
    assert_eq!(s["session"]["status"]["kind"], "failing");
    barechat_destroy(h);
}

#[test]
fn failure_mapping_keeps_status_errcode_and_soft_flag() {
    assert_eq!(
        sync_failure_of(Some(&unknown_token(true)), Some(401), true),
        SyncFailure::Http { status: 401, errcode: "M_UNKNOWN_TOKEN".into(), soft_logout: true }
    );
    assert_eq!(
        sync_failure_of(Some(&ApiKind::MissingToken), Some(401), true),
        SyncFailure::Http { status: 401, errcode: "M_MISSING_TOKEN".into(), soft_logout: false }
    );
    assert_eq!(sync_failure_of(None, None, false), SyncFailure::Network);
}

#[test]
fn sync_state_json_keeps_every_old_key_and_adds_session() {
    // The key list the JSON had before the session view was added.
    let old = ["phase", "last_ok_ms", "last_error_kind", "consecutive_failures", "session_ended"];
    let h = handle();
    let s = state_json(h);
    let keys: Vec<&str> = s.as_object().unwrap().keys().map(|k| k.as_str()).collect();
    for k in old {
        assert!(keys.contains(&k), "key {k} missing from {keys:?}");
    }
    assert!(keys.contains(&"session"), "{keys:?}");
    assert_eq!(keys.len(), old.len() + 1, "unexpected extra keys: {keys:?}");
    barechat_destroy(h);
}

#[test]
fn soft_logout_keeps_the_legacy_flag_and_startup_progress_unraised() {
    let h = handle();
    let account = unsafe { &(*h).account };
    startup_progress_update(account, |p| p.begin_login());
    assert!(sync_round_fails(h, &unknown_token(true), 401), "the loop still stops");
    // What the loop does on a stopped round: only a hard end marks progress.
    if session_is_hard_ended(account) {
        startup_progress_update(account, |p| p.sync_session_ended());
    }
    let s = state_json(h);
    assert_eq!(s["session_ended"], false, "a soft logout must not raise the legacy flag: {s}");
    assert_eq!(barechat_session_ended(h), 0);
    assert_ne!(account.startup_progress.lock().unwrap().sync_state(), "session_ended");
    assert_eq!(s["session"]["route"], "sign_in");
    assert_eq!(s["session"]["keep_account"], true);
    // A hard end on a fresh handle does raise all of them.
    let h2 = handle();
    assert!(sync_round_fails(h2, &unknown_token(false), 401));
    assert_eq!(state_json(h2)["session_ended"], true);
    assert_eq!(barechat_session_ended(h2), 1);
    barechat_destroy(h);
    barechat_destroy(h2);
}

#[test]
fn failed_login_poll_goes_back_to_sign_in_and_a_login_start_is_signing_in() {
    // The login_with_token / login_with_access_token entry points feed
    // LoginStarted before spawning; a failure through the poll then ends in
    // SignedOut (route sign_in), not a stuck SigningIn.
    let rt = Runtime::new().expect("runtime");
    let h = Box::into_raw(Box::new(BareChatClient::for_tests(rt, None)));
    let bc = unsafe { &mut *h };
    let hs = std::ffi::CString::new("http://127.0.0.1:1").unwrap();
    let tok = std::ffi::CString::new("x").unwrap();
    assert_eq!(barechat_login_with_token(h, hs.as_ptr(), tok.as_ptr()), 0);
    assert_eq!(*bc.account.session.lock().unwrap().state(), crate::session_model::SessionState::SigningIn);
    let uid = std::ffi::CString::new("@a:localhost").unwrap();
    let dev = std::ffi::CString::new("D").unwrap();
    assert_eq!(barechat_login_with_access_token(h, hs.as_ptr(), uid.as_ptr(), dev.as_ptr(), tok.as_ptr()), 0);
    assert_eq!(*bc.account.session.lock().unwrap().state(), crate::session_model::SessionState::SigningIn);
    // Wait (hang guard only) for the background attempt to fail.
    let t = std::time::Instant::now();
    loop {
        let p = barechat_auth_poll(h);
        let s = unsafe { CStr::from_ptr(p) }.to_string_lossy().to_string();
        barechat_free_string(p);
        if s.contains("error") { break; }
        assert!(t.elapsed() < std::time::Duration::from_secs(60), "attempt never failed: {s}");
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    assert_eq!(*bc.account.session.lock().unwrap().state(), crate::session_model::SessionState::SignedOut);
    assert_eq!(state_json(h)["session"]["route"], "sign_in");
    barechat_destroy(h);
}
