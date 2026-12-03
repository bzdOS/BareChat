// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── delete device ────────────────

/// Delete a device with no auth data. Homeservers that enforce
/// User-Interactive Auth (UIA) for this operation (REQ-E2EE-009 — this used
/// to be hardcoded to `None` with no UIA handling at all, so it would simply
/// fail on any such homeserver) will reject this with a UIAA challenge;
/// mirrors [`barechat_bootstrap_cross_signing`]'s UIA_REQUIRED sentinel
/// convention exactly, so Dart can prompt for a password and retry via
/// [`barechat_delete_device_with_password`].
#[unsafe(no_mangle)]
pub extern "C" fn barechat_delete_device(
    handle: *mut BareChatClient,
    device_id: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let did = ruma::OwnedDeviceId::from(ffi_core::cstr_arg!(bc, device_id));
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let res = bc.rt.block_on(async {
        client.delete_devices(&[did], None).await
    });
    match res {
        Ok(_) => 0,
        Err(e) => {
            if e.as_uiaa_response().is_some() {
                set_err(bc, UIA_REQUIRED);
            } else {
                set_err(bc, e);
            }
            -1
        }
    }
}

/// Retry device deletion with a UIA password response — REQ-E2EE-009. Redoes
/// the whole delete_devices call (rather than reusing a UIAA session id
/// captured from an earlier failed Dart-side call) for the same reason
/// [`barechat_bootstrap_cross_signing_with_password`] does: UIA session
/// state is server-managed and short-lived.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_delete_device_with_password(
    handle: *mut BareChatClient,
    device_id: *const c_char,
    password: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let did = ruma::OwnedDeviceId::from(ffi_core::cstr_arg!(bc, device_id));
    let pw = ffi_core::cstr_arg!(bc, password).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let uid = match client.user_id() {
        Some(u) => u.to_string(),
        None => { set_err(bc, "not logged in"); return -1; }
    };
    let res = bc.rt.block_on(async {
        match client.delete_devices(&[did.clone()], None).await {
            Ok(_) => Ok(()),
            Err(e) => {
                let Some(info) = e.as_uiaa_response() else { return Err(e.to_string()) };
                let mut auth = uiaa::Password::new(
                    uiaa::UserIdentifier::Matrix(uiaa::MatrixUserIdentifier::new(uid)),
                    pw,
                );
                auth.session = info.session.clone();
                client
                    .delete_devices(&[did], Some(uiaa::AuthData::Password(auth)))
                    .await
                    .map(|_| ())
                    .map_err(|e| e.to_string())
            }
        }
    });
    match res { Ok(()) => 0, Err(e) => { set_err(bc, e); -1 } }
}

/// Rename a device server-side — REQ-E2EE-009. `_renameDevice` on
/// devices_page.dart used to only write a local SharedPreferences override,
/// invisible to every other client; `Client::rename_device` (matrix-sdk
/// 0.18.0 src/client/mod.rs) issues the real `PUT /_matrix/client/v3/
/// devices/{deviceId}` with `display_name` set — the account's genuine,
/// server-side device display name, same as Element and other real Matrix
/// clients set. Live-verified: this call itself returns success (a real
/// 200 from the homeserver, not a no-op). Note barechat_get_devices (this
/// same client's own device list, as read by devices_page.dart) is backed by
/// `client.encryption().get_user_devices()` — matrix-sdk's `/keys/query`-
/// backed E2EE device cache, not a direct `GET /devices` call — so it may
/// not reflect a rename made moments ago until that cache next refreshes;
/// this doesn't change what the server itself now has on record.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_rename_device(
    handle: *mut BareChatClient,
    device_id: *const c_char,
    display_name: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let did = ruma::OwnedDeviceId::from(ffi_core::cstr_arg!(bc, device_id));
    let name = ffi_core::cstr_arg!(bc, display_name).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let res = bc.rt.block_on(async {
        client.rename_device(&did, &name).await
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}
