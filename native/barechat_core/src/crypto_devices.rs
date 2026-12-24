// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── e2ee ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_devices(
    handle: *const BareChatClient,
    user_id: *const c_char,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let uid_str = ffi_core::cstr_arg!(bc, user_id);
    let uid = match UserId::parse(uid_str) {
        Ok(u) => u,
        Err(_) => return err_json("invalid user_id"),
    };
    let client = match &bc.client {
        Some(c) => c,
        None => return err_json("not logged in"),
    };
    let result = bc.rt.block_on(async {
        crate::e2ee_guard::read_user_devices(&client, &uid).await
    });
    match result {
        Ok(devices) => {
            let own = client.device_id();
            let json: Vec<serde_json::Value> = devices.devices().map(|d| {
                serde_json::json!({
                    "device_id": d.device_id().as_str(),
                    "display_name": d.display_name(),
                    "is_verified": d.is_verified(),
                    "is_current": own == Some(d.device_id()),
                })
            }).collect();
            to_c_string(&serde_json::to_string(&json).unwrap_or_default())
        }
        Err(e) => { set_err(bc, e); err_json("no devices") }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_verify_device(
    handle: *const BareChatClient,
    user_id: *const c_char,
    device_id: *const c_char,
) -> i32 {
    let bc = handle_ref!(handle, -1);
    let uid_str = ffi_core::cstr_arg!(bc, user_id);
    let did_str = ffi_core::cstr_arg!(bc, device_id);
    let uid = match UserId::parse(uid_str) { Ok(u) => u, Err(_) => { set_err(bc, "invalid user_id"); return -1 } };
    let client = match &bc.client { Some(c) => c, None => { set_err(bc, "not logged in"); return -1 } };
    let result = bc.rt.block_on(async {
        match crate::e2ee_guard::read_user_devices(&client, &uid).await {
            Ok(devices) => {
                for d in devices.devices() {
                    if d.device_id().as_str() == did_str {
                        return d.verify().await.map_err(|e| e.to_string());
                    }
                }
                Err("device not found".to_string())
            }
            Err(e) => Err(e.to_string()),
        }
    });
    match result {
        Ok(()) => 0,
        Err(e) => { set_err(bc, e); -1 }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_cross_signing_status(
    handle: *const BareChatClient,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let client = match &bc.client { Some(c) => c, None => return err_json("not logged in") };
    let status = bc.rt.block_on(async {
        client.encryption().cross_signing_status().await
    });
    match status {
        Some(s) => to_c_string(&serde_json::json!({
            "has_master": s.has_master,
            "has_self_signing": s.has_self_signing,
            "has_user_signing": s.has_user_signing,
        }).to_string()),
        None => err_json("no status"),
    }
}

/// Sentinel `barechat_last_error()` text meaning "the homeserver requires
/// User-Interactive Auth (UIA) for this operation" — REQ-AUTH-026. Dart
/// checks for this exact string to distinguish "please prompt for a
/// password and retry via barechat_bootstrap_cross_signing_with_password"
/// from a genuine failure.
pub(crate) const UIA_REQUIRED: &str = "UIA_REQUIRED";

#[unsafe(no_mangle)]
pub extern "C" fn barechat_bootstrap_cross_signing(
    handle: *mut BareChatClient,
) -> i32 {
    let bc = handle_ref!(handle, -1);
    let client = match &bc.client { Some(c) => c.clone(), None => { set_err(bc, "not logged in"); return -1 } };
    let res = bc.rt.block_on(async {
        client.encryption().bootstrap_cross_signing(None).await
    });
    match res {
        Ok(()) => 0,
        Err(e) => {
            // Homeserver requires UIA (e.g. a password) for this operation —
            // surface a distinct, checkable marker instead of a generic
            // error so the UI can prompt and retry rather than just failing.
            if e.as_uiaa_response().is_some() {
                set_err(bc, UIA_REQUIRED);
            } else {
                set_err(bc, e);
            }
            -1
        }
    }
}

/// Retry bootstrap_cross_signing with a UIA password response — REQ-AUTH-026.
/// Loops up to 4 iterations (matching register_with_uia_loop's own retry
/// budget), re-running the whole handshake on each pass so the UIA session
/// id is always fresh from the server's latest response — never cached from
/// an earlier call that may have expired or been superseded.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_bootstrap_cross_signing_with_password(
    handle: *mut BareChatClient,
    password: *const c_char,
) -> i32 {
    let bc = handle_ref!(handle, -1);
    let pw = ffi_core::cstr_arg!(bc, password).to_owned();
    let client = match &bc.client { Some(c) => c.clone(), None => { set_err(bc, "not logged in"); return -1 } };
    let uid = match client.user_id() { Some(u) => u.to_string(), None => { set_err(bc, "not logged in"); return -1 } };
    let res = bc.rt.block_on(async {
        for attempt in 0..4 {
            match client.encryption().bootstrap_cross_signing(None).await {
                Ok(()) => return Ok(()),
                Err(e) => {
                    let Some(info) = e.as_uiaa_response() else { return Err(e.to_string()) };
                    let mut auth = uiaa::Password::new(
                        uiaa::UserIdentifier::Matrix(uiaa::MatrixUserIdentifier::new(uid.clone())),
                        pw.clone(),
                    );
                    auth.session = info.session.clone();
                    match client.encryption()
                        .bootstrap_cross_signing(Some(uiaa::AuthData::Password(auth)))
                        .await
                    {
                        Ok(()) => return Ok(()),
                        Err(e2) => {
                            // If the retry itself returns UIA (session expired,
                            // server needs another stage), loop and try again
                            // with a fresh session from the next attempt.
                            if e2.as_uiaa_response().is_some() && attempt < 3 {
                                continue;
                            }
                            return Err(e2.to_string());
                        }
                    }
                }
            }
        }
        Err("cross-signing bootstrap requires more UIA attempts than expected".to_string())
    });
    match res { Ok(()) => 0, Err(e) => { set_err(bc, e); -1 } }
}

// ──────────────── interactive SAS device verification (REQ-E2EE-001) ────────────────

/// List verification requests received from other devices that this handle
/// hasn't already accepted/started driving. Cleared of an entry once
/// barechat_verification_accept is called for its flow_id.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_verification_incoming(handle: *const BareChatClient) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let incoming = bc.verification.lock().unwrap().incoming.clone();
    let json: Vec<serde_json::Value> = incoming.iter().map(|i| serde_json::json!({
        "user_id": i.user_id, "device_id": i.device_id, "flow_id": i.flow_id,
    })).collect();
    to_c_string(&serde_json::to_string(&json).unwrap_or_default())
}

/// Start an interactive verification with a specific device (self-verifying
/// one of the current user's own other devices, or another user's device —
/// the SAS protocol supports both; BareChat's devices UI only ever targets
/// the current user's own devices). Only one active flow per handle.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_verification_start(
    handle: *mut BareChatClient,
    user_id: *const c_char,
    device_id: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let uid = match UserId::parse(ffi_core::cstr_arg!(bc, user_id)) { Ok(u) => u, Err(_) => { set_err(bc, "invalid user_id"); return -1 } };
    let did = ffi_core::cstr_arg!(bc, device_id).to_owned();
    let client = match &bc.client { Some(c) => c.clone(), None => { set_err(bc, "not logged in"); return -1 } };
    let res = bc.rt.block_on(async move {
        let device = client.encryption().get_device(&uid, did.as_str().into()).await
            .map_err(|e| e.to_string())?
            .ok_or_else(|| "device not found".to_string())?;
        device.request_verification().await.map_err(|e| e.to_string())
    });
    match res {
        Ok(request) => {
            bc.verification.lock().unwrap().flow = Some(VerificationFlow::Request { request, we_started: true });
            0
        }
        Err(e) => { set_err(bc, e); -1 }
    }
}

/// Accept an incoming verification request (identified by the flow_id from
/// barechat_verification_incoming) and start driving it from this side.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_verification_accept(
    handle: *mut BareChatClient,
    user_id: *const c_char,
    flow_id: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let uid = match UserId::parse(ffi_core::cstr_arg!(bc, user_id)) { Ok(u) => u, Err(_) => { set_err(bc, "invalid user_id"); return -1 } };
    let fid = ffi_core::cstr_arg!(bc, flow_id).to_owned();
    let client = match &bc.client { Some(c) => c.clone(), None => { set_err(bc, "not logged in"); return -1 } };
    let fid_for_request = fid.clone();
    let res = bc.rt.block_on(async move {
        let request = client.encryption().get_verification_request(&uid, fid_for_request.as_str()).await
            .ok_or_else(|| "verification request not found".to_string())?;
        request.accept().await.map_err(|e| e.to_string())?;
        Ok::<VerificationRequest, String>(request)
    });
    match res {
        Ok(request) => {
            let mut st = bc.verification.lock().unwrap();
            st.incoming.retain(|i| i.flow_id != fid);
            st.flow = Some(VerificationFlow::Request { request, we_started: false });
            0
        }
        Err(e) => { set_err(bc, e); -1 }
    }
}

/// Poll the currently active verification flow's status. See
/// verification_status_json for the JSON shape and auto-advance rules.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_verification_status(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let json = bc.rt.block_on(verification_status_json(&bc.verification));
    to_c_string(&json.to_string())
}

/// Confirm the emoji/decimal comparison matched — advances a SasVerification
/// past KeysExchanged toward Done.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_verification_confirm(handle: *mut BareChatClient) -> i32 {
    let bc = handle_mut!(handle, -1);
    let sas = match &bc.verification.lock().unwrap().flow {
        Some(VerificationFlow::Sas(sas)) => sas.clone(),
        _ => { set_err(bc, "no active SAS verification"); return -1 }
    };
    let res = bc.rt.block_on(async move { sas.confirm().await });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// The emoji/decimal comparison did NOT match — cancels with a specific
/// CancelCode::MismatchedSas rather than a generic cancel, so both sides see
/// "keys did not match" rather than "user cancelled" (REQ-CHAT-050).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_verification_mismatch(handle: *mut BareChatClient) -> i32 {
    let bc = handle_mut!(handle, -1);
    let sas = match &bc.verification.lock().unwrap().flow {
        Some(VerificationFlow::Sas(sas)) => sas.clone(),
        _ => { set_err(bc, "no active SAS verification"); return -1 }
    };
    let res = bc.rt.block_on(async move { sas.mismatch().await });
    bc.verification.lock().unwrap().flow = None;
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// Cancel whichever verification flow (request or SAS) is active, and clear
/// it so a new one can be started (REQ-CHAT-050).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_verification_cancel(handle: *mut BareChatClient) -> i32 {
    let bc = handle_mut!(handle, -1);
    let flow = bc.verification.lock().unwrap().flow.take();
    let res = bc.rt.block_on(async move {
        match flow {
            Some(VerificationFlow::Request { request, .. }) => request.cancel().await,
            Some(VerificationFlow::Sas(sas)) => sas.cancel().await,
            None => Ok(()),
        }
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}
