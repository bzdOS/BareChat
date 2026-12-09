// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: The pure session model. Plain enums in, a plain view out; no I/O,
//!   no clock (events carry "now"), no matrix-sdk type. It owns the one
//!   decision the UI used to piece together from several places: which screen
//!   shows (sign-in, loading, chats) and what the sync header says (loading,
//!   synced, failing, ended). The rule that makes the "revoked token left the
//!   user on Chats (0) / Synced just now" bug impossible: once the session is
//!   `Ended`, only a login or a successful restore can leave that state; sync
//!   events (ok or error) are ignored. A sync answer with zero rooms is still
//!   a sync answer: the model never guesses an ended session from an empty list.

use serde::Serialize;

/// Why a session is over.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum EndReason {
    /// M_UNKNOWN_TOKEN; `soft_logout` true: the device session survives and
    /// only re-authentication is needed (the account is kept).
    UnknownToken { soft_logout: bool },
    /// The device was removed or the user was signed out from another client.
    LoggedOutElsewhere,
    /// The user chose to sign out.
    UserLogout,
    /// The local store is gone or unreadable; there is nothing to restore.
    StoreWiped,
}

/// Why a login attempt failed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LoginFailKind {
    Credentials,
    Network,
    Other,
}

/// Why restoring a saved session failed.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RestoreFailKind {
    TokenRefused { soft_logout: bool },
    StoreWiped,
    Other,
}

/// One failed /sync round, as the producer classified it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SyncFailure {
    Http { status: u16, errcode: String, soft_logout: bool },
    Network,
    Timeout,
    Other,
}

/// Everything that can happen to a session.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SessionEvent {
    LoginStarted,
    LoginOk,
    LoginFailed(LoginFailKind),
    RestoreStarted,
    RestoreOk,
    RestoreFailed(RestoreFailKind),
    SyncOk { now_ms: u64, rooms_count: u32 },
    SyncError { now_ms: u64, failure: SyncFailure },
    /// The SDK's own session-change broadcast: the token was refused.
    SdkUnknownToken { soft_logout: bool },
    DeviceRemoved,
    UserLogout,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum SessionState {
    SignedOut,
    SigningIn,
    Restoring,
    Active,
    Ended(EndReason),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum StatusKind {
    Loading,
    Synced,
    Failing,
    Ended,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorKind {
    None,
    Network,
    Timeout,
    Server,
    Auth,
    Other,
}

/// The header status.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct StatusView {
    pub kind: StatusKind,
    /// Unix ms of the last successful sync; 0 until one arrives.
    pub last_ok_ms: u64,
    /// Unix ms of the first failure of the current streak; 0 when not failing.
    pub failing_since_ms: u64,
    pub error_kind: ErrorKind,
    pub consecutive_failures: u32,
}

/// What the UI renders.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct SessionView {
    /// "sign_in" | "chats" | "loading"
    pub route: &'static str,
    pub status: StatusView,
    pub ended_reason: Option<EndReason>,
    /// True when the account stays on the device (soft logout, user may
    /// re-authenticate); false when it must be removed.
    pub keep_account: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SessionModel {
    state: SessionState,
    last_ok_ms: u64,
    failing_since_ms: u64,
    error_kind: ErrorKind,
    failures: u32,
}

impl Default for SessionModel {
    fn default() -> Self {
        SessionModel {
            state: SessionState::SignedOut,
            last_ok_ms: 0,
            failing_since_ms: 0,
            error_kind: ErrorKind::None,
            failures: 0,
        }
    }
}

fn classify(f: &SyncFailure) -> ErrorKind {
    match f {
        SyncFailure::Http { errcode, .. }
            if errcode == "M_UNKNOWN_TOKEN" || errcode == "M_MISSING_TOKEN" =>
        {
            ErrorKind::Auth
        }
        SyncFailure::Http { .. } => ErrorKind::Server,
        SyncFailure::Network => ErrorKind::Network,
        SyncFailure::Timeout => ErrorKind::Timeout,
        SyncFailure::Other => ErrorKind::Other,
    }
}

impl SessionModel {
    // START_SESSION_MODEL_NEW
    /// purpose: A model for a client that has not signed in.
    /// input: none.
    /// output: a model in `SignedOut`, route "sign_in", status "loading".
    /// sideEffects: none.
    // END_SESSION_MODEL_NEW
    pub fn new() -> Self {
        Self::default()
    }

    // START_SESSION_MODEL_STATE
    /// purpose: The current state.
    /// input: none.
    /// output: the state enum.
    /// sideEffects: none.
    // END_SESSION_MODEL_STATE
    pub fn state(&self) -> &SessionState {
        &self.state
    }

    fn reset_sync(&mut self) {
        self.last_ok_ms = 0;
        self.failing_since_ms = 0;
        self.error_kind = ErrorKind::None;
        self.failures = 0;
    }

    fn end(&mut self, reason: EndReason) {
        // The first reason stands: a second signal of the same end (the SDK
        // broadcast and the sync error arrive together) must not rewrite it.
        if !matches!(self.state, SessionState::Ended(_)) {
            self.state = SessionState::Ended(reason);
        }
    }

    // START_SESSION_MODEL_APPLY
    /// purpose: The one place session state changes. Only LoginOk and (from
    /// Restoring) RestoreOk make a session Active; once Ended, every sync
    /// event is ignored, so a late sync answer can never show "synced". A
    /// hard UnknownToken (soft_logout false) and a soft one both end the
    /// session; the soft one keeps the account.
    /// input: the model, one event.
    /// output: none (read the result with `view`).
    /// sideEffects: mutates the model.
    // END_SESSION_MODEL_APPLY
    pub fn apply(&mut self, ev: SessionEvent) {
        use SessionEvent::*;
        match ev {
            LoginStarted => {
                self.state = SessionState::SigningIn;
            }
            LoginOk => {
                self.reset_sync();
                self.state = SessionState::Active;
            }
            LoginFailed(_) => {
                if self.state == SessionState::SigningIn {
                    self.state = SessionState::SignedOut;
                }
            }
            RestoreStarted => {
                if matches!(self.state, SessionState::SignedOut) {
                    self.state = SessionState::Restoring;
                }
            }
            RestoreOk => {
                if self.state == SessionState::Restoring {
                    self.reset_sync();
                    self.state = SessionState::Active;
                }
            }
            RestoreFailed(kind) => {
                if self.state == SessionState::Restoring {
                    match kind {
                        RestoreFailKind::TokenRefused { soft_logout } => {
                            self.end(EndReason::UnknownToken { soft_logout })
                        }
                        RestoreFailKind::StoreWiped => self.end(EndReason::StoreWiped),
                        RestoreFailKind::Other => self.state = SessionState::SignedOut,
                    }
                }
            }
            SyncOk { now_ms, .. } => {
                // rooms_count is deliberately unused: zero rooms is a valid answer.
                if self.state == SessionState::Active {
                    self.last_ok_ms = now_ms;
                    self.failing_since_ms = 0;
                    self.error_kind = ErrorKind::None;
                    self.failures = 0;
                }
            }
            SyncError { now_ms, failure } => {
                if self.state != SessionState::Active {
                    return;
                }
                if let SyncFailure::Http { errcode, soft_logout, .. } = &failure {
                    if errcode == "M_UNKNOWN_TOKEN" {
                        self.error_kind = ErrorKind::Auth;
                        self.end(EndReason::UnknownToken { soft_logout: *soft_logout });
                        return;
                    }
                }
                if self.failures == 0 {
                    self.failing_since_ms = now_ms;
                }
                self.failures = self.failures.saturating_add(1);
                self.error_kind = classify(&failure);
            }
            SdkUnknownToken { soft_logout } => {
                if self.state == SessionState::Active || self.state == SessionState::Restoring {
                    self.error_kind = ErrorKind::Auth;
                    self.end(EndReason::UnknownToken { soft_logout });
                }
            }
            DeviceRemoved => {
                if self.state == SessionState::Active {
                    self.end(EndReason::LoggedOutElsewhere);
                }
            }
            UserLogout => {
                self.end_forced(EndReason::UserLogout);
            }
        }
    }

    /// A user logout wins over any state that is not already Ended.
    fn end_forced(&mut self, reason: EndReason) {
        if self.state != SessionState::SignedOut {
            self.end(reason);
        }
    }

    // START_SESSION_MODEL_VIEW
    /// purpose: What the UI renders now: the route, the header status and the
    /// end reason. A "synced" status needs an Active session with a sync ok
    /// and no failure streak.
    /// input: the model.
    /// output: a `SessionView` (serde, snake_case).
    /// sideEffects: none.
    // END_SESSION_MODEL_VIEW
    pub fn view(&self) -> SessionView {
        let (route, kind, ended_reason, keep_account) = match &self.state {
            SessionState::SignedOut | SessionState::SigningIn => {
                ("sign_in", StatusKind::Loading, None, false)
            }
            SessionState::Restoring => ("loading", StatusKind::Loading, None, false),
            SessionState::Active => {
                let kind = if self.failures > 0 {
                    StatusKind::Failing
                } else if self.last_ok_ms > 0 {
                    StatusKind::Synced
                } else {
                    StatusKind::Loading
                };
                ("chats", kind, None, false)
            }
            SessionState::Ended(r) => {
                let keep = matches!(r, EndReason::UnknownToken { soft_logout: true });
                ("sign_in", StatusKind::Ended, Some(r.clone()), keep)
            }
        };
        SessionView {
            route,
            status: StatusView {
                kind,
                last_ok_ms: self.last_ok_ms,
                failing_since_ms: self.failing_since_ms,
                error_kind: self.error_kind,
                consecutive_failures: self.failures,
            },
            ended_reason,
            keep_account,
        }
    }
}
