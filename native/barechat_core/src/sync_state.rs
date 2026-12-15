// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! The core's record of how syncing is going: the one place that decides
//! whether the app is connecting, synced or failing and whether the server
//! ended the session. Surfaces only draw what `barechat_sync_state` returns.

use super::*;
use crate::session_model::{SessionEvent, SessionState, SessionView, StatusKind, SyncFailure};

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
}

pub(crate) fn unix_ms_now() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

impl SyncStatus {
    /// The sync loop was (re)started: connecting, failures forgotten,
    /// `last_ok_ms` kept (a restart is not a new session). Whether the
    /// session ended is not kept here: the session model owns it, and a
    /// restart never revives an ended session.
    pub(crate) fn loop_started(&mut self) {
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

    pub(crate) fn round_failed(&mut self, kind: SyncErrorKind) {
        self.phase = SyncPhase::Failing;
        self.last_error_kind = kind;
        self.consecutive_failures = self.consecutive_failures.saturating_add(1);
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

    /// `session`: the session model's view. `session_ended` is derived from
    /// it (status kind "ended"), and the whole view is added as "session".
    pub(crate) fn to_json(&self, session: &SessionView) -> String {
        serde_json::json!({
            "phase": self.phase_str(),
            "last_ok_ms": self.last_ok_ms,
            "last_error_kind": self.error_kind_str(),
            "consecutive_failures": self.consecutive_failures,
            "session_ended": session_view_is_hard_end(session),
            "session": session,
        })
        .to_string()
    }
}

// START_NETWORK_SIGNAL
/// purpose: The one shared answer to "is the network known to be down":
///   written by the sync loop from its round outcomes, read by the text and
///   media send waits so a durably queued send is answered Queued at once
///   instead of waiting out its budget.
/// input: none; the state is set with [NetworkSignal::set].
/// output: [NetworkSignal::down] is true while the last measured round failed
///   on the network and no round has succeeded since.
/// sideEffects: none; one atomic flag, never held across an await.
#[derive(Default)]
pub(crate) struct NetworkSignal(std::sync::atomic::AtomicBool);

impl NetworkSignal {
    /// purpose: Whether the network is known to be down right now.
    pub(crate) fn down(&self) -> bool { self.0.load(std::sync::atomic::Ordering::Relaxed) }

    /// purpose: Records the latest round's verdict: a network failure sets it,
    ///   any round the server answered (ok, server or auth error) clears it.
    pub(crate) fn set(&self, down: bool) { self.0.store(down, std::sync::atomic::Ordering::Relaxed); }
}
// END_NETWORK_SIGNAL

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

/// Feeds one event to the account's session model: the one place session
/// state changes. A poisoned lock is taken over (the model is plain data).
pub(crate) fn session_event(account: &AccountState, ev: SessionEvent) {
    account.session.lock().unwrap_or_else(|p| p.into_inner()).apply(ev);
}

/// The legacy "session ended" answer: the session is over and the account
/// must go (not a soft logout, which keeps the account for re-sign-in).
pub(crate) fn session_view_is_hard_end(view: &SessionView) -> bool {
    view.status.kind == StatusKind::Ended && !view.keep_account
}

/// The legacy flag read from the model: ended for good (hard end only).
pub(crate) fn session_is_hard_ended(account: &AccountState) -> bool {
    session_view_is_hard_end(&session_view(account))
}

/// True once the account's session model is `Ended` (hard or soft): the
/// sync loop must stop.
pub(crate) fn session_is_ended(account: &AccountState) -> bool {
    matches!(
        account.session.lock().unwrap_or_else(|p| p.into_inner()).state(),
        SessionState::Ended(_)
    )
}

/// What the account's session model shows now.
pub(crate) fn session_view(account: &AccountState) -> SessionView {
    account.session.lock().unwrap_or_else(|p| p.into_inner()).view()
}

/// Map a failed /sync round to the session model's failure: the server's API
/// error (status, errcode, soft_logout when it is M_UNKNOWN_TOKEN) when it
/// answered, `Network` when it did not. `status` is the HTTP status when
/// known (0 when the answer had no client-API body).
pub(crate) fn sync_failure_of(
    kind: Option<&matrix_sdk::ruma::api::error::ErrorKind>,
    status: Option<u16>,
    answered: bool,
) -> SyncFailure {
    use matrix_sdk::ruma::api::error::ErrorKind;
    let status = status.unwrap_or(0);
    match kind {
        Some(ErrorKind::UnknownToken(d)) => SyncFailure::Http {
            status,
            errcode: "M_UNKNOWN_TOKEN".into(),
            soft_logout: d.soft_logout,
        },
        Some(ErrorKind::MissingToken) => SyncFailure::Http {
            status,
            errcode: "M_MISSING_TOKEN".into(),
            soft_logout: false,
        },
        Some(k) => SyncFailure::Http { status, errcode: k.errcode().to_string(), soft_logout: false },
        None if answered => SyncFailure::Http { status, errcode: String::new(), soft_logout: false },
        None => SyncFailure::Network,
    }
}

/// A sync round failed: tell the session model and say whether the sync loop
/// must stop (the session is over, hard or soft: a soft logout needs a new
/// sign-in, retrying cannot help).
pub(crate) fn session_sync_failed(account: &AccountState, failure: SyncFailure, now_ms: u64) -> bool {
    session_event(account, SessionEvent::SyncError { now_ms, failure });
    session_is_ended(account)
}

pub(crate) fn sync_status_update(state: &Mutex<SyncState>, f: impl FnOnce(&mut SyncStatus)) {
    f(&mut state.lock().unwrap_or_else(|p| p.into_inner()).status);
}

/// purpose: The sync state as JSON {phase (idle|connecting|synced|failing),
/// last_ok_ms, last_error_kind (none|network|server|auth),
/// consecutive_failures, session_ended, session}; `session_ended` is derived
/// from the session model and `session` is its view (route, status, end
/// reason, keep_account). A pure read: no network.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_sync_state(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let view = session_view(&bc.account);
    // UI-isolate read: never wait for the sync task's lock. Busy (a worker
    // holding it was descheduled) -> the last status this read saw.
    let status = match bc.sync.try_lock() {
        Ok(st) => Some(st.status.clone()),
        Err(std::sync::TryLockError::Poisoned(p)) => Some(p.into_inner().status.clone()),
        Err(std::sync::TryLockError::WouldBlock) => None,
    };
    let mut last = bc.account.sync_status_last.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(s) = status { *last = Some(s); }
    to_c_string(&last.clone().unwrap_or_default().to_json(&view))
}
