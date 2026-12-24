// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── backup ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_backup_state(
    handle: *const BareChatClient,
) -> *mut c_char {
    let bc = handle_ref!(handle, err_json("null client handle"));
    let client = match &bc.client { Some(c) => c, None => return err_json("not logged in") };
    let version = bc.backup_algorithm.lock().unwrap_or_else(|p| p.into_inner()).clone();
    let result = bc.rt.block_on(async {
        let backups = client.encryption().backups();
        let state = backups.state();
        let enabled = backups.are_enabled().await;
        // Only ask the server when the backup is not active here: an active
        // backup trivially exists. A failed query is reported as null, never
        // as an error of the whole call.
        let exists = if enabled { Some(true) } else { backups.fetch_exists_on_server().await.ok() };
        backup_state_json(enabled, &format!("{:?}", state), exists, version.as_deref())
    });
    to_c_string(&result.to_string())
}

/// JSON of `barechat_backup_state`. `exists_on_server` is null when the server
/// could not be asked; an account whose backup exists on the server but is not
/// active on this device reports enabled=false, exists_on_server=true.
/// `version` is the key-backup algorithm version the last enable call chose:
/// `Some("v1")` for the current algorithm, `Some("v2")` for hybrid, `None`
/// when backup has never been enabled on this handle.
pub fn backup_state_json(
    enabled: bool,
    state: &str,
    exists_on_server: Option<bool>,
    version: Option<&str>,
) -> serde_json::Value {
    serde_json::json!({
        "enabled": enabled,
        "state": state,
        "exists_on_server": exists_on_server,
        "version": version,
    })
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_enable_backup(
    handle: *const BareChatClient,
    algorithm: *const c_char,
) -> i32 {
    let bc = handle_ref!(handle, -1);
    let algorithm = ffi_core::cstr_arg!(bc, algorithm).to_owned();
    let client = match &bc.client { Some(c) => c.clone(), None => { set_err(bc, "not logged in"); return -1 } };
    // Record the chosen algorithm so `barechat_backup_state` reports the
    // version ("v1" current / "v2" hybrid) the user actually enabled.
    *bc.backup_algorithm.lock().unwrap_or_else(|p| p.into_inner()) = Some(algorithm.clone());
    let res = bc.rt.block_on(async {
        client.encryption().recovery().enable_backup().await
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

// ──────────────── backup restore (REQ-MISC-013) ────────────────

/// Restore encrypted room history on a fresh device using a previously
/// generated recovery key: opens the 4S secret store with the key (which
/// fails cleanly on a wrong/malformed key, surfaced via the job's "error"
/// field), imports the cross-signing + backup decryption secrets, then — because
/// `make_client`/`barechat_init` build every Client with
/// `BackupDownloadStrategy::OneShot` — downloads every room key from the
/// server-side backup so previously-encrypted messages become decryptable.
/// Async-job pattern (like uploadMedia/getMessages/createRoom): returns
/// immediately, poll via barechat_job_poll(handle, "recover_backup").
#[unsafe(no_mangle)]
pub extern "C" fn barechat_recover_backup(
    handle: *mut BareChatClient,
    recovery_key: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let key = ffi_core::cstr_arg!(bc, recovery_key).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    spawn_async_job(bc, &op, async move {
        client.encryption().recovery().recover_and_fix_backup(&key).await
            .map_err(|e| e.to_string())?;
        // Never return the literal "{}" here: barechat_job_poll (below) also
        // returns "{}" as its *pending* sentinel while a job is still
        // running, and every Dart-side poll loop (_awaitJob, and the raw one
        // in tool/e2e_server_check.dart) treats "isEmpty" as "not done yet".
        // A job whose real success payload happens to be exactly "{}" is
        // therefore indistinguishable from "still running" and gets polled
        // forever (production `_awaitJob` has no iteration cap at all) —
        // this, not a Rust-side hang, is what looked like an indefinite
        // backup-restore hang: recover_and_fix_backup actually completes in
        // well under a second (confirmed via RUST_LOG tracing), the poll
        // loop just never noticed.
        Ok("{\"ok\":true}".to_string())
    })
}

// ──────────────── recovery key ────────────────
//
// The recovery key is handed out only by the call that creates the secret
// storage (`ensure_history_backup_for_client`, the lost-key reset and
// `new_recovery_key_for_client`); the app keeps no copy, so there is no call
// that returns the key of an existing storage.

/// Whether `key` opens the account's secret storage. Reads account data only:
/// nothing changes on the server or on this device.
///
/// JSON: {"state":"valid"|"wrong_key"|"no_storage"} or
/// {"state":"error","error":str}. The key is never echoed.
pub async fn check_recovery_key_for_client(client: &matrix_sdk::Client, key: &str) -> String {
    use matrix_sdk::encryption::secret_storage::SecretStorageError as E;
    match client.encryption().secret_storage().open_secret_store(key.trim()).await {
        Ok(_) => serde_json::json!({"state": "valid"}),
        Err(E::SecretStorageKey(_)) => serde_json::json!({"state": "wrong_key"}),
        Err(E::MissingKeyInfo { .. }) => serde_json::json!({"state": "no_storage"}),
        Err(e) => serde_json::json!({"state": "error", "error": e.to_string()}),
    }
    .to_string()
}

/// Gives the account a NEW recovery key on the user's request; the old one
/// stops working. The key backup and the messages in it stay: only the secret
/// storage gets a new key and receives this device's secrets again. A device
/// that does not hold all of them must not do this (the new storage would lack
/// them): it gets {"state":"needs_recovery_key"} and nothing is changed.
///
/// JSON: {"state":"created","recovery_key":str}, {"state":"needs_recovery_key"}
/// or {"state":"error","error_kind":"create_new_key","error":str}.
pub async fn new_recovery_key_for_client(client: &matrix_sdk::Client) -> String {
    use matrix_sdk::encryption::recovery::RecoveryState as S;
    let failed = |e: String| reset_backup_json(Err(("create_new_key", e)));
    client.encryption().wait_for_e2ee_initialization_tasks().await;
    let recovery = client.encryption().recovery();
    let res = match recovery.state() {
        // No secret storage yet, so there is nothing to overwrite; `enable`
        // itself refuses when a backup on the server is not this device's.
        S::Disabled => recovery.enable().await,
        S::Unknown => return serde_json::json!({"state": "needs_recovery_key"}).to_string(),
        S::Enabled | S::Incomplete => match holds_all_secrets(client).await {
            Ok(true) => recovery.reset_key().await,
            Ok(false) => return serde_json::json!({"state": "needs_recovery_key"}).to_string(),
            Err(e) => return failed(e),
        },
    };
    match res {
        Ok(key) => reset_backup_json(Ok(key)),
        Err(e) => failed(e.to_string()),
    }
}

/// Whether this device can fill a new secret storage with everything the old
/// one is for: the backup key, and the cross-signing keys when the account has
/// a cross-signing identity. An account without one (the app sets it up only
/// on request) has no such keys to lose, although the SDK calls its recovery
/// `Incomplete`.
async fn holds_all_secrets(client: &matrix_sdk::Client) -> Result<bool, String> {
    if !client.encryption().backups().are_enabled().await {
        return Ok(false);
    }
    let complete = client.encryption().cross_signing_status().await
        .is_some_and(|s| s.is_complete());
    if complete {
        return Ok(true);
    }
    let own = client.user_id().ok_or("not logged in")?;
    let identity = client.encryption().request_user_identity(own).await
        .map_err(|e| e.to_string())?;
    Ok(identity.is_none())
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_check_recovery_key(
    handle: *mut BareChatClient,
    recovery_key: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let key = ffi_core::cstr_arg!(bc, recovery_key).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return err_json("not logged in") };
    let json = bc.rt.block_on(check_recovery_key_for_client(&client, &key));
    CString::new(json).unwrap_or_default().into_raw()
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_new_recovery_key(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return err_json("not logged in") };
    let json = bc.rt.block_on(new_recovery_key_for_client(&client));
    CString::new(json).unwrap_or_default().into_raw()
}

// ──────────────── history backup on a new device (#1846) ────────────────
//
// Root cause: nothing on a device ever creates secret storage or a server-side
// key backup version, so no device uploads its room keys (the client logs
// "Trying to backup room keys but no backup key was found") and a device
// signed in later has no source for earlier history: it shows "waiting for
// the key". Path chosen: server-side backup with a user-held recovery key
// (Matrix secret storage), restored on the new device by
// `barechat_recover_backup`. Forwarding keys from another device is not used:
// it needs the new device to be cross-signing verified first.

/// What `barechat_ensure_history_backup` does for a recovery state.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EnsureBackupAction {
    /// No secret storage on the account: create it and the backup version.
    Create,
    /// Secret storage and all secrets are present: nothing to do.
    Keep,
    /// Secret storage exists but this device lacks the secrets: the user must
    /// enter the recovery key (`barechat_recover_backup`); never create a
    /// second storage over the existing one.
    NeedsRecoveryKey,
    /// The SDK has not yet read the account state: do nothing yet.
    NotReady,
}

pub fn ensure_backup_action(state: matrix_sdk::encryption::recovery::RecoveryState) -> EnsureBackupAction {
    use matrix_sdk::encryption::recovery::RecoveryState as S;
    match state {
        S::Disabled => EnsureBackupAction::Create,
        S::Enabled => EnsureBackupAction::Keep,
        S::Incomplete => EnsureBackupAction::NeedsRecoveryKey,
        S::Unknown => EnsureBackupAction::NotReady,
    }
}

/// Like [`ensure_backup_action`], but aware of a key-backup version that exists
/// on the server without secret storage (e.g. one an earlier device created on
/// its own). On a device that does not hold that backup's key the SDK reports
/// `Disabled` yet refuses to create a second backup (`BackupExistsOnServer`),
/// which used to surface as state "error". Nothing may be created over the
/// existing backup, and the user's next step is the recovery-key screen, so it
/// maps to `NeedsRecoveryKey`.
pub fn ensure_backup_action_for(
    state: matrix_sdk::encryption::recovery::RecoveryState,
    backup_active_here: bool,
    backup_on_server: bool,
) -> EnsureBackupAction {
    let action = ensure_backup_action(state);
    if action == EnsureBackupAction::Create && !backup_active_here && backup_on_server {
        EnsureBackupAction::NeedsRecoveryKey
    } else {
        action
    }
}

/// Whole ensure step on a logged-in client, shared by the FFI entry point and
/// the console: returns the JSON of [`ensure_backup_json`].
pub async fn ensure_history_backup_for_client(client: &matrix_sdk::Client) -> String {
    client.encryption().wait_for_e2ee_initialization_tasks().await;
    let mut action = ensure_backup_action(client.encryption().recovery().state());
    if action == EnsureBackupAction::Create {
        let backups = client.encryption().backups();
        let active = backups.are_enabled().await;
        let on_server = if active { Ok(false) } else { backups.fetch_exists_on_server().await };
        match on_server {
            Ok(on_server) => {
                action = ensure_backup_action_for(
                    matrix_sdk::encryption::recovery::RecoveryState::Disabled, active, on_server)
            }
            Err(e) => return ensure_backup_json(action, Some(Err(e.to_string()))),
        }
    }
    let created = if action == EnsureBackupAction::Create {
        Some(client.encryption().recovery().enable().await.map_err(|e| e.to_string()))
    } else {
        None
    };
    ensure_backup_json(action, created)
}

/// Resets the key backup for an account whose recovery key is lost. The old
/// server backup version is deleted (history that only that backup held is
/// gone: the same trade-off as "reset key backup" in other Matrix clients),
/// then a fresh backup version and secret storage are created and the NEW
/// recovery key is returned once.
///
/// Sequence: `backups().disable_and_delete()` (asks the server for the current
/// version, deletes it, drops local backup keys; it does not need the backup to
/// be active on this device) followed by `recovery().enable()` (creates a new
/// backup version, a new secret storage key and uploads the local secrets).
/// Works from `needs_recovery_key` (backup on the server, no key here) and
/// from an `Incomplete` storage; on a healthy account it replaces the key too,
/// so callers must only offer it after the user chose to give up the old key.
///
/// JSON: {"state":"created","recovery_key":str} or
/// {"state":"error","error_kind":"delete_old_backup"|"create_new_backup","error":str}.
pub async fn reset_history_backup_for_client(client: &matrix_sdk::Client) -> String {
    client.encryption().wait_for_e2ee_initialization_tasks().await;
    let backups = client.encryption().backups();
    let res = match backups.disable_and_delete().await {
        Ok(()) => client.encryption().recovery().enable().await
            .map_err(|e| ("create_new_backup", e.to_string())),
        Err(e) => Err(("delete_old_backup", e.to_string())),
    };
    reset_backup_json(res)
}

/// JSON of [`reset_history_backup_for_client`]; the key is only in the success
/// case and is never logged.
pub fn reset_backup_json(res: Result<String, (&'static str, String)>) -> String {
    match res {
        Ok(key) => serde_json::json!({"state": "created", "recovery_key": key}),
        Err((kind, e)) => serde_json::json!({"state": "error", "error_kind": kind, "error": e}),
    }
    .to_string()
}

/// JSON for the Dart side: {"state": "created"|"enabled"|"needs_recovery_key"|
/// "unknown"|"error", "recovery_key"?: str, "error"?: str}. The recovery key is
/// present only in the call that created the storage and is never logged.
pub fn ensure_backup_json(action: EnsureBackupAction, created: Option<Result<String, String>>) -> String {
    let v = match (action, created) {
        (EnsureBackupAction::Create, Some(Ok(key))) => serde_json::json!({"state": "created", "recovery_key": key}),
        (EnsureBackupAction::Create, Some(Err(e))) => serde_json::json!({"state": "error", "error": e}),
        (EnsureBackupAction::Create, None) => serde_json::json!({"state": "error", "error": "recovery not attempted"}),
        (EnsureBackupAction::Keep, _) => serde_json::json!({"state": "enabled"}),
        (EnsureBackupAction::NeedsRecoveryKey, _) => serde_json::json!({"state": "needs_recovery_key"}),
        (EnsureBackupAction::NotReady, _) => serde_json::json!({"state": "unknown"}),
    };
    v.to_string()
}

/// Creates secret storage plus the key backup version when the account has
/// none, and returns the recovery key once. Idempotent: a second call sees
/// `Enabled` and returns {"state":"enabled"} without a key.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_ensure_history_backup(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return err_json("not logged in") };
    let json = bc.rt.block_on(ensure_history_backup_for_client(&client));
    CString::new(json).unwrap_or_default().into_raw()
}

/// Resets the key backup after the recovery key was lost: see
/// [`reset_history_backup_for_client`]. Returns its JSON; the new recovery key
/// is in it once.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_reset_history_backup(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return err_json("not logged in") };
    let json = bc.rt.block_on(reset_history_backup_for_client(&client));
    CString::new(json).unwrap_or_default().into_raw()
}

#[cfg(test)]
mod ensure_history_backup_tests {
    use super::*;
    use matrix_sdk::encryption::recovery::RecoveryState as S;

    #[test]
    fn disabled_account_creates_storage_and_returns_key_once() {
        assert_eq!(ensure_backup_action(S::Disabled), EnsureBackupAction::Create);
        let j: serde_json::Value = serde_json::from_str(
            &ensure_backup_json(EnsureBackupAction::Create, Some(Ok("KEY".into())))).unwrap();
        assert_eq!(j["state"], "created");
        assert_eq!(j["recovery_key"], "KEY");
    }

    #[test]
    fn existing_storage_is_never_overwritten() {
        assert_eq!(ensure_backup_action(S::Enabled), EnsureBackupAction::Keep);
        assert_eq!(ensure_backup_action(S::Incomplete), EnsureBackupAction::NeedsRecoveryKey);
        assert_eq!(ensure_backup_action(S::Unknown), EnsureBackupAction::NotReady);
        for a in [EnsureBackupAction::Keep, EnsureBackupAction::NeedsRecoveryKey, EnsureBackupAction::NotReady] {
            let j: serde_json::Value = serde_json::from_str(&ensure_backup_json(a, None)).unwrap();
            assert!(j.get("recovery_key").is_none(), "{a:?} must not carry a key");
        }
    }

    #[test]
    fn backup_on_server_without_secret_storage_needs_the_key_not_an_error() {
        // Fresh device, account has a backup version but no secret storage: the SDK
        // says Disabled, and enable() would fail with BackupExistsOnServer.
        assert_eq!(ensure_backup_action_for(S::Disabled, false, true), EnsureBackupAction::NeedsRecoveryKey);
        let j: serde_json::Value = serde_json::from_str(
            &ensure_backup_json(ensure_backup_action_for(S::Disabled, false, true), None)).unwrap();
        assert_eq!(j["state"], "needs_recovery_key");
        assert!(j.get("error").is_none());
        // Nothing on the server: still creates. Backup already active on this device: still creates storage.
        assert_eq!(ensure_backup_action_for(S::Disabled, false, false), EnsureBackupAction::Create);
        assert_eq!(ensure_backup_action_for(S::Disabled, true, true), EnsureBackupAction::Create);
        // Other states are untouched by the backup flags.
        assert_eq!(ensure_backup_action_for(S::Enabled, false, true), EnsureBackupAction::Keep);
        assert_eq!(ensure_backup_action_for(S::Incomplete, false, true), EnsureBackupAction::NeedsRecoveryKey);
        assert_eq!(ensure_backup_action_for(S::Unknown, false, true), EnsureBackupAction::NotReady);
    }

    #[test]
    fn failed_creation_is_an_error_not_a_silent_enabled() {
        let j: serde_json::Value = serde_json::from_str(
            &ensure_backup_json(EnsureBackupAction::Create, Some(Err("boom".into())))).unwrap();
        assert_eq!(j["state"], "error");
        assert!(j.get("recovery_key").is_none());
    }

    #[test]
    fn backup_state_json_carries_server_existence_and_keeps_old_fields() {
        let j = backup_state_json(false, "Unknown", Some(true), None);
        assert_eq!(j["enabled"], false);
        assert_eq!(j["state"], "Unknown");
        assert_eq!(j["exists_on_server"], true);
        assert!(j["version"].is_null());
        assert_eq!(backup_state_json(false, "Unknown", Some(false), None)["exists_on_server"], false);
        // A failed server query is null, and the key is still present.
        let n = backup_state_json(false, "Unknown", None, None);
        assert!(n.get("exists_on_server").is_some() && n["exists_on_server"].is_null());
        // The version the last enable chose is reported, None when never enabled.
        assert_eq!(
            backup_state_json(true, "Enabled", Some(true), Some("v1"))["version"].as_str(),
            Some("v1")
        );
        assert_eq!(
            backup_state_json(true, "Enabled", Some(true), Some("v2"))["version"].as_str(),
            Some("v2")
        );
    }
}

#[cfg(test)]
mod reset_history_backup_tests {
    use super::*;
    use std::sync::{Arc, Mutex};
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    /// Homeserver state of the "backup exists, nobody holds its key" account:
    /// one backup version "1" that disappears after its DELETE, a new one
    /// ("2") that appears after the POST. Every request line is recorded.
    struct Hs {
        seen: Mutex<Vec<String>>,
        version: Mutex<Option<String>>,
        fail_delete: bool,
    }

    fn respond(status: &str, body: &str) -> String {
        format!(
            "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: keep-alive\r\n\r\n{body}",
            body.len()
        )
    }

    async fn serve(listener: tokio::net::TcpListener, hs: Arc<Hs>) {
        loop {
            let (socket, _) = match listener.accept().await { Ok(x) => x, Err(_) => return };
            tokio::spawn(conn(socket, hs.clone()));
        }
    }

    async fn conn(mut socket: tokio::net::TcpStream, hs: Arc<Hs>) {
        let mut buf = vec![0u8; 16384];
        let mut pending: Vec<u8> = Vec::new();
        loop {
            let header_end = loop {
                if let Some(i) = pending.windows(4).position(|w| w == b"\r\n\r\n") { break i + 4; }
                match socket.read(&mut buf).await {
                    Ok(0) | Err(_) => return,
                    Ok(n) => pending.extend_from_slice(&buf[..n]),
                }
            };
            let head = String::from_utf8_lossy(&pending[..header_end]).to_string();
            let len: usize = head.lines()
                .find_map(|l| l.to_lowercase().strip_prefix("content-length:").map(|v| v.trim().to_owned()))
                .and_then(|v| v.parse().ok()).unwrap_or(0);
            while pending.len() < header_end + len {
                match socket.read(&mut buf).await {
                    Ok(0) | Err(_) => return,
                    Ok(n) => pending.extend_from_slice(&buf[..n]),
                }
            }
            pending.drain(..header_end + len);
            let mut it = head.lines().next().unwrap_or("").split_whitespace();
            let method = it.next().unwrap_or("").to_string();
            let path = it.next().unwrap_or("").to_string();
            let key = format!("{method} {}", path.split('?').next().unwrap_or(""));
            hs.seen.lock().unwrap().push(key.clone());
            let out = if path.contains("/keys/upload") {
                respond("200 OK", "{\"one_time_key_counts\":{\"signed_curve25519\":50}}")
            } else if path.contains("/keys/query") {
                respond("200 OK", "{\"device_keys\":{},\"failures\":{}}")
            } else if path.contains("/sync") {
                respond("200 OK", "{\"next_batch\":\"s1\",\"rooms\":{\"join\":{}}}")
            } else if path.contains("/room_keys/version") {
                let mut v = hs.version.lock().unwrap();
                match method.as_str() {
                    "GET" => match v.clone() {
                        Some(ver) => respond("200 OK", &serde_json::json!({
                            "algorithm": "m.megolm_backup.v1.curve25519-aes-sha2",
                            "auth_data": {"public_key": "AAAA", "signatures": {}},
                            "count": 0, "etag": "0", "version": ver}).to_string()),
                        None => respond("404 Not Found", "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"No backup\"}"),
                    },
                    "DELETE" if hs.fail_delete => respond("403 Forbidden",
                        "{\"errcode\":\"M_FORBIDDEN\",\"error\":\"no\"}"),
                    "DELETE" => { *v = None; respond("200 OK", "{}") }
                    "POST" => { *v = Some("2".into()); respond("200 OK", "{\"version\":\"2\"}") }
                    _ => respond("200 OK", "{}"),
                }
            } else if method == "GET" && path.contains("/account_data/") {
                respond("404 Not Found", "{\"errcode\":\"M_NOT_FOUND\",\"error\":\"none\"}")
            } else if path.contains("/account_data/") || path.contains("/keys/signatures/upload") {
                respond("200 OK", "{}")
            } else {
                respond("200 OK", "{\"versions\":[\"v1.1\"],\"unstable_features\":{}}")
            };
            if socket.write_all(out.as_bytes()).await.is_err() { return; }
            let _ = socket.flush().await;
        }
    }

    async fn fixture(label: &str, fail_delete: bool) -> (matrix_sdk::Client, Arc<Hs>, std::path::PathBuf, tokio::task::JoinHandle<()>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.expect("bind mock homeserver");
        let url = format!("http://{}", listener.local_addr().unwrap());
        let hs = Arc::new(Hs { seen: Mutex::new(vec![]), version: Mutex::new(Some("1".into())), fail_delete });
        let server = tokio::spawn(serve(listener, hs.clone()));
        let dir = std::env::temp_dir().join(format!("bc_reset_backup_{label}"));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let client = matrix_sdk::Client::builder()
            .homeserver_url(&url)
            .sqlite_store(&dir, None)
            .build().await.expect("client builds offline");
        client.restore_session(MatrixSession {
            meta: matrix_sdk::SessionMeta {
                user_id: UserId::parse(format!("@reset_{label}:localhost")).unwrap(),
                device_id: format!("RESETDEV_{label}").into(),
            },
            tokens: matrix_sdk::SessionTokens { access_token: "tok".into(), refresh_token: None },
        }).await.expect("restore session");
        let _ = tokio::time::timeout(Duration::from_secs(30),
            client.sync_once(SyncSettings::default().timeout(Duration::from_secs(1)))).await;
        (client, hs, dir, server)
    }

    #[tokio::test]
    async fn reset_history_backup_deletes_old_version_and_creates_a_new_one() {
        let (client, hs, dir, server) = fixture("ok", false).await;
        let json = tokio::time::timeout(Duration::from_secs(60), reset_history_backup_for_client(&client))
            .await.expect("reset must finish within 60s offline");
        server.abort();
        let seen = hs.seen.lock().unwrap().clone();
        let j: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(j["state"], "created", "json {json:?}; requests {seen:?}");
        assert!(j["recovery_key"].as_str().map(|k| !k.is_empty()).unwrap_or(false), "no recovery key");
        let del = seen.iter().position(|r| r == "DELETE /_matrix/client/v3/room_keys/version/1");
        let post = seen.iter().position(|r| r == "POST /_matrix/client/v3/room_keys/version");
        assert!(del.is_some(), "old version never deleted: {seen:?}");
        assert!(post.is_some(), "no new backup version created: {seen:?}");
        assert!(del < post, "the old version must be deleted before the new one is created: {seen:?}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn reset_history_backup_reports_a_failed_delete_and_creates_nothing() {
        let (client, hs, dir, server) = fixture("faildel", true).await;
        let json = tokio::time::timeout(Duration::from_secs(60), reset_history_backup_for_client(&client))
            .await.expect("reset must finish within 60s offline");
        server.abort();
        let seen = hs.seen.lock().unwrap().clone();
        let j: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(j["state"], "error", "json {json:?}");
        assert_eq!(j["error_kind"], "delete_old_backup");
        assert!(j.get("recovery_key").is_none());
        assert!(!seen.iter().any(|r| r.starts_with("POST") && r.contains("room_keys/version")),
            "a new backup must not be created after a failed delete: {seen:?}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[tokio::test]
    async fn ensure_history_backup_stays_non_destructive_on_the_same_account() {
        // Guard for the other direction: the normal ensure step reports the
        // state and must never delete the existing backup.
        let (client, hs, dir, server) = fixture("ensure", false).await;
        let json = tokio::time::timeout(Duration::from_secs(60), ensure_history_backup_for_client(&client))
            .await.expect("ensure must finish within 60s offline");
        server.abort();
        let seen = hs.seen.lock().unwrap().clone();
        let j: serde_json::Value = serde_json::from_str(&json).unwrap();
        assert_eq!(j["state"], "needs_recovery_key", "json {json:?}; requests {seen:?}");
        assert!(!seen.iter().any(|r| r.starts_with("DELETE")), "ensure must not delete: {seen:?}");
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn reset_json_shapes() {
        let ok: serde_json::Value = serde_json::from_str(&reset_backup_json(Ok("K".into()))).unwrap();
        assert_eq!(ok["state"], "created");
        assert_eq!(ok["recovery_key"], "K");
        let e: serde_json::Value = serde_json::from_str(&reset_backup_json(Err(("create_new_backup", "x".into())))).unwrap();
        assert_eq!(e["state"], "error");
        assert_eq!(e["error_kind"], "create_new_backup");
        assert!(e.get("recovery_key").is_none());
    }
}
