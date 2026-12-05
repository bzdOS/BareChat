// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The core's record of how syncing is going: the one place that decides
//! whether the app is connecting, synced or failing and whether the server
//! ended the session. Surfaces only draw what `barechat_sync_state` returns.

use super::*;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub(crate) enum SyncPhase {
    #[default]
    Idle,
    Connecting,
    Synced,
    Failing,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub(crate) enum SyncErrorKind {
    #[default]
    None,
    /// The server never answered (connect, timeout, reset).
    Network,
    /// The server answered with an error that is not about the session.
    Server,
    /// The server rejected the access token.
    Auth,
}

impl SyncErrorKind {
    pub(crate) fn as_str(self) -> &'static str {
        match self {
            SyncErrorKind::None => "none",
            SyncErrorKind::Network => "network",
            SyncErrorKind::Server => "server",
            SyncErrorKind::Auth => "auth",
        }
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(crate) struct SyncStatus {
    pub phase: SyncPhase,
    /// Unix ms of the last successful /sync answer; 0 until one arrives.
    pub last_ok_ms: u64,
    pub last_error_kind: SyncErrorKind,
    pub consecutive_failures: u32,
    pub session_ended: bool,
}

pub(crate) fn unix_ms_now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

impl SyncStatus {
    /// The sync loop was (re)started: connecting, failures forgotten,
    /// `last_ok_ms` kept (a restart is not a new session). Starting after
    /// the session ended means a new login: everything is forgotten.
    pub(crate) fn loop_started(&mut self) {
        if self.session_ended { *self = SyncStatus::default(); }
        self.phase = SyncPhase::Connecting;
        self.last_error_kind = SyncErrorKind::None;
        self.consecutive_failures = 0;
    }

    pub(crate) fn round_ok(&mut self, now_ms: u64) {
        self.phase = SyncPhase::Synced;
        self.last_ok_ms = now_ms;
        self.last_error_kind = SyncErrorKind::None;
        self.consecutive_failures = 0;
    }

    /// `ended`: the failure was M_UNKNOWN_TOKEN with soft_logout false.
    pub(crate) fn round_failed(&mut self, kind: SyncErrorKind, ended: bool) {
        self.phase = SyncPhase::Failing;
        self.last_error_kind = kind;
        self.consecutive_failures = self.consecutive_failures.saturating_add(1);
        if ended { self.session_ended = true; }
    }

    pub(crate) fn phase_str(&self) -> &'static str {
        match self.phase {
            SyncPhase::Idle => "idle",
            SyncPhase::Connecting => "connecting",
            SyncPhase::Synced => "synced",
            SyncPhase::Failing => "failing",
        }
    }

    pub(crate) fn error_kind_str(&self) -> &'static str {
        self.last_error_kind.as_str()
    }

    /// `session_flag`: the per-handle hard-logout flag set by the session
    /// listener, folded in so both detection paths report one answer.
    pub(crate) fn to_json(&self, session_flag: bool) -> String {
        serde_json::json!({
            "phase": self.phase_str(),
            "last_ok_ms": self.last_ok_ms,
            "last_error_kind": self.error_kind_str(),
            "consecutive_failures": self.consecutive_failures,
            "session_ended": self.session_ended || session_flag,
        })
        .to_string()
    }
}

/// Classify a failed /sync round. `answered`: the server sent an API error.
pub(crate) fn classify_sync_error(
    kind: Option<&matrix_sdk::ruma::api::error::ErrorKind>,
    answered: bool,
) -> SyncErrorKind {
    use matrix_sdk::ruma::api::error::ErrorKind;
    match kind {
        Some(ErrorKind::UnknownToken(_)) | Some(ErrorKind::MissingToken) => SyncErrorKind::Auth,
        _ if answered => SyncErrorKind::Server,
        _ => SyncErrorKind::Network,
    }
}

pub(crate) fn sync_status_update(state: &Mutex<SyncState>, f: impl FnOnce(&mut SyncStatus)) {
    f(&mut state.lock().unwrap_or_else(|p| p.into_inner()).status);
}

/// purpose: The sync state as JSON {phase (idle|connecting|synced|failing),
/// last_ok_ms, last_error_kind (none|network|server|auth),
/// consecutive_failures, session_ended}. A pure read: no network.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_sync_state(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let flag = bc.session_ended.load(Ordering::SeqCst);
    // UI-isolate read: never wait for the sync task's lock. Busy (a worker
    // holding it was descheduled) -> the last status this read saw.
    let status = match bc.sync.try_lock() {
        Ok(st) => Some(st.status.clone()),
        Err(std::sync::TryLockError::Poisoned(p)) => Some(p.into_inner().status.clone()),
        Err(std::sync::TryLockError::WouldBlock) => None,
    };
    let mut last = bc.account.sync_status_last.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(s) = status { *last = Some(s); }
    to_c_string(&last.clone().unwrap_or_default().to_json(flag))
}
