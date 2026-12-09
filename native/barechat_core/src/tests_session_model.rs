// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Tests of the pure session model (session_model.rs): every
//!   transition and the bug-class scenarios (revoked token must not leave a
//!   "synced" chat list).

use crate::session_model::{
    EndReason, ErrorKind, LoginFailKind, RestoreFailKind, SessionEvent as E, SessionModel,
    SessionState, StatusKind, SyncFailure,
};

fn active() -> SessionModel {
    let mut m = SessionModel::new();
    m.apply(E::LoginStarted);
    m.apply(E::LoginOk);
    m
}

fn sync_ok(m: &mut SessionModel, now_ms: u64, rooms_count: u32) {
    m.apply(E::SyncOk { now_ms, rooms_count });
}

fn http(errcode: &str, soft_logout: bool) -> SyncFailure {
    SyncFailure::Http { status: 401, errcode: errcode.into(), soft_logout }
}

#[test]
fn starts_signed_out_on_sign_in_route() {
    let v = SessionModel::new().view();
    assert_eq!(v.route, "sign_in");
    assert_eq!(v.status.kind, StatusKind::Loading);
    assert!(v.ended_reason.is_none());
}

#[test]
fn login_flow_active_with_loading_until_first_sync() {
    let mut m = SessionModel::new();
    m.apply(E::LoginStarted);
    assert_eq!(m.state(), &SessionState::SigningIn);
    m.apply(E::LoginOk);
    let v = m.view();
    assert_eq!((v.route, v.status.kind), ("chats", StatusKind::Loading));
    sync_ok(&mut m, 1000, 3);
    let v = m.view();
    assert_eq!((v.route, v.status.kind, v.status.last_ok_ms), ("chats", StatusKind::Synced, 1000));
}

#[test]
fn login_failed_returns_to_sign_in() {
    for k in [LoginFailKind::Credentials, LoginFailKind::Network, LoginFailKind::Other] {
        let mut m = SessionModel::new();
        m.apply(E::LoginStarted);
        m.apply(E::LoginFailed(k));
        assert_eq!(m.state(), &SessionState::SignedOut);
        assert_eq!(m.view().route, "sign_in");
    }
}

#[test]
fn restore_ok_goes_active_and_restoring_shows_loading() {
    let mut m = SessionModel::new();
    m.apply(E::RestoreStarted);
    assert_eq!(m.view().route, "loading");
    m.apply(E::RestoreOk);
    assert_eq!(m.state(), &SessionState::Active);
    assert_eq!(m.view().route, "chats");
}

#[test]
fn restore_failures() {
    let mut m = SessionModel::new();
    m.apply(E::RestoreStarted);
    m.apply(E::RestoreFailed(RestoreFailKind::TokenRefused { soft_logout: false }));
    let v = m.view();
    assert_eq!((v.route, v.status.kind), ("sign_in", StatusKind::Ended));
    assert_eq!(v.ended_reason, Some(EndReason::UnknownToken { soft_logout: false }));

    let mut m = SessionModel::new();
    m.apply(E::RestoreStarted);
    m.apply(E::RestoreFailed(RestoreFailKind::StoreWiped));
    assert_eq!(m.view().ended_reason, Some(EndReason::StoreWiped));

    let mut m = SessionModel::new();
    m.apply(E::RestoreStarted);
    m.apply(E::RestoreFailed(RestoreFailKind::Other));
    assert_eq!(m.state(), &SessionState::SignedOut);
}

#[test]
fn a_unknown_token_hard_routes_to_sign_in_and_ends() {
    let mut m = active();
    sync_ok(&mut m, 1000, 5);
    m.apply(E::SyncError { now_ms: 2000, failure: http("M_UNKNOWN_TOKEN", false) });
    let v = m.view();
    assert_eq!((v.route, v.status.kind), ("sign_in", StatusKind::Ended));
    assert_eq!(v.ended_reason, Some(EndReason::UnknownToken { soft_logout: false }));
    assert!(!v.keep_account);
    assert_eq!(v.status.error_kind, ErrorKind::Auth);
    assert_eq!(v.status.last_ok_ms, 1000);
}

#[test]
fn a_sdk_session_change_hard_ends_too() {
    let mut m = active();
    m.apply(E::SdkUnknownToken { soft_logout: false });
    assert_eq!(m.view().status.kind, StatusKind::Ended);
    assert_eq!(m.view().route, "sign_in");
}

#[test]
fn b_late_sync_ok_after_ended_stays_ended() {
    let mut m = active();
    sync_ok(&mut m, 1000, 5);
    m.apply(E::SyncError { now_ms: 2000, failure: http("M_UNKNOWN_TOKEN", false) });
    sync_ok(&mut m, 3000, 5);
    sync_ok(&mut m, 4000, 0);
    let v = m.view();
    assert_eq!((v.route, v.status.kind), ("sign_in", StatusKind::Ended));
    assert_eq!(v.status.last_ok_ms, 1000);
    // later errors and signals do not rewrite the reason either
    m.apply(E::SyncError { now_ms: 5000, failure: SyncFailure::Network });
    m.apply(E::SdkUnknownToken { soft_logout: true });
    assert_eq!(m.view().ended_reason, Some(EndReason::UnknownToken { soft_logout: false }));
}

#[test]
fn c_network_error_after_ok_fails_with_since_and_recovers() {
    let mut m = active();
    sync_ok(&mut m, 1000, 2);
    m.apply(E::SyncError { now_ms: 2000, failure: SyncFailure::Network });
    m.apply(E::SyncError { now_ms: 3000, failure: SyncFailure::Timeout });
    let v = m.view();
    assert_eq!((v.route, v.status.kind), ("chats", StatusKind::Failing));
    assert_eq!(v.status.failing_since_ms, 2000);
    assert_eq!(v.status.consecutive_failures, 2);
    assert_eq!(v.status.error_kind, ErrorKind::Timeout);
    assert_eq!(v.status.last_ok_ms, 1000);
    sync_ok(&mut m, 4000, 2);
    let v = m.view();
    assert_eq!(v.status.kind, StatusKind::Synced);
    assert_eq!((v.status.failing_since_ms, v.status.consecutive_failures), (0, 0));
    assert_eq!(v.status.error_kind, ErrorKind::None);
    assert_eq!(v.status.last_ok_ms, 4000);
}

#[test]
fn failing_before_first_ok_and_error_classes() {
    let mut m = active();
    m.apply(E::SyncError { now_ms: 10, failure: http("M_LIMIT_EXCEEDED", false) });
    assert_eq!(m.view().status.kind, StatusKind::Failing);
    assert_eq!(m.view().status.error_kind, ErrorKind::Server);
    m.apply(E::SyncError { now_ms: 20, failure: SyncFailure::Other });
    assert_eq!(m.view().status.error_kind, ErrorKind::Other);
    // a 401 with another errcode is an auth failure, not an ended session
    m.apply(E::SyncError { now_ms: 30, failure: http("M_MISSING_TOKEN", false) });
    assert_eq!(m.view().status.error_kind, ErrorKind::Auth);
    assert_eq!(m.state(), &SessionState::Active);
}

#[test]
fn d_soft_logout_ends_with_reason_and_keeps_account() {
    let mut m = active();
    sync_ok(&mut m, 1000, 1);
    m.apply(E::SyncError { now_ms: 2000, failure: http("M_UNKNOWN_TOKEN", true) });
    let v = m.view();
    assert_eq!((v.route, v.status.kind), ("sign_in", StatusKind::Ended));
    assert_eq!(v.ended_reason, Some(EndReason::UnknownToken { soft_logout: true }));
    assert!(v.keep_account);
    sync_ok(&mut m, 3000, 1);
    assert_eq!(m.view().status.kind, StatusKind::Ended);
}

#[test]
fn e_login_ok_after_ended_is_active_and_clean() {
    let mut m = active();
    sync_ok(&mut m, 1000, 1);
    m.apply(E::SyncError { now_ms: 2000, failure: http("M_UNKNOWN_TOKEN", false) });
    m.apply(E::LoginStarted);
    assert_eq!(m.view().route, "sign_in");
    m.apply(E::LoginOk);
    let v = m.view();
    assert_eq!((v.route, v.status.kind, v.status.last_ok_ms), ("chats", StatusKind::Loading, 0));
    assert!(v.ended_reason.is_none());
    sync_ok(&mut m, 5000, 1);
    assert_eq!(m.view().status.kind, StatusKind::Synced);
}

#[test]
fn f_zero_rooms_sync_ok_is_synced_not_ended() {
    let mut m = active();
    sync_ok(&mut m, 1000, 0);
    let v = m.view();
    assert_eq!((v.route, v.status.kind), ("chats", StatusKind::Synced));
    assert!(v.ended_reason.is_none());
    assert_eq!(m.state(), &SessionState::Active);
}

#[test]
fn restore_ok_cannot_revive_an_ended_session() {
    let mut m = active();
    m.apply(E::SdkUnknownToken { soft_logout: false });
    m.apply(E::RestoreOk);
    assert_eq!(m.view().status.kind, StatusKind::Ended);
}

#[test]
fn device_removed_and_user_logout() {
    let mut m = active();
    m.apply(E::DeviceRemoved);
    assert_eq!(m.view().ended_reason, Some(EndReason::LoggedOutElsewhere));
    assert!(!m.view().keep_account);

    let mut m = active();
    sync_ok(&mut m, 1000, 1);
    m.apply(E::UserLogout);
    let v = m.view();
    assert_eq!((v.route, v.status.kind), ("sign_in", StatusKind::Ended));
    assert_eq!(v.ended_reason, Some(EndReason::UserLogout));
    sync_ok(&mut m, 2000, 1);
    assert_eq!(m.view().status.kind, StatusKind::Ended);
}

#[test]
fn sync_events_before_login_are_ignored() {
    let mut m = SessionModel::new();
    sync_ok(&mut m, 1000, 1);
    m.apply(E::SyncError { now_ms: 2000, failure: SyncFailure::Network });
    assert_eq!(m.state(), &SessionState::SignedOut);
    assert_eq!(m.view().status.consecutive_failures, 0);
}

#[test]
fn view_serializes_snake_case() {
    let mut m = active();
    m.apply(E::SdkUnknownToken { soft_logout: true });
    let j = serde_json::to_value(m.view()).unwrap();
    assert_eq!(j["route"], "sign_in");
    assert_eq!(j["status"]["kind"], "ended");
    assert_eq!(j["status"]["error_kind"], "auth");
    assert_eq!(j["ended_reason"]["kind"], "unknown_token");
    assert_eq!(j["ended_reason"]["soft_logout"], true);
    assert_eq!(j["keep_account"], true);
}
