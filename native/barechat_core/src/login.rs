// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;
use crate::session_model::SessionEvent;

// ──────────────── auth ────────────────

/// A fresh, random device id for every NEW session (password login, SSO
/// login token, registration). Without one the homeserver picks the id, and
/// some servers hand out the SAME id on every login. A new login makes new
/// E2EE keys, so a reused id looks to peers like a known device whose keys
/// changed, and matrix-sdk-crypto rightly refuses it: after a log-out/log-in
/// nobody's messages decrypt. Restoring a saved session does NOT go through
/// here: it keeps its old id.
pub(crate) fn new_device_id() -> ruma::OwnedDeviceId {
    ruma::DeviceId::new()
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_login(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    user: *const c_char,
    password: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let u = ffi_core::cstr_arg!(bc, user).to_owned();
    let p = ffi_core::cstr_arg!(bc, password).to_owned();
    startup_progress_update(&bc.account, |p| p.begin_login());
    let db_path = bc.db_path.clone();
    let store_key = bc.store_key;
    let auth = bc.auth.clone();
    let verification = bc.verification.clone();
    let account = bc.account.clone();
    session_event(&bc.account, SessionEvent::LoginStarted);
    if let Some(task) = bc.auth_task.take() { task.abort(); }
    if let Ok(mut st) = auth.lock() { st.request_started = false; }

    let task = bc.rt.spawn(async move {
        let (hs_c, db_c) = (hs.clone(), db_path.clone());
        let auth_flag = auth.clone();
        let result = with_phased_auth_timeout(
            make_client_for(account, &hs, db_path.as_deref(), store_key.as_ref()),
            AUTH_BUILD_TIMEOUT,
            |client| async move {
            if let Ok(mut st) = auth_flag.lock() { st.request_started = true; }
            // REQ-AUTH-013: now safe to opt in. An earlier attempt to call
            // `.request_refresh_token()` here was reverted after live-testing
            // against this project's own Synapse container showed opting in
            // made every login's access token expire after only 5 minutes
            // (Synapse's default `refreshable_access_token_lifetime`) — with,
            // at the time, nothing in this app re-refreshing it automatically
            // or persisting rotated tokens, which would have silently broken
            // every session mid-use. Both pieces now exist: `make_client`
            // enables `ClientBuilder::handle_refresh_tokens()` (transparent
            // refresh-and-retry on an expired-token error — matrix-sdk-0.18.0
            // src/client/futures.rs), and spawn_session_listener (called via
            // barechat_auth_poll once this client is attached to the handle)
            // re-persists whatever tokens that rotates to `session.json`, so
            // a restart never restores an already-rotated-away refresh token.
            client.matrix_auth().login_username(&u, &p)
                .initial_device_display_name("BareChat")
                .device_id(new_device_id().as_str())
                .request_refresh_token()
                .send().await.map_err(|e| e.to_string())?;
            // Persist the session (access token/device id/refresh token)
            // next to the sqlite store so barechat_init can restore it on
            // next launch.
            if let (Some(session), Some(dp)) = (client.matrix_auth().session(), &db_c) {
                save_session(dp, &hs_c, &session, store_key.as_ref());
            }
            // REQ-E2EE-001: catch incoming SAS verification requests.
            register_verification_handler(&client, verification);
            Ok::<Client, String>(client)
        },
            AUTH_TIMEOUT,
        ).await;
        let mut st = auth.lock().unwrap();
        match result {
            Ok(client) => st.client = Some(client),
            Err(e) => st.error = Some(e),
        }
    });
    bc.auth_task = Some(task);
    0
}

/// Manually refresh the current session's access token — REQ-AUTH-013
/// ("verify attempting to refresh the token does not throw an exception").
/// Most sessions never need this called explicitly any more: `make_client`/
/// `barechat_init` enable `ClientBuilder::handle_refresh_tokens()`, so any
/// request that hits an expired token already triggers this same
/// `client.refresh_access_token()` call automatically and retries — see
/// spawn_session_listener's doc comment for the full mechanism and how the
/// rotated tokens get persisted either way. This FFI entry point remains for
/// two reasons: (1) it's this requirement's own live-tested proof that
/// *attempting* a refresh never throws, including on a session that has no
/// refresh token at all (register, login_with_token, login_with_access_token
/// — none of which call `.request_refresh_token()`); (2) it gives Dart a way
/// to force an immediate refresh rather than waiting for the next request
/// that happens to hit an expired token.
///
/// `Client::refresh_access_token()` returns
/// `Err(RefreshTokenError::RefreshTokenRequired)` for any session with no
/// refresh token; this is treated as a deliberate no-op success rather than
/// an error, since the requirement only asks that *attempting* a refresh
/// never throws — not that a refresh token always be available. A genuine
/// failure (network/server error while actually refreshing) still reports as
/// an error. A real success here also persists the rotated session directly
/// (redundant with, but not dependent on, spawn_session_listener's own
/// `TokensRefreshed` handler — both read the same live
/// `client.matrix_auth().session()` and write the same `session.json`, so
/// this stays correct even if called before a listener exists for this
/// `Client`, e.g. against a login_with_access_token session that never gets
/// one).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_refresh_access_token(handle: *mut BareChatClient) -> i32 {
    let bc = handle_mut!(handle, -1);
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let db_path = bc.db_path.clone();
    let store_key = bc.store_key;
    let hs = client.homeserver().to_string();
    match bc.rt.block_on(client.refresh_access_token()) {
        Ok(()) => {
            if let (Some(session), Some(dp)) = (client.matrix_auth().session(), &db_path) {
                save_session(dp, &hs, &session, store_key.as_ref());
            }
            0
        }
        Err(RefreshTokenError::RefreshTokenRequired) => 0,
        Err(e) => { set_err(bc, e.to_string()); -1 }
    }
}

/// Sentinel prefix for `barechat_register`/`barechat_register_with_auth`'s
/// auth-poll error meaning "the homeserver needs a User-Interactive Auth
/// (UIA) stage this call didn't (or couldn't) complete on its own" —
/// REQ-AUTH-025/REQ-AUTH-027/REQ-AUTH-009/REQ-AUTH-005/REQ-AUTH-021. Followed
/// immediately by a JSON object
/// `{"session":"...","flows":[["m.login.dummy"],...],"completed":[...],
/// "params":{...},"error":null|"..."}` — everything Dart needs to decide
/// which stage to complete (registration token, phone/email 3pid, or an
/// unrecognized stage like CAPTCHA it can only send the user to a fallback
/// web page for) and retry via `barechat_register_with_auth`. Distinct from
/// the bare `UIA_REQUIRED` sentinel used by
/// `barechat_bootstrap_cross_signing` (REQ-AUTH-026), which carries no
/// payload and only ever means "retry with a password" — registration's UIA
/// can require any of several different stage types, not just a password, so
/// the UI needs to know which one.
pub(crate) const REGISTER_UIA_REQUIRED: &str = "REGISTER_UIA_REQUIRED:";

/// Serialize a `UiaaInfo` (the 401 body matrix-sdk hands back from
/// `as_uiaa_response()`) into the payload documented on
/// [`REGISTER_UIA_REQUIRED`].
pub(crate) fn uiaa_payload_json(info: &uiaa::UiaaInfo) -> String {
    let flows: Vec<Vec<String>> = info.flows.iter()
        .map(|f| f.stages.iter().map(|s| s.as_str().to_owned()).collect())
        .collect();
    let completed: Vec<String> = info.completed.iter().map(|s| s.as_str().to_owned()).collect();
    let params = info.params.as_ref()
        .and_then(|p| serde_json::from_str::<serde_json::Value>(p.get()).ok());
    let error = info.auth_error.as_ref().map(|e| e.message.clone());
    serde_json::json!({
        "session": info.session,
        "flows": flows,
        "completed": completed,
        "params": params,
        "error": error,
    }).to_string()
}

/// Is every stage in `flow` either already `completed` or `m.login.dummy`
/// (which needs no user input at all, so it's always safe to auto-complete)?
/// If so, the flow can be finished right now without asking Dart anything.
pub(crate) fn dummy_only_remaining(flow: &uiaa::AuthFlow, completed: &[uiaa::AuthType]) -> bool {
    flow.stages.iter().all(|s| completed.contains(s) || matches!(s, uiaa::AuthType::Dummy))
        && flow.stages.iter().any(|s| !completed.contains(s))
}

/// Shared User-Interactive Auth loop for Matrix registration — used by both
/// `barechat_register` (starts with no auth stage completed) and
/// `barechat_register_with_auth` (starts having just completed one
/// Dart-supplied stage: a registration token, a phone/email 3pid, or a
/// generic fallback acknowledgement). Per the spec's "User-interactive
/// authentication API", each attempt either succeeds or comes back with a
/// 401 naming the flows still available and which stages are already
/// `completed`; `m.login.dummy` needs no input, so it's completed
/// automatically here (bounded to a few rounds — every real flow this
/// project has seen is at most 2 stages) rather than round-tripping to Dart
/// for a stage that can't fail. Any other still-missing stage is reported
/// back via [`REGISTER_UIA_REQUIRED`] instead of a generic error string.
pub async fn register_with_uia_loop(
    client: &Client,
    mut request: register_api::v3::Request,
) -> Result<register_api::v3::Response, String> {
    for _ in 0..4 {
        match client.matrix_auth().register(request.clone()).await {
            Ok(resp) => return Ok(resp),
            Err(e) => {
                let Some(info) = e.as_uiaa_response() else { return Err(e.to_string()) };
                let next_dummy = info.flows.iter().find(|f| dummy_only_remaining(f, &info.completed));
                match next_dummy {
                    Some(_) => {
                        // uiaa::Dummy is #[non_exhaustive] (ruma reserves the
                        // right to add fields) — build via ::new() then set
                        // the public `session` field, rather than a struct
                        // literal.
                        let mut dummy = uiaa::Dummy::new();
                        dummy.session = info.session.clone();
                        request.auth = Some(uiaa::AuthData::Dummy(dummy));
                    }
                    None => return Err(format!("{REGISTER_UIA_REQUIRED}{}", uiaa_payload_json(info))),
                }
            }
        }
    }
    Err("registration requires more authentication steps than expected".to_string())
}

/// Parse a Dart-supplied JSON auth stage into a ruma `AuthData`. Two shapes:
/// - `{"type":"m.login.registration_token","token":"abc","session":"xyz"}`
///   etc. — a stage Dart has a native input for (token, phone/email code).
///   `AuthData::new` (rather than hand-mapping each stage type in Rust)
///   means Dart only needs to know the wire shape of whichever stage it's
///   completing, not a separate bespoke FFI signature per stage type.
/// - `{"session":"xyz"}` with no `"type"` at all — a generic "Fallback"
///   acknowledgement (spec: https://spec.matrix.org/v1.11/client-server-api/#fallback)
///   for a stage Dart has no native UI for (CAPTCHA, terms, anything
///   unrecognized — REQ-AUTH-009): the UI sends the user to the
///   homeserver's own `GET /_matrix/client/v3/auth/{stage}/fallback/web`
///   page to complete it out-of-band, then acknowledges with just the
///   session id — no stage-specific data, since the homeserver tracks
///   completion server-side against that page, not from anything in this
///   request. `ruma::uiaa::FallbackAcknowledgement` deliberately serializes
///   with no `"type"` tag at all, which is why this can't just always go
///   through `AuthData::new`.
pub(crate) fn parse_auth_data(json_str: &str) -> Result<uiaa::AuthData, String> {
    let mut obj: serde_json::Map<String, serde_json::Value> =
        serde_json::from_str(json_str).map_err(|e| e.to_string())?;
    let session = obj.remove("session").and_then(|v| v.as_str().map(str::to_owned));
    match obj.remove("type").and_then(|v| v.as_str().map(str::to_owned)) {
        Some(auth_type) => uiaa::AuthData::new(&auth_type, session, obj).map_err(|e| e.to_string()),
        None => {
            let session = session.ok_or_else(|| "auth data missing \"type\" or \"session\"".to_string())?;
            Ok(uiaa::AuthData::fallback_acknowledgement(session))
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_register(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    user: *const c_char,
    password: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let u = ffi_core::cstr_arg!(bc, user).to_owned();
    let p = ffi_core::cstr_arg!(bc, password).to_owned();
    let db_path = bc.db_path.clone();
    let store_key = bc.store_key;
    let auth = bc.auth.clone();
    let verification = bc.verification.clone();
    let account = bc.account.clone();
    session_event(&bc.account, SessionEvent::LoginStarted);
    if let Some(task) = bc.auth_task.take() { task.abort(); }

    let task = bc.rt.spawn(async move {
        let result = with_auth_timeout(async {
            let client = make_client_for(account, &hs, db_path.as_deref(), store_key.as_ref()).await?;
            let mut request = register_api::v3::Request::new();
            request.username = if u.is_empty() { None } else { Some(u) };
            request.password = Some(p);
            request.initial_device_display_name = Some("BareChat".to_owned());
            request.device_id = Some(new_device_id());
            // REQ-AUTH-005/REQ-AUTH-009/REQ-AUTH-021: complete User-Interactive
            // Auth rather than submitting username/password alone and giving
            // up on the first 401 — virtually every real homeserver requires
            // at least an m.login.dummy stage to register (confirmed live
            // against this project's own test Synapse, which previously made
            // barechat_register fail unconditionally).
            register_with_uia_loop(&client, request).await?;
            // Persist the session (access token/device id) next to the
            // sqlite store so barechat_init can restore it on next launch.
            if let (Some(session), Some(dp)) = (client.matrix_auth().session(), &db_path) {
                save_session(dp, &hs, &session, store_key.as_ref());
            }
            // REQ-E2EE-001: catch incoming SAS verification requests.
            register_verification_handler(&client, verification);
            Ok::<Client, String>(client)
        }).await;
        let mut st = auth.lock().unwrap();
        match result {
            Ok(client) => st.client = Some(client),
            Err(e) => st.error = Some(e),
        }
    });
    bc.auth_task = Some(task);
    0
}

/// Retry registration after completing one specific UIA stage Dart collected
/// from the user — a registration token (REQ-AUTH-027), a phone/email 3pid
/// (REQ-AUTH-025), or a generic fallback acknowledgement (the CAPTCHA/CAS/MAS
/// case in REQ-AUTH-009 this app has no native widget for: the UI sends the
/// user to the homeserver's own fallback web page — spec "Fallback" —
/// then acknowledges completion here). `auth_json` is the exact stage object
/// (see [`parse_auth_data`]); `session` is the UIA session id from the
/// `REGISTER_UIA_REQUIRED` payload `barechat_register` (or a previous call to
/// this same function) returned.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_register_with_auth(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    user: *const c_char,
    password: *const c_char,
    auth_json: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let u = ffi_core::cstr_arg!(bc, user).to_owned();
    let p = ffi_core::cstr_arg!(bc, password).to_owned();
    let auth_json = ffi_core::cstr_arg!(bc, auth_json).to_owned();
    let db_path = bc.db_path.clone();
    let store_key = bc.store_key;
    let auth = bc.auth.clone();
    let verification = bc.verification.clone();
    let account = bc.account.clone();
    session_event(&bc.account, SessionEvent::LoginStarted);
    if let Some(task) = bc.auth_task.take() { task.abort(); }

    let task = bc.rt.spawn(async move {
        let result = with_auth_timeout(async {
            let client = make_client_for(account, &hs, db_path.as_deref(), store_key.as_ref()).await?;
            let auth_data = parse_auth_data(&auth_json)?;
            let mut request = register_api::v3::Request::new();
            request.username = if u.is_empty() { None } else { Some(u) };
            request.password = Some(p);
            request.initial_device_display_name = Some("BareChat".to_owned());
            request.device_id = Some(new_device_id());
            request.auth = Some(auth_data);
            register_with_uia_loop(&client, request).await?;
            if let (Some(session), Some(dp)) = (client.matrix_auth().session(), &db_path) {
                save_session(dp, &hs, &session, store_key.as_ref());
            }
            register_verification_handler(&client, verification);
            Ok::<Client, String>(client)
        }).await;
        let mut st = auth.lock().unwrap();
        match result {
            Ok(client) => st.client = Some(client),
            Err(e) => st.error = Some(e),
        }
    });
    bc.auth_task = Some(task);
    0
}
