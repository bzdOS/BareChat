// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;
use crate::session_model::{LoginFailKind, SessionEvent};

/// Apply the result of a background login/register. Returns `{"ok":true}` once
/// a ready Client is attached to the handle, `{"error":"..."}` on failure, or
/// `{}` while the network call is still running.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_auth_poll(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    // Scoped so the MutexGuard (a field-projected borrow of `bc.auth`) is
    // dropped before spawn_session_listener needs a whole-`bc` `&mut` below
    // — the two would otherwise conflict, since a function call can't be
    // proven to only touch a disjoint field the way direct field access can.
    let (error, ready_client, request_started) = {
        let mut st = match bc.auth.lock() {
            Ok(s) => s,
            Err(_) => return to_c_string(r#"{"error":"auth lock poisoned"}"#),
        };
        (st.error.take(), st.client.take(), st.request_started)
    };
    if let Some(e) = error {
        // A real serde_json encode (not the naive `format!("{{\"error\":\"{}\"}}"`
        // this used before) — REQ-AUTH-025/027/009's UIA_REQUIRED payload is
        // itself a JSON object embedded in this string, and the naive form
        // left its quotes unescaped, producing invalid JSON `_awaitAuth`
        // couldn't decode.
        let fail = if auth_error_kind(&e).is_some() { LoginFailKind::Credentials } else { LoginFailKind::Other };
        session_event(&bc.account, SessionEvent::LoginFailed(fail));
        let mut payload = serde_json::json!({"error": e});
        if let Some(kind) = auth_error_kind(&e) {
            payload["kind"] = serde_json::Value::from(kind);
        }
        return to_c_string(&payload.to_string());
    }
    if let Some(client) = ready_client {
        // REQ-E2EE-007: the session (and its OlmMachine) exists now, so the
        // event cache subscribe can start a working redecryptor. Idempotent.
        {
            let _enter = bc.rt.enter();
            // 0.21: event_cache() returns Option; subscribe() API changed.
            if let Some(ec) = client.event_cache() { let _ = ec.subscribe_to_room_generic_updates(); }
        }
        // A fresh Client (login/register/restore) must not inherit the
        // previous account's merged unread counts.
        clear_unread(bc);
        bc.client = Some(client);
        // A new login starts a new session: the model leaves any ended state
        // and the sync record forgets the previous one.
        session_event(&bc.account, SessionEvent::LoginOk);
        sync_status_update(&bc.sync, |s| *s = SyncStatus::default());
        // REQ-AUTH-013: (re-)start the rotation-persistence listener for
        // whichever Client just became ready — login, register,
        // register_with_auth, login_with_token, and login_with_access_token
        // all funnel through here, so this one call site covers every path
        // that can attach a fresh Client to the handle. See
        // spawn_session_listener's doc comment for why this is idempotent
        // and safe to call unconditionally (aborts any listener watching the
        // previous Client first; no-op if there's no refresh token / no
        // db_path to persist to).
        spawn_session_listener(bc);
        return to_c_string(r#"{"ok":true}"#);
    }
    if request_started {
        return to_c_string(r#"{"phase":"request"}"#);
    }
    to_c_string("{}")
}

/// Change the Matrix account password (REQ-PLAT-017 / REQ-AUTH-012).
///
/// Uses matrix-sdk's `Account::change_password`, which implements the
/// User-Interactive Authentication API (UIAA): the first call always fails
/// with a 401 carrying a `UiaaInfo` (session id + available flows); the
/// retry supplies `AuthData::Password` (the `m.login.password` stage) built
/// from the current password and that session id, mirroring how
/// `barechat_login`/`barechat_register` build their own auth payloads above.
/// See matrix-sdk-0.18.0 src/account.rs (`change_password` doc example) and
/// ruma-client-api-0.24.0 src/uiaa/auth_data.rs (`Password`, `UserIdentifier`).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_change_password(
    handle: *mut BareChatClient,
    old_password: *const c_char,
    new_password: *const c_char,
) -> i32 {
    use ruma::api::client::uiaa::{AuthData, Password, UserIdentifier};

    let bc = handle_mut!(handle, -1);
    let old_p = ffi_core::cstr_arg!(bc, old_password).to_owned();
    let new_p = ffi_core::cstr_arg!(bc, new_password).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let user_id = match client.user_id() {
        Some(u) => u.to_owned(),
        None => { set_err(bc, "not logged in"); return -1; }
    };

    let res = bc.rt.block_on(tokio::time::timeout(CHANGE_PASSWORD_TIMEOUT, async {
        // First attempt with no auth data. The homeserver always rejects
        // this with a UIAA challenge; its session id is required below.
        match client.account().change_password(&new_p, None).await {
            Ok(_) => Ok(()),
            Err(first_err) => {
                let session = first_err.as_uiaa_response().and_then(|info| info.session.clone());
                let mut auth = Password::new(UserIdentifier::from(user_id), old_p);
                auth.session = session;
                client
                    .account()
                    .change_password(&new_p, Some(AuthData::Password(auth)))
                    .await
                    .map(|_| ())
            }
        }
    }));
    match res {
        Ok(Ok(())) => 0,
        Ok(Err(e)) => { set_err(bc, e); -1 }
        Err(_) => { set_err(bc, "request timed out"); -1 }
    }
}

/// Shared cleanup once an account is genuinely gone server-side — used by
/// every `barechat_deactivate_account*` success path below. Mirrors
/// `barechat_logout`'s own cleanup: the in-memory `Client` is dropped
/// (inside `block_on`, matching every other teardown path in this file —
/// see `barechat_destroy`'s doc comment for why) and the persisted session
/// file is deleted, so a later `barechat_init` doesn't try to restore a
/// session for an account that's now gone.
pub(crate) fn finish_account_deactivation(bc: &mut BareChatClient) {
    clear_unread(bc);
    if let Some(client) = bc.client.take() {
        bc.rt.block_on(async move { drop(client); });
    }
    if let Some(dp) = &bc.db_path {
        let _ = std::fs::remove_file(session_file(dp));
    }
}

/// Deactivate (permanently delete) the current Matrix account server-side —
/// REQ-AUTH-006's "delete account" half (the plain Logout action nearby is
/// unaffected and stays purely a client-side/session-ending operation).
/// Mirrors `barechat_change_password`'s exact UIA-retry shape: matrix-sdk's
/// `Account::deactivate` (matrix-sdk-0.18.0 src/account.rs) always 401s on
/// the first attempt to obtain a UIA session id, and the retry supplies
/// `AuthData::Password` built from the account's own current password —
/// the same `m.login.password` stage `change_password` already proves this
/// project's real test Synapse issues for exactly this kind of sensitive
/// account action.
///
/// This is the fast path for the common (password-account) case — the
/// caller is expected to have already confirmed via
/// `barechat_deactivate_account_uia_info` that the homeserver actually
/// offers `m.login.password` before prompting for one and calling this. A
/// genuinely SSO-only account (no password ever set) has no password to
/// supply here at all; see `barechat_deactivate_account_with_auth` for that
/// case (REQ-AUTH-006's "for SSO accounts, delete the account without being
/// prompted for a password" clause). `erase_data` is hardcoded `true`
/// (spec: "request the server to erase... to the extent it can"), matching
/// the requirement's "delete the account" wording — a plain deactivate
/// without erase would still leave the account's past messages visible to
/// others.
///
/// On success, cleans up via `finish_account_deactivation` (see its doc
/// comment).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_deactivate_account(
    handle: *mut BareChatClient,
    password: *const c_char,
) -> i32 {
    use ruma::api::client::uiaa::{AuthData, Password, UserIdentifier};

    let bc = handle_mut!(handle, -1);
    let p = ffi_core::cstr_arg!(bc, password).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let user_id = match client.user_id() {
        Some(u) => u.to_owned(),
        None => { set_err(bc, "not logged in".to_string()); return -1; }
    };

    let res = bc.rt.block_on(async {
        match client.account().deactivate(None, None, true).await {
            Ok(_) => Ok(()),
            Err(first_err) => {
                let session = first_err.as_uiaa_response().and_then(|info| info.session.clone());
                let mut auth = Password::new(UserIdentifier::from(user_id), p);
                auth.session = session;
                client
                    .account()
                    .deactivate(None, Some(AuthData::Password(auth)), true)
                    .await
                    .map(|_| ())
            }
        }
    });
    match res {
        Ok(()) => { finish_account_deactivation(bc); 0 }
        Err(e) => { set_err(bc, e.to_string()); -1 }
    }
}

/// Probe which UIA stage(s) the homeserver actually requires to deactivate
/// this account — REQ-AUTH-006's "for SSO accounts, delete the account
/// without being prompted for a password" clause. Matrix's UIA flow (spec:
/// "User-interactive authentication API") lets a server offer more than one
/// possible stage for a sensitive action; a password account's 401 names
/// `m.login.password` (the case `barechat_deactivate_account` already
/// handles end-to-end), while a genuinely SSO-only account instead names
/// `m.login.sso`. There is no dedicated `AuthData::Sso` in ruma (confirmed:
/// ruma-client-api-0.24.0's `uiaa::AuthData` enum has no `Sso` variant at
/// all, even though `AuthType::Sso`/`"m.login.sso"` itself exists) — that
/// stage is completed the exact same way the spec's generic CAPTCHA/terms
/// "Fallback" mechanism already works for registration in this codebase
/// (see `parse_auth_data`'s doc comment), so callers drive it the same way:
/// send the user to the homeserver's own
/// `/_matrix/client/v3/auth/m.login.sso/fallback/web?session=...` page in a
/// browser (this app's existing REQ-AUTH-009 registration fallback pattern,
/// reused rather than a second bespoke SSO-URL mechanism), then acknowledge
/// via `barechat_deactivate_account_with_auth` with a bare
/// `{"session":...}`.
///
/// This makes the exact same first network call
/// `barechat_deactivate_account` does (`deactivate(None, None, true)`,
/// which always 401s on the first attempt against every homeserver this
/// project has observed) — calling this before showing any prompt costs
/// nothing extra server-side beyond that one 401 (no account state changes
/// until a stage actually completes). In the rare case a homeserver
/// requires no UIA at all for this endpoint, the account is genuinely
/// deleted right here (same `finish_account_deactivation` cleanup
/// `barechat_deactivate_account`'s success path uses) — so the caller must
/// treat `{"ok":true}` as a real, final success, not "no auth needed, try
/// again".
///
/// Returns JSON: `{"ok":true}` on immediate success (no UIA required at
/// all); `{"session":"...","flows":[["m.login.password"]],"completed":[],
/// "params":{...},"error":null}` (the same shape `uiaa_payload_json` builds
/// for registration) when UIA is required; or `{"error":"..."}` for any
/// other failure (not logged in, network error).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_deactivate_account_uia_info(
    handle: *mut BareChatClient,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let client = match client_or(bc, err_json("not logged in")) {
        Ok(c) => c.clone(),
        Err(e) => return e,
    };
    let res = bc.rt.block_on(async { client.account().deactivate(None, None, true).await });
    match res {
        Ok(_) => {
            finish_account_deactivation(bc);
            to_c_string(&serde_json::json!({"ok": true}).to_string())
        }
        Err(e) => match e.as_uiaa_response() {
            Some(info) => to_c_string(&uiaa_payload_json(info)),
            None => { set_err(bc, &e); err_json(&e.to_string()) }
        }
    }
}

/// Complete account deactivation with a specific UIA stage — the generic
/// counterpart to `barechat_deactivate_account` any stage can use, paired
/// with `barechat_deactivate_account_uia_info` above. `auth_json` is the
/// exact same wire shape `parse_auth_data` already handles for
/// registration: `{"type":"m.login.password",...,"session":...}` for a
/// stage this app has a native input for, or a bare `{"session":...}`
/// fallback acknowledgement — the shape used for `m.login.sso` — for a
/// stage completed out-of-band in a browser (see
/// `barechat_deactivate_account_uia_info`'s doc comment for why `m.login.sso`
/// specifically has no other way to complete it).
///
/// On success, cleans up via `finish_account_deactivation`. Deactivation is
/// a single-stage flow on every homeserver this project has observed, so —
/// unlike `register_with_uia_loop` — this does not loop through further
/// stages if the retry itself comes back still needing more; that (rare,
/// unobserved) case is surfaced as a plain error describing what remains,
/// rather than speculative multi-round handling nothing here can exercise.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_deactivate_account_with_auth(
    handle: *mut BareChatClient,
    auth_json: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let auth_json = ffi_core::cstr_arg!(bc, auth_json).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let auth_data = match parse_auth_data(&auth_json) {
        Ok(a) => a,
        Err(e) => { set_err(bc, e); return -1; }
    };
    let res = bc.rt.block_on(async {
        client.account().deactivate(None, Some(auth_data), true).await
    });
    match res {
        Ok(_) => { finish_account_deactivation(bc); 0 }
        Err(e) => {
            let msg = match e.as_uiaa_response() {
                Some(info) => format!("more authentication required: {}", uiaa_payload_json(info)),
                None => e.to_string(),
            };
            set_err(bc, msg);
            -1
        }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_display_name(
    handle: *mut BareChatClient,
    name: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let p = ffi_core::cstr_arg!(bc, name).to_owned();
    match client_or_int(bc) {
        Ok(client) => {
            let res = bc.rt.block_on(async {
                client.account().set_display_name(Some(p.as_str())).await
            });
            if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
        }
        Err(e) => e,
    }
}

/// Bound on one profile getter, so a server that accepts the connection and
/// then goes quiet cannot freeze the Settings screen.
///
/// This is the root of that freeze, not a Dart-side concern: both getters are
/// `block_on`ed on the CALLING thread, and the calling thread is the Flutter
/// UI thread. `async` on the Dart side does not move work off it, so a stall
/// here is a stall of the whole app — spinner up, no timeout, no way out. The
/// Dart side also bounds the wait (see `_profileFieldTimeout` in
/// ui/user_settings.dart), deliberately with a LARGER number, so the specific
/// wording produced here wins over the generic Dart one.
///
/// 10s, not the 20s discovery uses: this pair renders a field the user is
/// already looking at, and ten seconds is long enough to cover a slow round
/// trip while still ending well inside anyone's patience.
/// Bound for the whole two-step change-password exchange.
pub(crate) const CHANGE_PASSWORD_TIMEOUT: Duration = Duration::from_secs(20);
pub(crate) const PROFILE_FETCH_TIMEOUT: Duration = Duration::from_secs(10);

/// Maps the homeserver's `m.upload.size` (as the SDK reports it) to the FFI
/// value: bytes clamped to `i32::MAX` (the client caps attachments far below
/// that anyway), or `-1` when the server states no usable limit.
pub(crate) fn upload_limit_to_i32(limit: Option<u64>) -> i32 {
    match limit {
        Some(n) if n > 0 => n.min(i32::MAX as u64) as i32,
        _ => -1,
    }
}

/// The homeserver's upload size limit in bytes (`m.upload.size` from the media
/// config), clamped to `i32::MAX`; `-1` when unknown: the server states no
/// limit, the request failed or it timed out. "Unknown" is not an error, so
/// `last_error` is never set. A successful answer is cached for the session.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_media_upload_limit(handle: *const BareChatClient) -> i32 {
    let bc = handle_ref!(handle, -1);
    // Never hold the guard across an await.
    let cached = *bc.media_upload_limit.lock().unwrap_or_else(|p| p.into_inner());
    if let Some(v) = cached {
        return v;
    }
    let client = match client_or_int(bc) {
        Ok(c) => c,
        Err(_) => return -1,
    };
    let result = bc.rt.block_on(async {
        tokio::time::timeout(PROFILE_FETCH_TIMEOUT, client.load_or_fetch_max_upload_size()).await
    });
    match result {
        Ok(Ok(size)) => {
            let v = upload_limit_to_i32(Some(u64::from(size)));
            *bc.media_upload_limit.lock().unwrap_or_else(|p| p.into_inner()) = Some(v);
            v
        }
        _ => -1,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_own_display_name(
    handle: *const BareChatClient,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    match client_or(bc, to_c_string("")) {
        Ok(client) => {
            let result = bc.rt.block_on(async {
                tokio::time::timeout(
                    PROFILE_FETCH_TIMEOUT,
                    client.account().get_display_name(),
                )
                .await
            });
            let result = match result {
                Ok(inner) => inner,
                Err(_) => {
                    set_err(bc, "Timed out fetching the display name".to_string());
                    return to_c_string("");
                }
            };
            match result {
                Ok(name) => {
                    // Success — clear any stale error so the getter can
                    // distinguish "no name set" from "call failed".
                    *bc.last_error.lock().unwrap_or_else(|p| p.into_inner()) = String::new();
                    to_c_string(name.as_deref().unwrap_or(""))
                }
                Err(e) => {
                    // A missing display name is "no name set", not a fetch
                    // failure: record it as success with an empty string and
                    // leave last_error clear, so the client does not paint the
                    // field as failed for an account that simply has never set
                    // a display name.
                    let msg = e.to_string();
                    if msg.contains("M_NOT_FOUND")
                        || msg.contains("NotFound")
                        || msg.contains("404") {
                        *bc.last_error.lock().unwrap_or_else(|p| p.into_inner()) = String::new();
                        return to_c_string("");
                    }
                    set_err(bc, e);
                    to_c_string("")
                }
            }
        }
        Err(e) => e,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_own_avatar_url(
    handle: *const BareChatClient,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    match client_or(bc, to_c_string("")) {
        Ok(client) => {
            let result = bc.rt.block_on(async {
                tokio::time::timeout(
                    PROFILE_FETCH_TIMEOUT,
                    client.account().get_avatar_url(),
                )
                .await
            });
            let result = match result {
                Ok(inner) => inner,
                Err(_) => {
                    set_err(bc, "Timed out fetching the avatar URL".to_string());
                    return to_c_string("");
                }
            };
            match result {
                Ok(url) => {
                    *bc.last_error.lock().unwrap_or_else(|p| p.into_inner()) = String::new();
                    to_c_string(url.as_ref().map(|u| u.as_str()).unwrap_or(""))
                }
                Err(e) => { set_err(bc, e); to_c_string("") }
            }
        }
        Err(e) => e,
    }
}

/// REQ-MISC-022: replace only the avatar in an already-built member content,
/// preserving everything else (membership, displayname, is_direct, reason,
/// join_authorised_via_users_server, third_party_invite). A pure fn so the
/// preservation guarantee is unit-testable without a Client/network.
pub(crate) fn member_content_with_avatar(
    mut content: RoomMemberEventContent,
    avatar: Option<OwnedMxcUri>,
) -> RoomMemberEventContent {
    content.avatar_url = avatar;
    content
}

/// REQ-MISC-022: reflect an account-level avatar change in every room the user
/// is already joined to by sending an updated `m.room.member` state event.
/// Best-effort by design: one room's failure (rate limit, permission, offline)
/// never blocks the others; a room that fails is left to the SDK's own send
/// queue/retry and to the next sync, rather than being dropped silently or
/// blocking the whole change. Returns the number of rooms updated.
pub(crate) async fn propagate_own_avatar_to_joined_rooms(
    client: &Client,
    avatar: Option<OwnedMxcUri>,
) -> usize {
    let mut updated = 0usize;
    for room in client.joined_rooms() {
        let user_id = room.own_user_id();
        let member_event = room
            .get_state_event_static_for_key::<RoomMemberEventContent, _>(user_id)
            .await;
        let Ok(Some(RawSyncOrStrippedState::Sync(raw_event))) = member_event else {
            continue;
        };
        let Ok(event) = raw_event.deserialize() else {
            continue;
        };
        let content = match event {
            SyncStateEvent::Original(original_event) => {
                member_content_with_avatar(original_event.content, avatar.clone())
            }
            SyncStateEvent::Redacted(redacted_event) => member_content_with_avatar(
                RoomMemberEventContent::new(redacted_event.content.membership),
                avatar.clone(),
            ),
        };
        if room.send_state_event_for_key(user_id, content).await.is_ok() {
            updated += 1;
        }
    }
    updated
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_own_avatar(
    handle: *const BareChatClient,
    avatar_url: *const c_char,
) -> i32 {
    let bc = handle_ref!(handle, -1);
    let url_ref = ffi_core::cstr_arg!(bc, avatar_url);
    match client_or_int(bc) {
        Ok(client) => {
            // Empty string = remove the avatar (set_avatar_url(None)).
            let avatar: Option<OwnedMxcUri> = if url_ref.is_empty() {
                None
            } else {
                Some(OwnedMxcUri::from(url_ref))
            };
            let res: Result<usize, matrix_sdk::Error> = bc.rt.block_on(async {
                match &avatar {
                    None => client.account().set_avatar_url(None).await?,
                    Some(u) => client.account().set_avatar_url(Some(u.as_ref())).await?,
                }
                // REQ-MISC-022: only propagate after the account-level write
                // succeeded, so a failed change never half-applies.
                Ok(propagate_own_avatar_to_joined_rooms(&client, avatar.clone()).await)
            });
            match res {
                Ok(_updated) => {
                    *bc.last_error.lock().unwrap_or_else(|p| p.into_inner()) = String::new();
                    0
                }
                Err(e) => { set_err(bc, e); -1 }
            }
        }
        Err(e) => e,
    }
}

// ──────────────── custom profile fields (MSC4133) ────────────────
//
// REQ-MISC-016: BareChat only ever exposed display name and avatar. MSC4133
// extends a user's global profile (`/profile/{userId}/{key}`) with arbitrary
// additional fields — e.g. pronouns, a website, a pronunciation guide.
// matrix-sdk's `Account` already wraps the set/get/delete/list endpoints
// (see ruma-client-api's `profile::{set,get,delete}_profile_field` and
// `profile::get_profile`), so this is genuine SDK support, not a raw HTTP
// call bypassing it. Values round-trip as plain strings — good enough for
// the free-text "additional information" fields this feature targets — with
// non-string JSON values (from another client that stored something richer)
// falling back to their compact JSON text rather than being dropped.

#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_profile_field(
    handle: *mut BareChatClient,
    key: *const c_char,
    value: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let k = ffi_core::cstr_arg!(bc, key).to_owned();
    let v = ffi_core::cstr_arg!(bc, value).to_owned();
    match client_or_int(bc) {
        Ok(client) => {
            let field_value = match ProfileFieldValue::new(&k, serde_json::Value::String(v)) {
                Ok(fv) => fv,
                Err(e) => { set_err(bc, e); return -1; }
            };
            let res = bc.rt.block_on(async {
                client.account().set_profile_field(field_value).await
            });
            if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
        }
        Err(e) => e,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_profile_field(
    handle: *const BareChatClient,
    key: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let k = ffi_core::cstr_arg!(bc, key).to_owned();
    match client_or(bc, to_c_string("")) {
        Ok(client) => {
            let user_id = match client.user_id() {
                Some(u) => u.to_owned(),
                None => return to_c_string(""),
            };
            let field: ProfileFieldName = k.as_str().into();
            let result = bc.rt.block_on(async {
                client.account().fetch_profile_field_of(user_id, field).await
            });
            match result {
                Ok(Some(value)) => {
                    *bc.last_error.lock().unwrap_or_else(|p| p.into_inner()) = String::new();
                    let json_value = value.value();
                    let text = json_value.as_str().map(|s| s.to_string()).unwrap_or_else(|| json_value.to_string());
                    to_c_string(&text)
                }
                Ok(None) => { *bc.last_error.lock().unwrap_or_else(|p| p.into_inner()) = String::new(); to_c_string("") }
                Err(e) => { set_err(bc, e); to_c_string("") }
            }
        }
        Err(e) => e,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_delete_profile_field(
    handle: *mut BareChatClient,
    key: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let k = ffi_core::cstr_arg!(bc, key).to_owned();
    match client_or_int(bc) {
        Ok(client) => {
            let field: ProfileFieldName = k.as_str().into();
            let res = bc.rt.block_on(async {
                client.account().delete_profile_field(field).await
            });
            if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
        }
        Err(e) => e,
    }
}

/// Lists every field the homeserver returns for the caller's own profile,
/// excluding `avatar_url`/`displayname` (BareChat already has dedicated
/// getters/setters and UI for those two) — i.e. just the custom MSC4133
/// fields. Returns `[]` (not an error) if the homeserver doesn't return
/// anything beyond the two standard fields, or doesn't support MSC4133 at
/// all — the caller can't distinguish "server too old" from "no custom
/// fields set yet" from this alone, which is fine: both render the same
/// empty state in the UI.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_list_custom_profile_fields(
    handle: *const BareChatClient,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    match client_or(bc, to_c_string("[]")) {
        Ok(client) => {
            let result = bc.rt.block_on(async {
                tokio::time::timeout(PROFILE_FETCH_TIMEOUT, client.account().fetch_user_profile()).await
            });
            let result = match result {
                Ok(r) => r.map_err(|e| e.to_string()),
                Err(_) => Err("profile request timed out".to_string()),
            };
            match result {
                Ok(profile) => {
                    *bc.last_error.lock().unwrap_or_else(|p| p.into_inner()) = String::new();
                    let fields: Vec<serde_json::Value> = profile
                        .iter()
                        .filter(|(key, _)| key.as_str() != "avatar_url" && key.as_str() != "displayname")
                        .map(|(key, value)| {
                            let text = value.as_str().map(|s| s.to_string()).unwrap_or_else(|| value.to_string());
                            serde_json::json!({"key": key, "value": text})
                        })
                        .collect();
                    to_c_string(&serde_json::Value::Array(fields).to_string())
                }
                Err(e) => { set_err(bc, e); to_c_string("[]") }
            }
        }
        Err(e) => e,
    }
}

// ──────────────── session ────────────────

// START_END_SESSION_ON_SERVER
/// purpose: Ask the server to end this session, for no longer than
///   [`LOGOUT_SERVER_DEADLINE`].
/// output: true when the token is dead: the server ended it now, or says it
///   does not know it (ended before). false when the server did not confirm.
// END_END_SESSION_ON_SERVER
async fn end_session_on_server(client: matrix_sdk::Client) -> bool {
    let answer = tokio::time::timeout(LOGOUT_SERVER_DEADLINE, client.matrix_auth().logout()).await;
    match answer {
        Ok(Ok(_)) => true,
        Ok(Err(e)) => matches!(
            e.client_api_error_kind(),
            Some(matrix_sdk::ruma::api::error::ErrorKind::UnknownToken(_))
        ),
        Err(_) => false,
    }
}

/// How long a logout waits for the server before it finishes on this device only.
const LOGOUT_SERVER_DEADLINE: std::time::Duration = std::time::Duration::from_secs(10);

// START_BARECHAT_LOGOUT_REMOTE
/// purpose: The server half of a logout, the part that waits on the network,
///   so a caller can run it off its UI thread; [barechat_logout] then only
///   closes the client.
/// input: `handle`.
/// output: 0 when the server ended the session, 1 when it did not confirm
///   (unreachable, slow, an error), -1 with nobody logged in.
/// sideEffects: ends the session on the server; forgets the persisted session
///   whatever the answer, so the logout holds even if the client is closed
///   before [barechat_logout] is called.
// END_BARECHAT_LOGOUT_REMOTE
#[unsafe(no_mangle)]
pub extern "C" fn barechat_logout_remote(handle: *const BareChatClient) -> i32 {
    let bc = handle_ref!(handle, -1);
    let Some(client) = bc.client.clone() else { return -1 };
    let ended = bc.rt.block_on(end_session_on_server(client));
    if let Some(dp) = &bc.db_path {
        let _ = std::fs::remove_file(session_file(dp));
    }
    bc.account.remote_logout_done.store(true, std::sync::atomic::Ordering::SeqCst);
    if ended { 0 } else { 1 }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_logout(handle: *mut BareChatClient) -> i32 {
    let bc = handle_mut!(handle, -1);
    if let Some(client) = bc.client.take() {
        session_event(&bc.account, SessionEvent::UserLogout);
        clear_unread(bc);
        // Drop the Client inside block_on (not after it returns) so its
        // sqlite/crypto store connections are torn down with the tokio
        // reactor still active — see the comment in barechat_destroy.
        let asked = bc.account.remote_logout_done.swap(false, std::sync::atomic::Ordering::SeqCst);
        let session = crate::sync_apply::session_key(&client, bc.db_path.as_deref());
        bc.rt.block_on(async move {
            crate::sync_apply::settle(&session).await;
            if !asked {
                end_session_on_server(client).await;
            } else {
                drop(client);
            }
        });
        // Forget the persisted session too — otherwise the next barechat_init
        // would try to restore this now-logged-out (invalid) session.
        if let Some(dp) = &bc.db_path {
            let _ = std::fs::remove_file(session_file(dp));
        }
        0
    } else {
        -1
    }
}

/// 1 if the server ended the session for good (see `session_ended`).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_session_ended(handle: *const BareChatClient) -> i32 {
    session_is_hard_ended(&handle_ref!(handle, -1).account) as i32
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_is_logged_in(handle: *const BareChatClient) -> i32 {
    handle_ref!(handle, -1).client.as_ref().and_then(|c| c.user_id()).is_some() as i32
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_user_id(handle: *const BareChatClient) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let uid = bc.client.as_ref().and_then(|c| {
        Some(c.user_id()?.as_str().to_owned())
    });
    to_c_string(uid.as_deref().unwrap_or(""))
}
