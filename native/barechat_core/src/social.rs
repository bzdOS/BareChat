// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// REQ-CHAT-060: a user's last-known presence (online/unavailable/offline),
/// read from the local store the background sync loop already populates —
/// matrix-sdk applies any `presence` section of a `/sync` response (sent by
/// the homeserver for users sharing a room with us, when their presence
/// changes) into the state store automatically as part of `Client::sync_once`,
/// so this is a local, no-network-round-trip lookup, not a fresh subscription.
/// Returns `{"presence":"online"|"unavailable"|"offline"|"","last_active_ago":
/// <millis, 0 if unknown>,"currently_active":bool}` — an empty `presence`
/// string means nothing has ever been observed for this user (never online
/// while we were syncing, or the server doesn't share it with us at all).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_presence(
    handle: *mut BareChatClient,
    user_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let uid_str = ffi_core::cstr_arg!(bc, user_id);
    let client = match client_or_int(bc) { Ok(c) => c, Err(_) => return to_c_string("{}") };
    let uid = match UserId::parse(uid_str) { Ok(u) => u, Err(_) => return to_c_string("{}") };
    let json = bc.rt.block_on(async {
        match client.state_store().get_presence_event(&uid).await {
            Ok(Some(raw)) => {
                match raw.deserialize_as::<serde_json::Value>() {
                    Ok(val) => {
                        let content = val.get("content").cloned().unwrap_or_default();
                        serde_json::json!({
                            "presence": content.get("presence").and_then(|p| p.as_str()).unwrap_or(""),
                            "last_active_ago": content.get("last_active_ago").and_then(|v| v.as_u64()).unwrap_or(0),
                            "currently_active": content.get("currently_active").and_then(|v| v.as_bool()).unwrap_or(false),
                        }).to_string()
                    }
                    Err(_) => "{}".to_owned(),
                }
            }
            _ => "{}".to_owned(),
        }
    });
    CString::new(json).unwrap_or_default().into_raw()
}

// ──────────────── report content ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_report_content(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
    reason: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let eid = match ruma::EventId::parse(ffi_core::cstr_arg!(bc, event_id)) { Ok(e) => e, Err(_) => return -1 };
    let reason_opt = if ffi_core::cstr_arg!(bc, reason).is_empty() { None } else { Some(ffi_core::cstr_arg!(bc, reason).to_owned()) };
    let res = bc.rt.block_on(async {
        room.report_content(eid, reason_opt).await
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

// ──────────────── knock (FC #152) ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_knock(
    handle: *mut BareChatClient,
    room_id_or_alias: *const c_char,
    reason: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let target = match ruma::OwnedRoomOrAliasId::try_from(ffi_core::cstr_arg!(bc, room_id_or_alias)) {
        Ok(t) => t,
        Err(_) => return -1,
    };
    let reason_opt = if ffi_core::cstr_arg!(bc, reason).is_empty() { None } else { Some(ffi_core::cstr_arg!(bc, reason).to_owned()) };
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let res = bc.rt.block_on(async {
        client.knock(target, reason_opt, vec![]).await
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

// ──────────────── ignore user ────────────────

/// Fresh-fetches the account's current `m.ignored_user_list` content from
/// the server (see [barechat_get_ignored_users]'s doc comment for why a
/// server fetch, not a local-store read, is required here). Shared by
/// [barechat_ignore_user]/[barechat_unignore_user], which each need to
/// read-modify-write this same content.
pub(crate) async fn fetch_ignored_user_list(
    client: &Client,
) -> ruma::events::ignored_user_list::IgnoredUserListEventContent {
    use ruma::events::ignored_user_list::IgnoredUserListEventContent;
    match client.account().fetch_account_data_static::<IgnoredUserListEventContent>().await {
        Ok(Some(raw)) => raw.deserialize().unwrap_or_default(),
        _ => IgnoredUserListEventContent::default(),
    }
}

/// REQ-MOD-002: adds [user_id] to the account's `m.ignored_user_list`.
/// Deliberately does NOT use matrix-sdk's own `Account::ignore_user`
/// convenience method — it reads the *local store's* cached copy of this
/// list (via `Account::account_data`, not a fresh fetch) before adding the
/// new entry and writing back, and matrix-sdk never updates that local
/// store itself when `set_account_data` succeeds (only the next `/sync`
/// echoing it back does). Calling ignore then unignore in quick succession
/// — a genuinely plausible real action, "wrong person, undo that" — hits
/// this directly: unignore's own read-modify-write, using that same stale
/// local copy, sees a list that (locally) never had the user in it at all,
/// so it silently no-ops instead of writing the removal to the server —
/// caught live via tool/e2e_server_check.dart (ignore immediately followed
/// by unignore left the user still ignored server-side). Using a fresh
/// server fetch for the read half of this read-modify-write, exactly like
/// [barechat_get_ignored_users] already does, fixes both directions.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_ignore_user(handle: *mut BareChatClient, user_id: *const c_char) -> i32 {
    use ruma::events::ignored_user_list::IgnoredUser;
    let bc = handle_mut!(handle, -1);
    let uid = match UserId::parse(ffi_core::cstr_arg!(bc, user_id)) { Ok(u) => u, Err(_) => return -1 };
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let res = bc.rt.block_on(async {
        let mut content = fetch_ignored_user_list(&client).await;
        content.ignored_users.insert(uid, IgnoredUser::new());
        let written: Vec<String> = content.ignored_users.keys().map(|u| u.to_string()).collect();
        let before = local_ignored_ids(&client).await;
        let r = client.account().set_account_data(content).await;
        if r.is_ok() { note_ignored_write(&bc.account, before, written); }
        r
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// REQ-MOD-002: removes [user_id] from the account's `m.ignored_user_list`
/// — see [barechat_ignore_user]'s doc comment for why this reimplements
/// matrix-sdk's `Account::unignore_user` with a fresh server-side read
/// instead of using it directly. Unlike ignore's insert, a remove that
/// finds nothing to remove is still followed through as a no-op write
/// (rather than skipped) deliberately: the fresh read already guarantees
/// correctness, so there's no remaining reason to special-case "already
/// not ignored" the way the buggy local-cache version needed to.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_unignore_user(handle: *mut BareChatClient, user_id: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    let uid = match UserId::parse(ffi_core::cstr_arg!(bc, user_id)) { Ok(u) => u, Err(_) => return -1 };
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let res = bc.rt.block_on(async {
        let mut content = fetch_ignored_user_list(&client).await;
        content.ignored_users.remove(&uid);
        let written: Vec<String> = content.ignored_users.keys().map(|u| u.to_string()).collect();
        let before = local_ignored_ids(&client).await;
        let r = client.account().set_account_data(content).await;
        if r.is_ok() { note_ignored_write(&bc.account, before, written); }
        r
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// REQ-MOD-002: the account's current `m.ignored_user_list` content (the
/// same account data [barechat_ignore_user]/[barechat_unignore_user] write),
/// as a JSON array of Matrix user id strings — e.g. `["@spammer:example.org"]`.
/// Lets the client-side timeline filter out an ignored user's messages
/// (matrix-sdk-ui's own Timeline widget does this natively, but this app's
/// timeline is built from the raw `/messages` REST response — see
/// [barechat_get_messages] — which has no such filtering), without needing
/// a separate FFI round trip per sender to ask "is this user ignored?".
/// Returns `[]` (not an error) when logged out or the account data doesn't
/// exist yet (nobody has ever been ignored) — both are "ignore nobody",
/// not a failure.
///
/// Reads the account data the sync already stored (see [ignored_user_ids]):
/// no request on room open. The stale-store problem [barechat_ignore_user]
/// describes (the store learns of a write only from the next /sync, caught live
/// in tool/e2e_server_check.dart) is covered by remembering the list this
/// process wrote until the store changes. Only a handle that never synced
/// asks the server.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_ignored_users(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return to_c_string("[]") };
    let ids: Vec<String> = bc.rt.block_on(ignored_user_ids(&bc.account, &client));
    to_c_string(&serde_json::to_string(&ids).unwrap_or_else(|_| "[]".to_owned()))
}

// START_LOCAL_IGNORED_IDS
/// purpose: The ignored user ids from the account data the sync stored locally.
/// input: the client.
/// output: `Some(ids)` (sorted) when the store holds an `m.ignored_user_list`,
///   `None` when it holds none or cannot be read.
/// sideEffects: none; no request.
pub(crate) async fn local_ignored_ids(client: &Client) -> Option<Vec<String>> {
    use ruma::events::ignored_user_list::IgnoredUserListEventContent;
    let raw = client.account().account_data::<IgnoredUserListEventContent>().await.ok()??;
    let content = raw.deserialize().ok()?;
    Some(content.ignored_users.keys().map(|u| u.to_string()).collect())
}
// END_LOCAL_IGNORED_IDS

// START_NOTE_IGNORED_WRITE
/// purpose: Remember the list this process just wrote, together with what the
///   local store held before the write. matrix-sdk does not update the store on
///   a write (only the next /sync echoes it), so until the store changes the
///   remembered list is the truth for [ignored_user_ids].
/// input: the account state, the local list before the write, the written list.
/// output: none.
/// sideEffects: replaces the account's remembered write.
pub(crate) fn note_ignored_write(account: &AccountState, before: Option<Vec<String>>, written: Vec<String>) {
    *account.ignored_list_write.lock().unwrap_or_else(|p| p.into_inner()) = Some((before, written));
}
// END_NOTE_IGNORED_WRITE

// START_IGNORED_USER_IDS
/// purpose: The ids of the account's ignored users. Reads the synced account
///   data from the local store (no request) when the store has the list, or
///   when a sync has run at all (an absent list then means nobody is ignored);
///   asks the server only before the first sync. A list this process wrote
///   itself and the store has not caught up with is returned from memory.
/// input: the account state, the client.
/// output: sorted user ids.
/// sideEffects: at most one request, only without any synced state.
pub(crate) async fn ignored_user_ids(account: &AccountState, client: &Client) -> Vec<String> {
    let local = local_ignored_ids(client).await;
    let remembered = account.ignored_list_write.lock().unwrap_or_else(|p| p.into_inner()).clone();
    if let Some((before, written)) = remembered {
        if before == local { return written; }
        *account.ignored_list_write.lock().unwrap_or_else(|p| p.into_inner()) = None;
    }
    if let Some(ids) = local { return ids; }
    let synced = matches!(
        client.state_store().get_kv_data(matrix_sdk_base::store::StateStoreDataKey::SyncToken).await,
        Ok(Some(_))
    );
    if synced { return Vec::new(); }
    fetch_ignored_user_list(client).await.ignored_users.keys().map(|u| u.to_string()).collect()
}
// END_IGNORED_USER_IDS

// START_CONSOLE_IGNORE_API
/// purpose: The ignored-user ids for a one-shot console process. A console command has no
///   synced store to lean on, so it reads the same `m.ignored_user_list` account data that
///   [ignored_user_ids] falls back to and that [console_set_ignored] writes — never treating
///   an empty local store as "nobody ignored".
/// input: the signed-in client.
/// output: the account's ignored user ids.
/// sideEffects: one account-data fetch.
pub async fn console_ignored_ids(client: &Client) -> Vec<String> {
    fetch_ignored_user_list(client).await.ignored_users.keys().map(|u| u.to_string()).collect()
}

/// purpose: Add or remove a user in the account's `m.ignored_user_list` from the console
///   client, through the same fresh server read and the same write [barechat_ignore_user]
///   and [barechat_unignore_user] use. One source, so a console ignore is seen by the
///   core's feed and preview filters on the next command.
/// input: the signed-in client, the user id, ignore=true to add or false to remove.
/// output: the resulting ignored user ids.
/// sideEffects: one account-data write.
pub async fn console_set_ignored(
    client: &Client,
    user_id: &str,
    ignore: bool,
) -> Result<Vec<String>, String> {
    use ruma::events::ignored_user_list::IgnoredUser;
    let uid = UserId::parse(user_id).map_err(|e| format!("bad user id {user_id}: {e}"))?;
    let mut content = fetch_ignored_user_list(client).await;
    if ignore { content.ignored_users.insert(uid, IgnoredUser::new()); }
    else { content.ignored_users.remove(&uid); }
    let written: Vec<String> = content.ignored_users.keys().map(|u| u.to_string()).collect();
    client.account().set_account_data(content).await
        .map_err(|e| format!("set_account_data failed: {e}"))?;
    Ok(written)
}
// END_CONSOLE_IGNORE_API

/// purpose: Non-blocking twin of `barechat_get_ignored_users`. Returns 0 at once
/// and runs the server fetch as a job under `op`, result via
/// `barechat_job_poll(handle, op)` (the same JSON array of ids). Returns -1 and
/// starts no job when logged out (the caller answers `[]`). Bounded by `JOB_NETWORK_TIMEOUT`. `op` must be unique per call.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_ignored_users_start(handle: *mut BareChatClient, op: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let Some(client) = bc.client.clone() else { return -1 };
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        match tokio::time::timeout(JOB_NETWORK_TIMEOUT, ignored_user_ids(&account, &client)).await {
            Ok(ids) => Ok(serde_json::to_string(&ids).unwrap_or_else(|_| "[]".to_owned())),
            Err(_) => Err("ignored users request timed out".to_owned()),
        }
    })
}
