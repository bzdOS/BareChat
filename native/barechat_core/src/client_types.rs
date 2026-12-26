// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// REQ-MISC-011/FC #912: identifies BareChat's real HTTP traffic to a
/// homeserver by name/version instead of matrix-rust-sdk's own generic
/// default user agent. Shared by every `Client::builder()` in this file —
/// previously only the `barechat_init` (no on-disk session yet) builder set
/// this; `make_client` (used by both `barechat_login` and
/// `barechat_register`, whose resulting `Client` becomes `bc.client` for
/// every subsequent sync/API call on a fresh login) never called
/// `.user_agent(...)` at all, so a fresh login/registration's actual traffic
/// carried the SDK's own default header instead.
// Names this client and points at THIS project. It used to read
// "BareChat (FluffyChat fork) 1.0.1; +https://github.com/fluffychat/fluffychat"
// — every request to every homeserver announced us as a fork and sent operators
// to upstream's repository, which is the wrong place to report a bug in this
// client and outlived the rest of the identity cleanup by weeks.
pub(crate) const USER_AGENT: &str = "BareChat/1.0.1 (+https://github.com/bzdOS/BareChat)";

// ──────────────── public types ────────────────

pub struct BareChatClient {
    pub rt: Runtime,
    pub client: Option<Client>,
    /// Sqlite store directory passed to barechat_init, if any. Reused by
    /// make_client so a successful login/register persists to the SAME store
    /// (and can save/restore the session — see save_session/load_session).
    pub db_path: Option<String>,
    /// At-rest encryption key for [db_path]'s store, if the caller supplied
    /// one to barechat_init. 32 raw bytes — see [decode_store_key] for why a
    /// full-entropy key rather than a passphrase, and [attach_store] for how
    /// it reaches matrix-sdk. Also encrypts `session.json` (save_session /
    /// load_session), which the sqlite store does not cover.
    pub store_key: Option<[u8; 32]>,
    /// Last FFI error message (for Dart to read via barechat_last_error).
    pub last_error: Mutex<String>,
    /// Background sync loop state (written by spawned tokio task).
    pub sync: Arc<Mutex<SyncState>>,
    pub sync_task: Option<tokio::task::JoinHandle<()>>,
    /// Outgoing E2EE request sender of this handle's client. Owned here, not
    /// by the sync task, so a sync restart (which aborts the task) leaves a
    /// running keys upload alone; dropped on destroy.
    pub crypto_flusher: Option<Arc<crate::sync_loop::CryptoFlusher>>,
    /// Events the SDK's redecryptor (R2D2) decrypted after they were first
    /// delivered undecrypted, as timeline JSON per room; drained into
    /// `new_events` by the next sync result.
    pub redecrypted: Arc<Mutex<Vec<(String, serde_json::Value)>>>,
    pub redecrypt_task: Option<tokio::task::JoinHandle<()>>,
    /// Generic async jobs (upload, pagination, ...) keyed by op name.
    pub jobs: Mutex<HashMap<String, JobSlot>>,
    /// In-flight login/register result (async-job style, applied on poll).
    pub auth: Arc<Mutex<AuthState>>,
    pub auth_task: Option<tokio::task::JoinHandle<()>>,
    /// REQ-AUTH-013: background listener that re-persists rotated
    /// access/refresh tokens as soon as matrix-sdk's `handle_refresh_tokens()`
    /// machinery rotates them (see spawn_session_listener). One per `Client`
    /// currently attached to this handle — (re-)spawned by
    /// spawn_session_listener whenever `client` changes (fresh login/
    /// register/restore), aborted by barechat_destroy alongside
    /// sync_task/auth_task/jobs.
    pub session_listener_task: Option<tokio::task::JoinHandle<()>>,
    /// Cached notification settings so set/get share local push-rule mutations.
    pub notification_settings: Mutex<Option<matrix_sdk::notification_settings::NotificationSettings>>,
    /// Cached homeserver upload limit (see `barechat_media_upload_limit`):
    /// filled only by a successful fetch, `-1` meaning "server has no limit".
    pub media_upload_limit: Mutex<Option<i32>>,
    /// Core-owned merged unread state per room (see [UnreadStore]). Shared with
    /// the background sync task (hence the Arc). Cleared whenever the account
    /// on this handle changes (logout, fresh login/register/restore,
    /// deactivation) so a new session never inherits counts.
    pub unread: Arc<Mutex<UnreadStore>>,
    /// REQ-E2EE-001: interactive SAS verification state — incoming requests
    /// discovered via the to-device event handler (register_verification_handler)
    /// plus the flow this handle is currently driving, if any.
    pub verification: Arc<Mutex<VerificationState>>,
    // REQ-FFI-001: guards `barechat_destroy` against double-free / use-after-free
    // when Dart calls it twice on the same handle (e.g. dispose() racing ahead
    // of a deferred destroy). Set true at the top of destroy before any field
    // teardown; a second call swaps true→true, sees it was already set, and
    // returns immediately — the Box is dropped exactly once.
    pub destroyed: AtomicBool,
    /// REQ-AUTH-034 / REQ-E2EE-029: everything the core keeps per signed-in
    /// account that used to live in process-wide statics. Shared (Arc) with
    /// the background tasks this handle spawns.
    pub(crate) account: Arc<AccountState>,
}

impl BareChatClient {
    /// Test-only: an empty handle (no tasks, no jobs, no session) on `rt` with
    /// `client`. Lets integration tests build a handle without listing every
    /// field, so adding a field never breaks them. Not part of the FFI.
    #[doc(hidden)]
    pub fn for_tests(rt: Runtime, client: Option<Client>) -> Self {
        BareChatClient {
            rt,
            client,
            db_path: None,
            store_key: None,
            last_error: Default::default(),
            sync: Default::default(),
            sync_task: None,
            crypto_flusher: None,
            redecrypted: Default::default(),
            redecrypt_task: None,
            jobs: Default::default(),
            auth: Arc::new(Mutex::new(AuthState { client: None, error: None, request_started: false })),
            auth_task: None,
            session_listener_task: None,
            notification_settings: Default::default(),
            media_upload_limit: Default::default(),
            unread: Default::default(),
            verification: Default::default(),
            destroyed: AtomicBool::new(false),
            account: AccountState::shared(),
        }
    }
}

// START_ACCOUNT_STATE
/// purpose: Per-account state of one [`BareChatClient`]: startup/sync progress,
///   the room probe cache, the moments this session entered rooms and the
///   last /keys/query per room member. One value per handle, so what one
///   signed-in account does never reaches another (REQ-AUTH-034: a session
///   end of a background account must not log the active one out;
///   REQ-E2EE-029: one account's key query must not throttle another's).
/// input: none (`Default` is empty; `AccountState::shared()` wraps it in an Arc).
/// output: an `Arc<AccountState>` held by the handle and cloned into every
///   background task that outlives the FFI call.
/// sideEffects: none; each field is its own Mutex, locked briefly and never
///   across an await.
#[derive(Default)]
pub struct AccountState {
    /// REQ-AUTH-034: login/first-sync/probe/sync-state progress of this account.
    pub(crate) startup_progress: Mutex<StartupProgress>,
    /// Last progress the UI-isolate read `barechat_startup_progress` saw. Only
    /// that reader touches it (writers never do), so it is never contended; it
    /// answers when `startup_progress` is busy, so the read never waits.
    pub(crate) startup_progress_last: Mutex<Option<StartupProgress>>,
    /// Same for `barechat_sync_state`: last status the reader saw.
    pub(crate) sync_status_last: Mutex<Option<SyncStatus>>,
    /// REQ-AUTH-034: finished per-room probes of this account, by room key.
    pub(crate) room_probes: Mutex<HashMap<String, RoomProbe>>,
    /// REQ-AUTH-034: room keys with a probe in flight for this account.
    pub(crate) room_probes_in_flight: Mutex<std::collections::HashSet<String>>,
    /// REQ-AUTH-034: per-key count of invalidations; a probe that started before a bump drops its result.
    pub(crate) room_probe_invalidations: Mutex<HashMap<String, u64>>,
    /// REQ-AUTH-034: ms since epoch at which this session entered a room, by room id.
    pub(crate) room_entered_at: Mutex<HashMap<String, u64>>,
    /// REQ-E2EE-029: last live /keys/query per member user id, this account only.
    pub(crate) recipient_last_query: Mutex<HashMap<String, std::time::Instant>>,
    /// The recovery from the last outage, while the send queue still holds a
    /// room for it (see `e2ee_guard::enable_send_queue`).
    pub(crate) queue_resume_episode: Mutex<Option<crate::e2ee_guard::ResumeEpisode>>,
    /// What the link watch of this account last saw, for the next one.
    pub(crate) link_silence: Mutex<crate::link_watch::Silence>,
    /// The ignored list this process last wrote, with the local store's list at
    /// that moment, until the store changes (see `ignored_user_ids`).
    pub(crate) ignored_list_write: Mutex<Option<(Option<Vec<String>>, Vec<String>)>>,
    /// The chat list this account shows: fed by every sync tick and by
    /// `barechat_get_rooms`, read by `barechat_chat_list_state`.
    pub(crate) chat_list: Mutex<crate::chat_list::ChatListModel>,
    /// The last answer of `barechat_chat_list_state` as (config, JSON), for a
    /// read that finds the model locked.
    pub(crate) chat_list_last: Mutex<Option<crate::chat_list::LastAnswer>>,
    /// `barechat_logout_remote` already told the server.
    pub(crate) remote_logout_done: std::sync::atomic::AtomicBool,
    /// Previous unread counts and last signal time of the in-app banner
    /// decision (chat_list_banner.rs).
    pub(crate) chat_banner: Mutex<crate::chat_list_banner::BannerState>,
    /// The background task that fills the chat list's previews, sender names
    /// and mute set (see chat_list_hydrate.rs).
    pub(crate) hydrate_gate: crate::chat_list_hydrate::HydrateGate,
    /// Ids known to be reactions, by room id (capped per room), so a redaction
    /// on a later page is still tagged `"vis": "reaction"` (timeline_view.rs).
    pub(crate) room_reaction_ids: Mutex<HashMap<String, std::collections::HashSet<String>>>,
    /// The one source of this account's session state (route, sync header,
    /// end reason); fed through `session_event` (sync_state.rs).
    pub(crate) session: Mutex<crate::session_model::SessionModel>,
    /// The network state the sync loop last measured (sync_state.rs's
    /// NetworkSignal): the send waits read it to answer Queued at once while
    /// the network is known to be down.
    pub(crate) network: crate::sync_state::NetworkSignal,
}

impl AccountState {
    /// purpose: A fresh, empty state in an Arc.
    pub fn shared() -> Arc<AccountState> { Arc::new(AccountState::default()) }

    /// purpose: Feeds one tick's (or one snapshot's) room rows into this
    ///   account's chat list model and sets the own user. A poisoned lock is
    ///   taken over: the list is derived data and must never stop a sync.
    /// output: how many malformed rows were skipped.
    pub(crate) fn feed_chat_list(&self, own_user: Option<&str>, rows: &[serde_json::Value], full: bool) -> usize {
        let mut m = self.chat_list.lock().unwrap_or_else(|e| e.into_inner());
        m.set_own_user(own_user.map(str::to_owned));
        crate::chat_list::feed_rows(&mut m, rows, full)
    }

    /// A join (or accept of an invite) the core reported as ok: the room reads
    /// as joined in the chat list at once. Returns whether a row changed.
    pub(crate) fn chat_list_mark_joined(&self, room_id: &str) -> bool {
        self.chat_list.lock().unwrap_or_else(|e| e.into_inner()).mark_joined(room_id)
    }

    /// A room created by this account: in the chat list at once.
    pub(crate) fn chat_list_note_created(&self, room: crate::chat_list::RowInput) {
        let now = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        self.chat_list.lock().unwrap_or_else(|e| e.into_inner()).note_created(room, now);
    }

    /// The core confirmed enabling encryption in a room.
    pub(crate) fn chat_list_mark_encrypted(&self, room_id: &str) -> bool {
        self.chat_list.lock().unwrap_or_else(|e| e.into_inner()).mark_encrypted(room_id)
    }
}
// END_ACCOUNT_STATE

/// Shared state for an in-flight login/register. Dart applies the ready
/// Client to the handle by calling barechat_auth_poll — the network call runs
/// on the tokio pool so the Dart UI isolate never blocks.
pub struct AuthState {
    pub client: Option<Client>,
    pub error: Option<String>,
    /// The client is built and the login request is in flight.
    pub request_started: bool,
}

/// A running async job plus its shared result state.
pub struct JobSlot {
    pub state: Arc<Mutex<JobState>>,
    pub task: tokio::task::JoinHandle<()>,
}

/// Shared state between the background sync loop and FFI polling.
#[derive(Default)]
pub struct SyncState {
    pub next_batch: Option<String>,
    pub result: Option<String>,
    pub error: Option<String>,
    /// What `barechat_sync_state` reports (see sync_state.rs).
    pub status: crate::sync_state::SyncStatus,
    /// Dart callback pointer (NativeCallable.listener nativeFunction) to signal
    /// when a poll result or error becomes readable. 0 means none.
    pub wake_port: i64,
}

impl SyncState {
    pub fn wake_port(&self) -> i64 { self.wake_port }
}

/// One in-flight async job (upload, pagination, ...) — the generic non-blocking
/// pattern: Rust runs the future on the tokio worker pool, Dart polls the state.
pub struct JobState {
    pub result: Option<String>,
    pub error: Option<String>,
    /// Dart callback pointer (NativeCallable.listener nativeFunction) to signal
    /// when this job finishes. 0 means none.
    pub wake_port: i64,
}

// ──────────────── interactive SAS verification (REQ-E2EE-001) ────────────────

/// The flow this handle is currently driving: either a still-pending
/// [`VerificationRequest`] (before both sides are `Ready`) or, once the SAS
/// sub-protocol has actually started, the [`SasVerification`] itself.
pub enum VerificationFlow {
    Request { request: VerificationRequest, we_started: bool },
    Sas(SasVerification),
}

/// Per-handle verification state. `incoming` is populated by the to-device
/// event handler (see register_verification_handler) as requests from other
/// devices arrive during sync; `flow` is the single active flow this handle
/// is driving (one at a time — matches the one-verification-at-a-time UI).
#[derive(Default)]
pub struct VerificationState {
    pub incoming: Vec<IncomingVerification>,
    pub flow: Option<VerificationFlow>,
}

#[derive(Clone)]
pub struct IncomingVerification {
    pub user_id: String,
    pub device_id: String,
    pub flow_id: String,
}

/// Register a to-device handler that captures incoming
/// `m.key.verification.request` events into `state.incoming`, so a later
/// FFI poll (barechat_verification_incoming) can surface them to the UI.
/// Without this, there is no way to learn about an incoming request at all —
/// matrix-sdk's OlmMachine processes the crypto side of these events during
/// normal sync but exposes no "list pending requests" API of its own.
pub(crate) fn register_verification_handler(client: &Client, state: Arc<Mutex<VerificationState>>) {
    client.add_event_handler(move |ev: ruma::events::key::verification::request::ToDeviceKeyVerificationRequestEvent| {
        let state = state.clone();
        async move {
            let user_id = ev.sender.to_string();
            let device_id = ev.content.from_device.to_string();
            let flow_id = ev.content.transaction_id.to_string();
            let mut st = state.lock().unwrap();
            if !st.incoming.iter().any(|i| i.flow_id == flow_id) {
                st.incoming.push(IncomingVerification { user_id, device_id, flow_id });
            }
        }
    });
}

/// Human-readable status for the currently active verification flow (if
/// any), auto-advancing the "mechanical" transitions that don't need a
/// human decision: starting SAS once both sides are ready (only on the side
/// that sent the original request), and accepting the SAS sub-protocol once
/// the peer's `m.key.verification.start` arrives (the human already decided
/// by accepting the *request* — accepting the specific SAS method is not a
/// separate meaningful choice). The genuinely human checkpoints — comparing
/// emoji, confirm/mismatch, cancel — are left to explicit FFI calls.
pub(crate) async fn verification_status_json(state: &Arc<Mutex<VerificationState>>) -> serde_json::Value {
    enum Step { StartSas(VerificationRequest), PromoteToSas(SasVerification), AcceptSas(SasVerification), Stop }

    // Auto-advance mechanical transitions (no human decision needed) until
    // the flow reaches a state that either needs one, or needs more network
    // events (i.e. the peer's next message) to progress further. The lock
    // is only ever held for the synchronous "what should happen next?"
    // check, never across an `.await`.
    loop {
        let step = {
            let st = state.lock().unwrap();
            match &st.flow {
                Some(VerificationFlow::Request { request, we_started }) => match request.state() {
                    VerificationRequestState::Ready { .. } if *we_started => Step::StartSas(request.clone()),
                    VerificationRequestState::Transitioned { verification: Verification::SasV1(sas) } =>
                        Step::PromoteToSas(sas),
                    _ => Step::Stop,
                },
                Some(VerificationFlow::Sas(sas)) if matches!(sas.state(), SasState::Started { .. }) =>
                    Step::AcceptSas(sas.clone()),
                _ => Step::Stop,
            }
        };
        match step {
            Step::StartSas(request) => match request.start_sas().await {
                Ok(Some(sas)) => { state.lock().unwrap().flow = Some(VerificationFlow::Sas(sas)); continue; }
                _ => break,
            },
            Step::PromoteToSas(sas) => { state.lock().unwrap().flow = Some(VerificationFlow::Sas(sas)); continue; }
            Step::AcceptSas(sas) => match sas.accept().await {
                Ok(()) => continue,
                Err(_) => break,
            },
            Step::Stop => break,
        }
    }

    let st = state.lock().unwrap();
    match &st.flow {
        None => serde_json::json!({"phase": "none"}),
        Some(VerificationFlow::Request { request, .. }) => match request.state() {
            VerificationRequestState::Created { .. } | VerificationRequestState::Requested { .. } =>
                serde_json::json!({"phase": "requested"}),
            VerificationRequestState::Ready { .. } => serde_json::json!({"phase": "ready"}),
            // Only reachable if the peer picked a non-SAS method (e.g. QR) —
            // BareChat only drives SAS, so treat it as an unsupported flow.
            VerificationRequestState::Transitioned { .. } => serde_json::json!({"phase": "unsupported_method"}),
            VerificationRequestState::Done => serde_json::json!({"phase": "done"}),
            VerificationRequestState::Cancelled(info) => cancel_json(&info),
        },
        Some(VerificationFlow::Sas(sas)) => sas_state_json(&sas.state()),
    }
}

pub(crate) fn cancel_json(info: &matrix_sdk::encryption::verification::CancelInfo) -> serde_json::Value {
    serde_json::json!({
        "phase": "cancelled",
        "reason": info.reason(),
        "cancelled_by_us": info.cancelled_by_us(),
    })
}

pub(crate) fn sas_state_json(state: &SasState) -> serde_json::Value {
    match state {
        SasState::Created { .. } | SasState::Started { .. } => serde_json::json!({"phase": "sas_started"}),
        SasState::Accepted { .. } => serde_json::json!({"phase": "accepted"}),
        SasState::KeysExchanged { emojis, decimals } => {
            let emoji_strs: Vec<String> = emojis.as_ref()
                .map(|e| e.emojis.iter().map(|em| format!("{} {}", em.symbol, em.description)).collect())
                .unwrap_or_default();
            serde_json::json!({
                "phase": "emoji",
                "emojis": emoji_strs,
                "decimals": [decimals.0, decimals.1, decimals.2],
            })
        }
        SasState::Confirmed => serde_json::json!({"phase": "confirmed"}),
        SasState::Done { .. } => serde_json::json!({"phase": "done"}),
        SasState::Cancelled(info) => cancel_json(info),
    }
}

/// Spawn a fallible async operation on the runtime, storing its result in
/// `bc.jobs[op]`. Only one job per op name runs at a time (supersedes old).
/// REQ-ROOM-046: `op` is the caller's own slot name (a ':' makes it per call), so
/// two calls of one operation use two names and never replace each other.
/// `fut` must be `'static` — capture owned data / a cloned Client.
pub fn spawn_async_job<F>(bc: &BareChatClient, op: &str, fut: F) -> i32
where
    F: Future<Output = Result<String, String>> + Send + 'static,
{
    let state = Arc::new(Mutex::new(JobState { result: None, error: None, wake_port: 0 }));
    let st = state.clone();
    let op_name = op.to_owned();
    let task = bc.rt.spawn(async move {
        match fut.await {
            Ok(json) => { let mut s = st.lock().unwrap(); s.result = Some(json); let p = s.wake_port; drop(s); crate::sync_loop::post_dart_signal_pub(p); }
            Err(e) => { let mut s = st.lock().unwrap(); s.error = Some(e); let p = s.wake_port; drop(s); crate::sync_loop::post_dart_signal_pub(p); }
        }
    });
    if let Ok(mut jobs) = bc.jobs.lock() {
        if let Some(old) = jobs.insert(op_name, JobSlot { state, task }) {
            old.task.abort();
        }
    }
    0
}

// ──────────────── Rust helpers ────────────────

/// Record the last FFI error so Dart can surface real failure messages.
pub(crate) fn set_err(bc: &BareChatClient, e: impl std::fmt::Display) {
    *bc.last_error.lock().unwrap_or_else(|p| p.into_inner()) = e.to_string();
}

/// The bytes a caller passed as a pointer and a length: the one place that
/// makes a slice of them. None for a negative length, or NULL with a length.
///
/// # Safety
/// A non-null `data` points at `len` readable bytes that outlive the slice.
pub(crate) unsafe fn ffi_bytes<'a>(data: *const u8, len: i32) -> Option<&'a [u8]> {
    match usize::try_from(len).ok()? {
        0 => Some(&[]),
        _ if data.is_null() => None,
        len => Some(unsafe { std::slice::from_raw_parts(data, len) }),
    }
}

pub(crate) fn client_or<'a>(bc: &'a BareChatClient, err: *mut c_char) -> Result<&'a Client, *mut c_char> {
    bc.client.as_ref().ok_or(err)
}

pub(crate) fn client_or_int(bc: &BareChatClient) -> Result<&Client, i32> {
    bc.client.as_ref().ok_or(-1)
}

pub(crate) fn room_or_int(bc: &BareChatClient, room_id: &str) -> Result<Room, i32> {
    let rid = RoomId::parse(room_id).map_err(|_| -1)?;
    client_or_int(bc)?.get_room(&rid).ok_or(-1)
}

pub(crate) fn room_or_string(bc: &BareChatClient, room_id: &str) -> Result<Room, *mut c_char> {
    let rid = RoomId::parse(room_id).map_err(|_| err_json("invalid room_id"))?;
    let c = client_or(bc, err_json("not logged in"))?;
    c.get_room(&rid).ok_or_else(|| err_json("room not found"))
}

/// `room_or_string` with the error as plain text (what its `{"error": ...}`
/// carries), for the job-based sends to report through the job.
pub(crate) fn room_or_text(bc: &BareChatClient, room_id: &str) -> Result<Room, String> {
    let rid = RoomId::parse(room_id).map_err(|_| "invalid room_id".to_string())?;
    let c = bc.client.as_ref().ok_or_else(|| "not logged in".to_string())?;
    c.get_room(&rid).ok_or_else(|| "room not found".to_string())
}

impl ffi_core::FfiContext for BareChatClient {
    type Room = Room;
    type Client = Client;
    type UserId = OwnedUserId;
    fn rt(&self) -> &tokio::runtime::Runtime { &self.rt }
    fn room_by_id(&self, id: &str) -> Result<Self::Room, i32> { room_or_int(self, id) }
    fn client(&self) -> Result<&Self::Client, i32> { client_or_int(self) }
    fn parse_user_id(&self, s: &str) -> Result<Self::UserId, i32> {
        UserId::parse(s).map_err(|_| -1)
    }
    fn record_error(&self, msg: String) {
        set_err(self, msg);
    }
    // START_BARECHAT_SPAWN_STATUS_JOB
    // purpose: Run a room action as a core background job (REQ-ROOM-045): the
    //   FFI call returns at once and Dart polls the slot `op`.
    // input: op: job slot name; fut: the action, Ok(()) or the failure text.
    // output: 0 (the job was started).
    // sideEffects: spawn_async_job stores the outcome in bc.jobs[op]; success is
    //   the non-empty marker {"ok":true} (an empty "{}" means "still running").
    fn spawn_status_job(
        &self,
        op: &str,
        fut: std::pin::Pin<Box<dyn std::future::Future<Output = Result<(), String>> + Send>>,
    ) -> i32 {
        spawn_async_job(self, op, async move { fut.await.map(|_| r#"{"ok":true}"#.to_string()) })
    }
    // END_BARECHAT_SPAWN_STATUS_JOB
}
