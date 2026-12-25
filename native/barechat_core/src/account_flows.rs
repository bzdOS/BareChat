// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── sso/oidc ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_sso_url(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    redirect_url: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let redirect = ffi_core::cstr_arg!(bc, redirect_url).to_owned();
    // REQ-AUTH-017/REQ-AUTH-009: build a client for the homeserver the user
    // actually typed on the login screen, rather than reusing whatever
    // `bc.client` happens to be attached already. Before this fix,
    // barechat_init always attaches SOME client at app start (either a
    // restored session's real homeserver, or a placeholder "localhost"
    // client — see barechat_init above) and this function used it unchanged,
    // so on first use — no saved session yet — the generated SSO URL pointed
    // at the "localhost" placeholder, not the homeserver entered in the
    // login form, no matter what the user typed.
    let result = bc.rt.block_on(async {
        let client = make_client(&hs, None, None).await?;
        client.matrix_auth().get_sso_login_url(&redirect, None).await.map_err(|e| e.to_string())
    });
    match result {
        Ok(url) => to_c_string(&url),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

/// Build the Matrix UIA stage fallback web URL (REQ-AUTH-001/020, core-bypass
/// migration). Normalizes `homeserver` the same way the Dart UI did: strip one
/// trailing slash before joining, so the result matches the legacy Dart-built
/// URL byte-for-byte (auth-flow critical).
pub(crate) fn uia_fallback_url(homeserver: &str, stage: &str, session: &str) -> String {
    let root = homeserver.strip_suffix('/').unwrap_or(homeserver);
    format!("{root}/_matrix/client/v3/auth/{stage}/fallback/web?session={session}")
}

/// Returns the Matrix UIA stage fallback web URL for `homeserver`/`stage`/
/// `session` as a C string. Pure string construction (no network), so it is
/// safe to call from the UI isolate; the homeserver value is the caller's
/// resolved base URL (same input the Dart UI used before this moved to core).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_uia_fallback_url(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    stage: *const c_char,
    session: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let stage = ffi_core::cstr_arg!(bc, stage).to_owned();
    let session = ffi_core::cstr_arg!(bc, session).to_owned();
    to_c_string(&uia_fallback_url(&hs, &stage, &session))
}

/// Complete an SSO/CAS login after the browser redirected back to the app
/// with a `loginToken` — REQ-AUTH-001/REQ-AUTH-009/REQ-AUTH-017/
/// REQ-AUTH-020. `login_token` is the `loginToken` query parameter Dart
/// already extracted from the deep-link callback URI (see
/// lib/barechat/features/deep_links.dart) — this exchanges it for a real
/// session via `MatrixAuth::login_token`, the exact mechanism
/// `get_sso_login_url`'s own doc example pairs it with. Uses the same
/// spawn+poll pattern as barechat_login/barechat_register (barechat_auth_poll
/// applies the result) since it's the same kind of one-shot network login.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_login_with_token(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    login_token: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let token = ffi_core::cstr_arg!(bc, login_token).to_owned();
    let db_path = bc.db_path.clone();
    let store_key = bc.store_key;
    let auth = bc.auth.clone();
    let verification = bc.verification.clone();
    let account = bc.account.clone();
    session_event(&bc.account, crate::session_model::SessionEvent::LoginStarted);
    if let Some(task) = bc.auth_task.take() { task.abort(); }

    let task = bc.rt.spawn(async move {
        let result = with_auth_timeout(async {
            let client = make_client_for(account, &hs, db_path.as_deref(), store_key.as_ref()).await?;
            client.matrix_auth().login_token(&token)
                .initial_device_display_name("BareChat")
                .device_id(new_device_id().as_str())
                .send().await.map_err(|e| e.to_string())?;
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

/// Log in directly with an already-issued Matrix access token —
/// REQ-AUTH-020 ("provide an access token directly to the app"). An access
/// token alone doesn't identify whose session it is or which device it
/// belongs to (both required to build a `MatrixSession` — matrix-sdk has no
/// public API to send an authenticated request with an arbitrary bearer
/// token before a session exists, which would otherwise let this discover
/// them via `/account/whoami`), so — like several real Matrix clients'
/// "advanced sign-in with a token" screens — the caller supplies the user id
/// and device id alongside the token; this is the "prompts minimally to
/// complete the login process" case the requirement's `<verify>` describes,
/// as distinct from the fully-automatic `barechat_login_with_token` case
/// above (SSO/CAS redirect, where the homeserver's own login exchange
/// resolves the identity). The token is verified against the real
/// homeserver before this reports success: `restore_session` alone only
/// sets local state, so an immediate `client.whoami()` call confirms the
/// token, user id, and device id are actually valid together rather than
/// accepting whatever was pasted in at face value.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_login_with_access_token(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    user_id: *const c_char,
    device_id: *const c_char,
    access_token: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let uid_s = ffi_core::cstr_arg!(bc, user_id).to_owned();
    let device_s = ffi_core::cstr_arg!(bc, device_id).to_owned();
    let token = ffi_core::cstr_arg!(bc, access_token).to_owned();
    let db_path = bc.db_path.clone();
    let store_key = bc.store_key;
    let auth = bc.auth.clone();
    let verification = bc.verification.clone();
    let account = bc.account.clone();
    session_event(&bc.account, crate::session_model::SessionEvent::LoginStarted);
    if let Some(task) = bc.auth_task.take() { task.abort(); }

    let task = bc.rt.spawn(async move {
        let result = with_auth_timeout(async {
            let client = make_client_for(account, &hs, db_path.as_deref(), store_key.as_ref()).await?;
            let user_id = UserId::parse(&uid_s).map_err(|_| "invalid user id".to_string())?;
            if device_s.is_empty() { return Err("device id is required".to_string()); }
            let device_id: ruma::OwnedDeviceId = device_s.as_str().into();
            let session = MatrixSession {
                meta: matrix_sdk::SessionMeta { user_id, device_id },
                tokens: matrix_sdk::SessionTokens { access_token: token, refresh_token: None },
            };
            client.restore_session(session.clone()).await.map_err(|e| e.to_string())?;
            // Confirm the token genuinely works against this homeserver
            // (restore_session is purely local bookkeeping — it never talks
            // to the server) before declaring success.
            client.whoami().await.map_err(|e| format!("access token rejected: {e}"))?;
            if let Some(dp) = &db_path { save_session(dp, &hs, &session, store_key.as_ref()); }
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

// ──────────────── homeserver discovery (REQ-AUTH-011/REQ-AUTH-018) ────────────────

/// Why `GET <base>/_matrix/client/versions` did not succeed: `HTTP <code>`
/// for a non-2xx answer, otherwise the connect/transport error text.
pub(crate) async fn probe_versions(base: &str) -> Result<(), String> {
    let url = format!("{}/_matrix/client/versions", base.trim_end_matches('/'));
    let http = crate::client_build::build_http(base, || {
        reqwest::Client::builder().user_agent(USER_AGENT).timeout(Duration::from_secs(8))
    })?;
    match http.get(&url).send().await {
        Ok(r) if r.status().is_success() => Ok(()),
        Ok(r) => Err(format!("HTTP {}", r.status().as_u16())),
        Err(e) => {
            let mut msg = e.to_string();
            let mut cause = std::error::Error::source(&e);
            while let Some(c) = cause {
                msg.push_str(": ");
                msg.push_str(&c.to_string());
                cause = c.source();
            }
            Err(msg)
        }
    }
}

pub(crate) fn same_homeserver_url(a: &str, b: &str) -> bool {
    match (url::Url::parse(a), url::Url::parse(b)) {
        (Ok(a), Ok(b)) => a.as_str().trim_end_matches('/') == b.as_str().trim_end_matches('/'),
        _ => a.trim_end_matches('/') == b.trim_end_matches('/'),
    }
}

/// The 5xx status in the SDK's "the server returned an error: [502] ..." text
/// (a proxy or the homeserver itself failing, not a Matrix error code).
pub(crate) fn http_5xx_status(msg: &str) -> Option<u16> {
    let rest = &msg[msg.find("the server returned an error: [")? + "the server returned an error: [".len()..];
    let code: u16 = rest.get(..3)?.parse().ok()?;
    (500..600).contains(&code).then_some(code)
}

/// Prefix of the error [resolve_homeserver] returns when the server's
/// `.well-known` named an address that does not answer and the address the
/// user typed does not either. Followed by `<url>, which does not answer
/// (<reason>)`; `errcode_kind` maps it to `discovered_homeserver_failed`
/// and Dart's loginErrorText reads the url and reason back out of it.
pub(crate) const POINTED_TO_PREFIX: &str = "The server pointed to ";

/// The homeserver URL to use for `input` (a bare server name or a full URL),
/// after discovery.
///
/// matrix-sdk's `server_name_or_homeserver_url` performs `.well-known`
/// discovery even for a full URL and, when the document names a
/// `base_url`, returns that without ever asking it for `/versions`. A server
/// whose `.well-known` names an address that does not serve the API (wrong
/// scheme or port, a front page answering 403) therefore made login go to
/// that dead address although the typed one was right. For a typed URL (it
/// has a scheme) the discovered address is now checked with
/// `/_matrix/client/versions`; if it does not answer and differs from what was
/// typed, the typed URL is checked and used instead; if neither answers the
/// error names the discovered address and why it failed.
pub(crate) async fn resolve_homeserver(input: &str) -> Result<String, String> {
    resolve_homeserver_within(input, Duration::from_secs(20)).await
}

/// [resolve_homeserver] with the discovery bound as a parameter (tests only
/// pass something other than 20s).
async fn resolve_homeserver_within(input: &str, limit: Duration) -> Result<String, String> {
    let built = tokio::time::timeout(
        limit,
        crate::client_build::app_client_builder(input)?.server_name_or_homeserver_url(input).build(),
    )
    .await;
    let typed_full = input.starts_with("http://") || input.starts_with("https://");
    let resolved = match built {
        Err(_) => return Err("Timed out contacting the homeserver".to_string()),
        Ok(Err(e)) => return Err(describe_build_error(&e)),
        Ok(Ok(client)) => client.homeserver().to_string(),
    };
    if !input.starts_with("http://")
        && reqwest::Url::parse(&resolved).is_ok_and(|u| crate::client_build::is_remote_plain_http(&u))
    {
        return Err(crate::client_build::plain_http_refusal(&resolved));
    }
    if !typed_full {
        return Ok(resolved);
    }
    let first = match probe_versions(&resolved).await {
        Ok(()) => return Ok(resolved),
        Err(why) => why,
    };
    if same_homeserver_url(&resolved, input) {
        return Err(format!("{POINTED_TO_PREFIX}{resolved}, which does not answer ({first})"));
    }
    match probe_versions(input).await {
        Ok(()) => Ok(input.trim_end_matches('/').to_string()),
        Err(_) => Err(format!("{POINTED_TO_PREFIX}{resolved}, which does not answer ({first})")),
    }
}

// START_LOOKS_LIKE_SCHEMELESS_HOST_PORT
/// purpose: Tell a scheme-less `host:port` / IPv4 literal / `localhost` (a
///   self-hoster pointing straight at a server, who left the scheme off) from
///   a bare server name such as `matrix.org` (`.well-known` discovery input).
///   Same rule the Dart `looksLikeSchemelessHostPort` has, which still serves
///   `normalizeHomeserver`.
/// input: the trimmed text the user typed.
/// output: true for the self-hoster shape.
/// sideEffects: none.
// END_LOOKS_LIKE_SCHEMELESS_HOST_PORT
fn looks_like_schemeless_host_port(hs: &str) -> bool {
    if hs.is_empty() || hs.contains("://") {
        return false;
    }
    // A leading "//" is still scheme-less; strip it so the shape checks see host:port.
    let without_prefix = hs.strip_prefix("//").unwrap_or(hs);
    let just_host = without_prefix.split('/').next().unwrap_or("");
    let has_explicit_port = just_host
        .rsplit_once(':')
        .is_some_and(|(_, p)| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()));
    let host_only = just_host.split(':').next().unwrap_or("");
    let octets: Vec<&str> = host_only.split('.').collect();
    let is_ipv4_literal = octets.len() == 4
        && octets.iter().all(|o| (1..=3).contains(&o.len()) && o.bytes().all(|b| b.is_ascii_digit()));
    has_explicit_port || is_ipv4_literal || host_only == "localhost"
}

// START_HOMESERVER_CANDIDATES
/// purpose: The ordered addresses to try for what the user typed: HTTPS, and
///   for a scheme-less address of this machine one plain-HTTP retry. Any other
///   server is reached over plain http only when the user types `http://`.
/// input: the raw text of the homeserver field.
/// output: one address (a full URL, a bare name or empty text: itself) or two.
/// sideEffects: none.
// END_HOMESERVER_CANDIDATES
pub(crate) fn homeserver_candidates(input: &str) -> Vec<String> {
    let t = input.trim();
    if t.is_empty() || t.contains("://") {
        return vec![t.to_string()];
    }
    if looks_like_schemeless_host_port(t) {
        let https = format!("https://{t}");
        let local = reqwest::Url::parse(&https).is_ok_and(|u| crate::client_build::is_loopback_url(&u));
        let mut tries = vec![https];
        if local {
            tries.push(format!("http://{t}"));
        }
        return tries;
    }
    vec![t.to_string()]
}

/// How long one candidate may take before the walk calls it a timeout.
const HOMESERVER_TRY_BOUND: Duration = Duration::from_secs(30);

// START_RESOLVE_HOMESERVER_INPUT
/// purpose: The login form's pre-flight in one call: raw user input in, the
///   resolved homeserver URL or the error out. Walks [homeserver_candidates]
///   in order, each try bounded; the first that resolves wins; when all fail
///   the LAST candidate's error is returned (its text keeps the kind
///   `errcode_kind` / `auth_error_kind` read).
/// input: the raw homeserver field text.
/// output: the resolved URL, or the last candidate's error text; a try that
///   exceeds the bound gives "Timed out contacting the homeserver".
/// sideEffects: network probes only.
// END_RESOLVE_HOMESERVER_INPUT
pub(crate) async fn resolve_homeserver_input(input: &str) -> Result<String, String> {
    walk_homeserver_candidates(input, HOMESERVER_TRY_BOUND, |c| async move { resolve_homeserver(&c).await }).await
}

/// [resolve_homeserver_input] with the per-try bound and the per-candidate
/// resolver as parameters (tests only pass something other than the defaults).
async fn walk_homeserver_candidates<F, Fut>(input: &str, per_try: Duration, resolve: F) -> Result<String, String>
where
    F: Fn(String) -> Fut,
    Fut: std::future::Future<Output = Result<String, String>>,
{
    let candidates = homeserver_candidates(input);
    let mut last_err = String::new();
    for c in candidates {
        match tokio::time::timeout(per_try, resolve(c)).await {
            Ok(Ok(url)) => return Ok(url),
            Ok(Err(e)) => last_err = e,
            Err(_) => last_err = "Timed out contacting the homeserver".to_string(),
        }
    }
    Err(last_err)
}

/// Probe-only homeserver resolution: performs the exact same discovery
/// `make_client` does for a real login/register (bare-name `.well-known`
/// lookup, or a reachability check for a full URL — see `make_client`'s doc
/// comment) but throws the `Client` away instead of keeping it, so the UI
/// can show a distinct "Verifying server…" step (REQ-AUTH-011: "fast enough
/// not to timeout but slow enough to be visible... without blocking login")
/// before ever touching credentials — exactly what the login screen does
/// with this at lib/barechat/ui/login.dart's `_verifyHomeserver`. Takes the
/// raw field text: [resolve_homeserver_input] builds the https/http candidates
/// and bounds each try (30s). Each candidate is itself bounded to
/// 20s so a server that accepts the TCP connection but never answers can't
/// hang the "verifying" step indefinitely — long enough to cover the
/// double round trip a `server_name_or_homeserver_url` input can take
/// (well-known lookup, then its own URL-reachability fallback, each with
/// their own short retry) under a slow network, while still being a bound a
/// real hang can't hide behind.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_discover_homeserver(
    handle: *mut BareChatClient,
    input: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let hs = ffi_core::cstr_arg!(bc, input).to_owned();
    spawn_async_job(bc, &op, async move {
        resolve_homeserver_input(&hs)
            .await
            .map(|hs| serde_json::json!({"homeserver": hs}).to_string())
    })
}

// ──────────────── homeserver-scheme-ambiguity reproduction (data-loss/
// security audit 2026-08-27, Part A) ────────────────
//
// IGNORED by default (`#[ignore]`) because it dials a real, external,
// not-ours homeserver at 127.0.0.1:8449 — run explicitly with
// `cargo test -- --ignored --nocapture repro_homeserver_scheme_ambiguity`.
// Measures, against the actual server this audit was told to use, how long
// `Client::builder().server_name_or_homeserver_url(...)` takes for a
// scheme-less "127.0.0.1:8449" (what matrix-sdk treats as a bare server
// name and defaults to HTTPS for — homeserver_config.rs:120-124) versus the
// same address with an explicit "http://" scheme. This is the exact call
// `make_client`/`barechat_discover_homeserver` make, so it reproduces the
// real defect without needing the Flutter UI layer at all.
#[cfg(test)]
mod homeserver_scheme_ambiguity_repro {
    use matrix_sdk::Client;
    use std::time::{Duration, Instant};

    #[tokio::test]
    #[ignore]
    async fn repro_homeserver_scheme_ambiguity() {
        let no_scheme = "127.0.0.1:8449";
        let with_scheme = "http://127.0.0.1:8449";

        let t0 = Instant::now();
        let no_scheme_result = tokio::time::timeout(
            Duration::from_secs(30),
            Client::builder().server_name_or_homeserver_url(no_scheme).build(),
        )
        .await;
        let no_scheme_elapsed = t0.elapsed();
        println!(
            "[repro] input={no_scheme:?} elapsed={no_scheme_elapsed:?} result={:?}",
            no_scheme_result.as_ref().map(|r| r.is_ok())
        );

        let t1 = Instant::now();
        let with_scheme_result = tokio::time::timeout(
            Duration::from_secs(30),
            Client::builder().server_name_or_homeserver_url(with_scheme).build(),
        )
        .await;
        let with_scheme_elapsed = t1.elapsed();
        println!(
            "[repro] input={with_scheme:?} elapsed={with_scheme_elapsed:?} result={:?}",
            with_scheme_result.as_ref().map(|r| r.is_ok())
        );

        // Falsifiable claim: the scheme-less input takes dramatically
        // longer than the explicit-scheme input against this real server —
        // this is the defect itself, at the matrix-sdk layer BareChat
        // depends on. (This crate's own fix lives in the Dart UI layer —
        // see lib/barechat/ui/login.dart's `looksLikeSchemelessHostPort` —
        // because matrix-sdk's default-HTTPS behavior for a bare server
        // name is spec-correct for the *real* bare-server-name case and is
        // deliberately left unchanged here.)
        assert!(
            no_scheme_elapsed > with_scheme_elapsed + Duration::from_secs(1),
            "expected the scheme-less attempt ({no_scheme_elapsed:?}) to take \
             meaningfully longer than the explicit-scheme attempt \
             ({with_scheme_elapsed:?}) — if it didn't, the underlying \
             matrix-sdk defect this reproduces may have changed upstream"
        );
    }
}

// ──────────────── password recovery (REQ-AUTH-007) ────────────────

/// Generate an opaque client-side secret for a 3PID validation session
/// (spec: "Client-generated secret string used to protect this session").
/// Doesn't need cryptographic randomness (the server never trusts it alone —
/// it's paired with the server-issued `sid`), so this avoids pulling in a
/// `rand` dependency purely for one throwaway id: a nanosecond timestamp is
/// unique enough for a single in-flight validation session.
pub(crate) fn gen_client_secret() -> String {
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or_default();
    format!("bc{nanos:x}")
}

/// Request a password-reset email — REQ-AUTH-007, step 1 of the spec's
/// "email-based" flow (`POST /_matrix/client/v3/account/password/email/
/// requestToken`; https://spec.matrix.org/v1.11/client-server-api/#post_matrixclientv3accountpasswordemailrequesttoken).
/// Returns `{"sid":"...","client_secret":"..."}` on success — both values
/// Dart must hold onto and pass back to
/// [`barechat_confirm_password_reset`] once the user has clicked the link in
/// the email. Works on an anonymous client (this happens before any login),
/// like registration.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_request_password_reset(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    email: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let email = ffi_core::cstr_arg!(bc, email).to_owned();
    spawn_async_job(bc, &op, async move {
        let client = make_client(&hs, None, None).await?;
        let secret = gen_client_secret();
        let client_secret = ClientSecret::parse(&secret).map_err(|e| e.to_string())?;
        let req = request_password_change_token_via_email::v3::Request::new(
            client_secret, email, UInt::from(1u32),
        );
        let resp = client.send(req).await.map_err(|e| e.to_string())?;
        Ok(serde_json::json!({"sid": resp.sid.to_string(), "client_secret": secret}).to_string())
    })
}

/// Resend the password-reset email with a fresh `send_attempt` counter
/// (REQ-AUTH-029, applied here too since it's the same underlying mechanism
/// as the registration verification codes below) — same request, but
/// `send_attempt` must increase or a homeserver may treat it as a duplicate/
/// replay of the first request rather than "resend" (spec: "send_attempt...
/// used to distinguish protocol level retries from requests to re-send the
/// email"). Reuses the SAME `client_secret` (a fresh one would start an
/// unrelated validation session), generating a new one only isn't
/// appropriate here.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_resend_password_reset(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    email: *const c_char,
    client_secret: *const c_char,
    send_attempt: i32,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let email = ffi_core::cstr_arg!(bc, email).to_owned();
    let secret = ffi_core::cstr_arg!(bc, client_secret).to_owned();
    spawn_async_job(bc, &op, async move {
        let client = make_client(&hs, None, None).await?;
        let client_secret = ClientSecret::parse(&secret).map_err(|e| e.to_string())?;
        let req = request_password_change_token_via_email::v3::Request::new(
            client_secret, email, UInt::from(send_attempt.max(1) as u32),
        );
        let resp = client.send(req).await.map_err(|e| e.to_string())?;
        Ok(serde_json::json!({"sid": resp.sid.to_string(), "client_secret": secret}).to_string())
    })
}

/// Complete a password reset — REQ-AUTH-007, step 2. `sid`/`client_secret`
/// are from [`barechat_request_password_reset`], after the user has clicked
/// the validation link the homeserver emailed them (out of band — the
/// homeserver marks that `sid` validated when it does, this call doesn't see
/// the click itself). Mirrors `barechat_change_password`'s UIA pattern
/// (native/barechat_core/src/lib.rs — the first attempt always 401s to
/// obtain a UIA session id) but for the logged-out "I forgot it" case: the
/// `change_password` endpoint accepts `AccessTokenOptional`
/// (ruma-client-api-0.24.0 src/account/change_password.rs), so an anonymous
/// client can call it at all, and the UIA stage it needs here is
/// `m.login.email.identity` (proving the 3PID) rather than
/// `m.login.password` (proving the old password, which by definition isn't
/// available in a forgot-password flow).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_confirm_password_reset(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    sid: *const c_char,
    client_secret: *const c_char,
    new_password: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let sid_s = ffi_core::cstr_arg!(bc, sid).to_owned();
    let secret_s = ffi_core::cstr_arg!(bc, client_secret).to_owned();
    let new_p = ffi_core::cstr_arg!(bc, new_password).to_owned();

    let res = bc.rt.block_on(async {
        let client = make_client(&hs, None, None).await?;
        // Validate the ids are well-formed before making any request.
        SessionId::parse(&sid_s).map_err(|e| e.to_string())?;
        ClientSecret::parse(&secret_s).map_err(|e| e.to_string())?;
        let first = change_password::v3::Request::new(new_p.clone());
        match client.send(first).await {
            Ok(_) => Ok(()),
            Err(first_err) => {
                let info = first_err.as_uiaa_response()
                    .ok_or_else(|| first_err.to_string())?;
                // EmailIdentity/ThirdpartyIdCredentials are #[non_exhaustive]
                // (no public struct-literal construction from outside ruma),
                // so build this stage the same way parse_auth_data does for
                // Dart-supplied stages: through AuthData::new's JSON path.
                let mut data = serde_json::Map::new();
                data.insert("threepid_creds".to_string(), serde_json::json!({
                    "sid": sid_s, "client_secret": secret_s,
                }));
                let auth = uiaa::AuthData::new("m.login.email.identity", info.session.clone(), data)
                    .map_err(|e| e.to_string())?;
                let mut retry = change_password::v3::Request::new(new_p);
                retry.auth = Some(auth);
                client.send(retry).await.map(|_| ()).map_err(|e| e.to_string())
            }
        }
    });
    match res { Ok(()) => 0, Err(e) => { set_err(bc, e); -1 } }
}

// ──────────────── phone/email registration identifiers (REQ-AUTH-025) ────────────────

/// Request a registration verification code via email — REQ-AUTH-025/029
/// (`POST /_matrix/client/v3/register/email/requestToken`). Returns
/// `{"sid":...,"client_secret":...,"submit_url":...}` (the last one absent
/// when the server doesn't return one — see
/// `barechat_submit_verification_token`'s doc comment for what it's for);
/// complete registration afterward via `barechat_register_with_auth` with
/// `{"type":"m.login.email.identity","threepid_creds":{"sid":...,
/// "client_secret":...},"session":<from REGISTER_UIA_REQUIRED>}`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_request_registration_token_email(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    email: *const c_char,
    send_attempt: i32,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let email = ffi_core::cstr_arg!(bc, email).to_owned();
    spawn_async_job(bc, &op, async move {
        let client = make_client(&hs, None, None).await?;
        let secret = gen_client_secret();
        let client_secret = ClientSecret::parse(&secret).map_err(|e| e.to_string())?;
        let req = request_registration_token_via_email::v3::Request::new(
            client_secret, email, UInt::from(send_attempt.max(1) as u32),
        );
        let resp = client.send(req).await.map_err(|e| e.to_string())?;
        Ok(serde_json::json!({
            "sid": resp.sid.to_string(), "client_secret": secret, "submit_url": resp.submit_url,
        }).to_string())
    })
}

/// Request a registration verification code via SMS — REQ-AUTH-025
/// (`m.login.msisdn`, `POST /_matrix/client/v3/register/msisdn/
/// requestToken`). `country` is a two-letter ISO 3166 code (spec). Same
/// response/completion shape as
/// [`barechat_request_registration_token_email`], with
/// `"type":"m.login.msisdn"` at the completion step instead.
///
/// `submit_url` matters far more here than for email: per spec ("URL to
/// submit validation token to. If omitted, verification happens without
/// client" — ruma-client-api-0.24.0's
/// `request_registration_token_via_msisdn::v3::Response`), an SMS code has
/// no clickable link the user can tap the way an emailed link works, so
/// when this field IS present the app itself must POST the code the user
/// received to that URL (see `barechat_submit_verification_token`) BEFORE
/// the `sid` is validated server-side and usable in the `m.login.msisdn`
/// UIA stage. Previously this response dropped `submit_url` entirely, and
/// the Dart UI's "Verification code" text field (REQ-AUTH-028) collected a
/// code from the user but never sent it anywhere — so real msisdn
/// registration would always have failed the eventual UIA stage with an
/// unvalidated sid on any homeserver that actually requires client-side
/// submission (this project's own test homeserver has phone registration
/// disabled entirely — see REQ-AUTH-025's audit gap — so this was never
/// surfaced by live testing against it).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_request_registration_token_msisdn(
    handle: *mut BareChatClient,
    homeserver: *const c_char,
    country: *const c_char,
    phone_number: *const c_char,
    send_attempt: i32,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let hs = ffi_core::cstr_arg!(bc, homeserver).to_owned();
    let country = ffi_core::cstr_arg!(bc, country).to_owned();
    let phone = ffi_core::cstr_arg!(bc, phone_number).to_owned();
    spawn_async_job(bc, &op, async move {
        let client = make_client(&hs, None, None).await?;
        let secret = gen_client_secret();
        let client_secret = ClientSecret::parse(&secret).map_err(|e| e.to_string())?;
        let req = request_registration_token_via_msisdn::v3::Request::new(
            client_secret, country, phone, UInt::from(send_attempt.max(1) as u32),
        );
        let resp = client.send(req).await.map_err(|e| e.to_string())?;
        Ok(serde_json::json!({
            "sid": resp.sid.to_string(), "client_secret": secret, "submit_url": resp.submit_url,
        }).to_string())
    })
}

/// POST a received verification code to `submit_url`, per the generic 3PID
/// "submitToken" contract every Matrix implementation of this uses:
/// `{"sid":...,"client_secret":...,"token":...}` -> `{"success": bool}`.
/// A plain, independently testable async fn (see `submit_verification_token_tests`
/// below, mirroring `make_client_tests`'s mock-homeserver pattern) — the FFI
/// wrapper `barechat_submit_verification_token` below is a thin
/// cstr-unwrap-and-block_on shim around this.
pub(crate) async fn submit_verification_token(
    url: &str, sid: &str, client_secret: &str, token: &str,
) -> Result<(), String> {
    // The code is submitted over https, or to this machine.
    let safe = reqwest::Url::parse(url)
        .is_ok_and(|u| u.scheme() == "https" || crate::client_build::is_loopback_url(&u));
    if !safe {
        return Err("The server gave an address without https for the code".to_string());
    }
    let http = crate::client_build::build_http(url, || {
        reqwest::Client::builder().user_agent(USER_AGENT).redirect(reqwest::redirect::Policy::none())
    })?;
    let resp = http.post(url)
        .json(&serde_json::json!({"sid": sid, "client_secret": client_secret, "token": token}))
        .send().await.map_err(|e| e.to_string())?;
    let status = resp.status();
    let body: serde_json::Value = resp.json().await.unwrap_or(serde_json::Value::Null);
    let success = body.get("success").and_then(|v| v.as_bool()).unwrap_or(false);
    if success {
        Ok(())
    } else if !status.is_success() {
        Err(format!("Verification failed: HTTP {status}"))
    } else {
        Err("The verification code was not accepted.".to_string())
    }
}

#[cfg(test)]
mod submit_verification_token_tests {
    // REQ-AUTH-025: regression coverage for the exact gap the audit found —
    // `barechat_request_registration_token_msisdn` previously dropped
    // `submit_url` entirely, and the Dart UI's "Verification code" field
    // collected a code from the user but never sent it anywhere, so a real
    // msisdn registration would always fail the eventual UIA stage with an
    // unvalidated sid on any homeserver that actually needs client-side
    // submission. This can't be proven against this project's own test
    // Synapse (phone registration is disabled there entirely — see
    // REQ-AUTH-025's audit entry), so — the same standard already used for
    // REQ-AUTH-008's TLS-certificate test — a tiny local mock server stands
    // in for a real identity server's `submit_url` endpoint.
    use super::submit_verification_token;
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Accepts exactly one connection, reads one full request (headers +
    /// `Content-Length` body), records the parsed JSON body, and replies
    /// with `response_body`.
    async fn serve_one(listener: TcpListener, captured: Arc<Mutex<Option<serde_json::Value>>>, response_body: &'static str) {
        let (mut socket, _) = listener.accept().await.expect("accept");
        let mut buf = vec![0u8; 8192];
        let mut pending = Vec::new();
        let header_end = loop {
            if let Some(idx) = find_subslice(&pending, b"\r\n\r\n") { break idx + 4; }
            let n = socket.read(&mut buf).await.expect("read headers");
            pending.extend_from_slice(&buf[..n]);
        };
        let header_text = String::from_utf8_lossy(&pending[..header_end]).to_lowercase();
        let content_length: usize = header_text
            .lines()
            .find_map(|l| l.strip_prefix("content-length:").map(|v| v.trim().parse().unwrap_or(0)))
            .unwrap_or(0);
        while pending.len() < header_end + content_length {
            let n = socket.read(&mut buf).await.expect("read body");
            pending.extend_from_slice(&buf[..n]);
        }
        let body_bytes = &pending[header_end..header_end + content_length];
        *captured.lock().unwrap() = serde_json::from_slice(body_bytes).ok();

        let response = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
            response_body.len(), response_body,
        );
        let _ = socket.write_all(response.as_bytes()).await;
        let _ = socket.flush().await;
    }

    fn find_subslice(haystack: &[u8], needle: &[u8]) -> Option<usize> {
        haystack.windows(needle.len()).position(|w| w == needle)
    }

    #[tokio::test]
    async fn success_response_sends_correct_body_and_returns_ok() {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock submit_url server");
        let addr = listener.local_addr().expect("local_addr");
        let captured: Arc<Mutex<Option<serde_json::Value>>> = Arc::new(Mutex::new(None));
        let server = tokio::spawn(serve_one(listener, captured.clone(), r#"{"success":true}"#));

        let result = tokio::time::timeout(
            std::time::Duration::from_secs(10),
            submit_verification_token(&format!("http://{addr}/submit"), "sid123", "secret456", "654321"),
        ).await.expect("submit_verification_token did not finish within 10s");
        server.abort();

        assert!(result.is_ok(), "expected Ok on success:true, got {result:?}");
        let sent = captured.lock().unwrap().clone().expect("mock server never received a request body");
        assert_eq!(sent["sid"], "sid123");
        assert_eq!(sent["client_secret"], "secret456");
        assert_eq!(sent["token"], "654321");
    }

    #[tokio::test]
    async fn a_code_is_not_posted_over_http_to_another_machine() {
        let err = submit_verification_token("http://192.0.2.1/submit", "sid", "secret", "1")
            .await
            .expect_err("refused");
        assert!(err.contains("without https"), "{err}");
    }

    #[tokio::test]
    async fn a_code_is_not_carried_on_by_a_redirect() {
        let target = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let target_url = format!("http://{}/submit", target.local_addr().unwrap());
        let captured: Arc<Mutex<Option<serde_json::Value>>> = Arc::new(Mutex::new(None));
        let second = tokio::spawn(serve_one(target, captured.clone(), r#"{"success":true}"#));
        let first = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let addr = first.local_addr().unwrap();
        let redirect = tokio::spawn(async move {
            let (mut socket, _) = first.accept().await.expect("accept");
            let mut buf = vec![0u8; 8192];
            let _ = socket.read(&mut buf).await;
            let out = format!("HTTP/1.1 307 Temporary Redirect\r\nLocation: {target_url}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            let _ = socket.write_all(out.as_bytes()).await;
        });
        let result = tokio::time::timeout(
            std::time::Duration::from_secs(10),
            submit_verification_token(&format!("http://{addr}/submit"), "sid", "secret", "1"),
        ).await.expect("in time");
        redirect.abort();
        second.abort();
        assert!(result.is_err(), "{result:?}");
        assert!(captured.lock().unwrap().is_none(), "the second address got the request");
    }

    #[tokio::test]
    async fn success_false_is_reported_as_an_error_not_silently_ok() {
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock submit_url server");
        let addr = listener.local_addr().expect("local_addr");
        let captured: Arc<Mutex<Option<serde_json::Value>>> = Arc::new(Mutex::new(None));
        let server = tokio::spawn(serve_one(listener, captured, r#"{"success":false}"#));

        let result = tokio::time::timeout(
            std::time::Duration::from_secs(10),
            submit_verification_token(&format!("http://{addr}/submit"), "sid", "secret", "000000"),
        ).await.expect("submit_verification_token did not finish within 10s");
        server.abort();

        assert!(result.is_err(), "a wrong/rejected code (success:false) must be reported as an error");
    }

    #[tokio::test]
    async fn unreachable_url_is_a_clean_error_not_a_panic() {
        // Nothing is listening on this port (bound, then immediately
        // dropped, freeing it back up without anything ever accepting on
        // it) — a real "identity server is down" case.
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let addr = listener.local_addr().expect("local_addr");
        drop(listener);

        let result = tokio::time::timeout(
            std::time::Duration::from_secs(10),
            submit_verification_token(&format!("http://{addr}/submit"), "sid", "secret", "000000"),
        ).await.expect("submit_verification_token did not finish within 10s");

        assert!(result.is_err(), "an unreachable submit_url must be a clean error, not a hang/panic");
    }
}

/// Submit a received verification code (SMS or email) back to whatever
/// `submit_url` `barechat_request_registration_token_msisdn`/`_email`
/// returned — REQ-AUTH-025. `submit_url` is an arbitrary third-party URL (an
/// identity server, or the homeserver's own native-validation endpoint), not
/// part of ruma's typed `metadata!` API surface (which only knows how to
/// call the homeserver's own base URL), so this is a plain JSON POST via
/// `reqwest` (already in the dependency tree transitively via matrix-sdk's
/// own HTTP backend — see this crate's Cargo.toml) rather than a
/// `Client::send` call. Returns 0 and marks the sid validated server-side on
/// `success: true`; -1 with a descriptive error (via `barechat_last_error`)
/// on a network failure, a non-2xx response, or `success: false`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_submit_verification_token(
    handle: *mut BareChatClient,
    submit_url: *const c_char,
    sid: *const c_char,
    client_secret: *const c_char,
    token: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let url = ffi_core::cstr_arg!(bc, submit_url).to_owned();
    let sid = ffi_core::cstr_arg!(bc, sid).to_owned();
    let client_secret = ffi_core::cstr_arg!(bc, client_secret).to_owned();
    let token = ffi_core::cstr_arg!(bc, token).to_owned();

    let res = bc.rt.block_on(submit_verification_token(&url, &sid, &client_secret, &token));
    match res { Ok(()) => 0, Err(e) => { set_err(bc, e); -1 } }
}

#[cfg(test)]
mod discovery_timeout_tests {
    use super::*;

    /// Discovery against a server that accepts the connection and never
    /// answers must end in the native timeout text, and that text must be
    /// classified as the `timeout` kind (what Dart's loginErrorText keys on).
    #[tokio::test]
    async fn silent_server_gives_timeout_text_and_kind() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let started = std::time::Instant::now();
        let err = resolve_homeserver_within(&url, Duration::from_secs(2))
            .await
            .expect_err("a silent server must not resolve");
        assert!(started.elapsed() < Duration::from_secs(10), "took {:?}", started.elapsed());
        assert!(err.contains("Timed out contacting the homeserver"), "got: {err}");
        assert_eq!(crate::error_kinds::auth_error_kind(&err), Some("timeout"));
        drop(listener);
    }
}

// START_HOMESERVER_INPUT_TESTS
// purpose: Behaviour tests of the raw-input homeserver resolution
//   (REQ-AUTH-011/018): candidate rules ported from the Dart
//   `homeserverCandidates`, the https-then-http walk on a mock homeserver,
//   the last candidate's error kind, the per-try bound, and the full-URL case.
#[cfg(test)]
mod uia_fallback_url_tests {
    // REQ-AUTH-001/020, REQ-ARCH-001 core-bypass migration: the URL builder
    // must match the legacy Dart-built URL byte-for-byte (trailing-slash
    // normalization identical to Dart's `root` computation), because a
    // changed URL breaks UIA registration/login and SSO delete (auth-flow).
    use super::uia_fallback_url;

    #[test]
    fn builds_login_stage_url_without_trailing_slash() {
        assert_eq!(
            uia_fallback_url("https://matrix.example.org", "m.login.password", "sess1"),
            "https://matrix.example.org/_matrix/client/v3/auth/m.login.password/fallback/web?session=sess1",
        );
    }

    #[test]
    fn builds_sso_stage_url_stripping_trailing_slash() {
        assert_eq!(
            uia_fallback_url("https://matrix.example.org/", "m.login.sso", "sess2"),
            "https://matrix.example.org/_matrix/client/v3/auth/m.login.sso/fallback/web?session=sess2",
        );
    }

    #[test]
    fn preserves_root_without_double_slash() {
        // A root that already has no trailing slash must not gain one, and a
        // root that does must not produce a double slash before `_matrix`.
        let a = uia_fallback_url("http://127.0.0.1:8448", "m.login.dummy", "s");
        let b = uia_fallback_url("http://127.0.0.1:8448/", "m.login.dummy", "s");
        assert_eq!(a, b);
        assert!(a.contains("8448/_matrix/client/v3/auth/"));
        assert!(!a.contains("8448//_matrix"));
    }
}

// END_HOMESERVER_INPUT_TESTS
#[cfg(test)]
mod homeserver_input_tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    /// Plain-HTTP mock homeserver: serves `/_matrix/client/versions`, 404 for the
    /// rest, and drops a connection whose first bytes are not an HTTP request
    /// (what an https attempt against a plain port looks like: a TLS hello).
    async fn plain_http_homeserver() -> std::net::SocketAddr {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else { return };
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 8192];
                    let n = match sock.read(&mut buf).await { Ok(n) if n > 0 => n, _ => return };
                    let head = String::from_utf8_lossy(&buf[..n]).to_string();
                    if !head.starts_with("GET ") { return; }
                    let path = head.split_whitespace().nth(1).unwrap_or("/");
                    let (code, body) = if path.contains("/_matrix/client/versions") {
                        (200, r#"{"versions":["v1.1"]}"#)
                    } else { (404, "{}") };
                    let resp = format!(
                        "HTTP/1.1 {code} X\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len());
                    let _ = sock.write_all(resp.as_bytes()).await;
                });
            }
        });
        addr
    }

    #[test]
    fn candidates_follow_the_dart_rules() {
        assert_eq!(homeserver_candidates("127.0.0.1:8449"), ["https://127.0.0.1:8449", "http://127.0.0.1:8449"]);
        assert_eq!(homeserver_candidates("  localhost:8008 "), ["https://localhost:8008", "http://localhost:8008"]);
        assert_eq!(homeserver_candidates("localhost"), ["https://localhost", "http://localhost"]);
        assert_eq!(homeserver_candidates("127.0.0.1"), ["https://127.0.0.1", "http://127.0.0.1"]);
        // Another machine: https only, the user types http:// himself.
        for typed in ["192.0.2.1:8448", "203.0.113.5", "matrix.example:8008", "127.example.org:8448"] {
            assert_eq!(homeserver_candidates(typed), [format!("https://{typed}")]);
        }
        assert_eq!(homeserver_candidates("//127.0.0.1:8449"), ["https:////127.0.0.1:8449", "http:////127.0.0.1:8449"]);
        assert_eq!(homeserver_candidates("http://127.0.0.1:8449"), ["http://127.0.0.1:8449"]);
        assert_eq!(homeserver_candidates("https://matrix.org"), ["https://matrix.org"]);
        assert_eq!(homeserver_candidates("matrix.org"), ["matrix.org"]);
        assert_eq!(homeserver_candidates(""), [""]);
    }

    /// (a) https fails, http answers: the result is the http address.
    #[tokio::test]
    async fn schemeless_input_falls_back_to_http_when_https_fails() {
        let addr = plain_http_homeserver().await;
        let got = tokio::time::timeout(Duration::from_secs(20), resolve_homeserver_input(&addr.to_string()))
            .await
            .expect("did not finish")
            .expect("the http candidate answers");
        assert_eq!(got.trim_end_matches('/'), format!("http://{addr}"));
    }

    /// (b) every candidate fails: the error is the LAST candidate's, with its kind.
    #[tokio::test]
    async fn all_candidates_failing_returns_the_last_error_kind() {
        let err = walk_homeserver_candidates("localhost:8448", Duration::from_secs(5), |c| async move {
            if c.starts_with("https://") {
                Err("dns error: failed to lookup address".to_string())
            } else {
                Err("the server returned an error: [502] <non-json bytes>".to_string())
            }
        })
        .await
        .expect_err("all fail");
        assert!(err.contains("[502]"), "must be the http (last) candidate's error: {err}");
        assert_eq!(crate::error_kinds::errcode_kind(&err), Some("server_error"));
    }

    /// (c) a candidate that never answers is cut at the (injected) bound.
    #[tokio::test]
    async fn a_silent_candidate_is_cut_at_the_bound() {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let started = std::time::Instant::now();
        let err = walk_homeserver_candidates(&url, Duration::from_millis(300), |c| async move { resolve_homeserver(&c).await })
            .await
            .expect_err("a silent server must not resolve");
        assert!(started.elapsed() < Duration::from_secs(5), "took {:?}", started.elapsed());
        assert!(err.contains("Timed out contacting the homeserver"), "got: {err}");
        assert_eq!(crate::error_kinds::auth_error_kind(&err), Some("timeout"));
        drop(listener);
    }

    /// (d) a full URL is tried once, as typed, and nothing else.
    #[tokio::test]
    async fn a_full_url_tries_only_itself() {
        for typed in ["http://127.0.0.1:8449", "https://matrix.org"] {
            let seen = Arc::new(Mutex::new(Vec::<String>::new()));
            let s2 = seen.clone();
            let err = walk_homeserver_candidates(typed, Duration::from_secs(5), move |c| {
                let s2 = s2.clone();
                async move { s2.lock().unwrap().push(c); Err("connection refused".to_string()) }
            })
            .await
            .expect_err("fails");
            assert_eq!(*seen.lock().unwrap(), vec![typed.to_string()]);
            assert_eq!(err, "connection refused");
        }
    }
}
