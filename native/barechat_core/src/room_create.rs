// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── create room ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_create_room(
    handle: *mut BareChatClient,
    name: *const c_char,
    topic: *const c_char,
    is_dm: i32,
    invitees_json: *const c_char,
    encrypt: i32,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();

    let name_str = if name.is_null() { None } else { Some(ffi_core::cstr_arg!(bc, name).to_owned()) };
    let topic_str = if topic.is_null() { None } else { Some(ffi_core::cstr_arg!(bc, topic).to_owned()) };

    let mut invitees: Vec<OwnedUserId> = Vec::new();
    if !invitees_json.is_null() {
        let json = ffi_core::cstr_arg!(bc, invitees_json);
        if let Ok(parsed) = serde_json::from_str::<Vec<String>>(json) {
            for uid_str in parsed {
                if let Ok(uid) = UserId::parse(&uid_str) { invitees.push(uid); }
            }
        }
    }
    let encrypt = encrypt != 0;

    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    let account = bc.account.clone();
    spawn_async_job(bc, &op, async move {
        create_room_impl(&account, &client, name_str, topic_str, is_dm != 0, invitees, encrypt, CREATE_ROOM_TIMEOUT)
            .await
            .map(|room_id| serde_json::json!({"room_id": room_id}).to_string())
    })
}

/// createRoom is the one request that is not retried and whose reply can be
/// lost while the server still acts on it, so it gets a longer budget than
/// the SDK's 30 s default (a loaded homeserver routinely exceeds that).
pub(crate) const CREATE_ROOM_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(120);

/// Builds the single createRoom request: name, topic and (when wanted) the
/// m.room.encryption state all travel as part of the creation, so the server
/// applies them atomically and there is no second step to lose.
pub(crate) fn build_create_room_request(
    name: Option<String>,
    topic: Option<String>,
    is_dm: bool,
    invitees: Vec<OwnedUserId>,
    encrypt: bool,
) -> Result<create_room::v3::Request, String> {
    let mut req = create_room::v3::Request::new();
    req.name = name;
    req.topic = topic;
    req.is_direct = is_dm;
    req.invite = invitees;
    if is_dm {
        req.preset = Some(ruma::api::client::room::create_room::v3::RoomPreset::TrustedPrivateChat);
    }
    if encrypt {
        let content = ruma::events::room::encryption::RoomEncryptionEventContent::with_recommended_defaults();
        let ev = ruma::events::InitialStateEvent::new(ruma::events::EmptyStateKey, content);
        req.initial_state = vec![ruma::serde::Raw::new(&ev).map_err(|e| e.to_string())?.cast_unchecked()];
    }
    Ok(req)
}

pub(crate) async fn create_room_impl(
    state: &AccountState,
    client: &Client,
    name: Option<String>,
    topic: Option<String>,
    is_dm: bool,
    invitees: Vec<OwnedUserId>,
    encrypt: bool,
    timeout: std::time::Duration,
) -> Result<String, String> {
    let before: std::collections::HashSet<matrix_sdk::ruma::OwnedRoomId> =
        client.rooms().iter().map(|r| r.room_id().to_owned()).collect();
    let req = build_create_room_request(name.clone(), topic, is_dm, invitees.clone(), encrypt)?;
    let sent = client
        .send(req)
        .with_request_config(matrix_sdk::config::RequestConfig::new().timeout(timeout))
        .await;
    match sent {
        Ok(response) => {
            if is_dm && !invitees.is_empty() {
                if let Err(e) = client.account().mark_as_dm(&response.room_id, invitees.as_slice()).await {
                    tracing::error!("Failed to mark room as DM: {e}");
                }
            }
            note_room_entered(state, response.room_id.as_str());
            state.chat_list_note_created(crate::chat_list::RowInput {
                id: response.room_id.to_string(),
                name,
                is_direct_chat: is_dm,
                is_encrypted: encrypt.then_some(true),
                ..Default::default()
            });
            Ok(response.room_id.to_string())
        }
        Err(e) => {
            // The reply may have been lost while the server created the room.
            // Never re-send createRoom (not idempotent): look at what sync
            // reports instead, and only accept a brand-new joined room that
            // carries the requested name (and encryption, when requested).
            if let Some(want) = name.as_deref() {
                // The app's own sync loop delivers the room; never start a
                // second concurrent sync here (races the since-token and the
                // to-device/E2EE events). Poll what it has delivered.
                let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(30);
                loop {
                    for r in client.joined_rooms() {
                        if before.contains(r.room_id()) || r.name().as_deref() != Some(want) { continue; }
                        if encrypt && !matches!(r.encryption_state(), matrix_sdk::EncryptionState::Encrypted) {
                            return Err(format!(
                                "the room \"{want}\" was created but is not encrypted; leave it and create it again ({e})"
                            ));
                        }
                        note_room_entered(state, r.room_id().as_str());
                        return Ok(r.room_id().to_string());
                    }
                    if tokio::time::Instant::now() >= deadline { break; }
                    tokio::time::sleep(std::time::Duration::from_millis(500)).await;
                }
            }
            Err(e.to_string())
        }
    }
}

// ──────────────── join room ────────────────

/// purpose: Join `target` (a room id or alias) through the homeserver, naming
///   `via` as the servers the homeserver should try (`POST /join/{target}`
///   with one `server_name` query parameter per entry, Matrix spec "Joining
///   rooms"). A room id the user's homeserver does not already know can only
///   be joined over federation when it is told which servers to ask; without
///   `via` that join fails with M_NOT_FOUND ("no known servers"). Entries that
///   are not valid server names are dropped.
pub(crate) async fn join_with_via(state: &AccountState, client: &Client, target: &str, via: &[String]) -> Result<matrix_sdk::Room, String> {
    let alias = RoomOrAliasId::parse(target).map_err(|_| "invalid room id or alias".to_string())?;
    let servers: Vec<ruma::OwnedServerName> = via.iter()
        .filter_map(|v| ruma::ServerName::parse(v.as_str()).ok())
        .collect();
    client.join_room_by_id_or_alias(&alias, &servers).await
        .inspect(|room| {
            note_room_entered(state, room.room_id().as_str());
            state.chat_list_mark_joined(room.room_id().as_str());
        })
        .map_err(|e| e.to_string())
}

/// Join without server hints; see [`barechat_join_room_via`].
#[unsafe(no_mangle)]
pub extern "C" fn barechat_join_room(
    handle: *mut BareChatClient,
    room_id_or_alias: *const c_char,
) -> i32 {
    join_room_ffi(handle, room_id_or_alias, Vec::new())
}

/// purpose: Join a room, passing `via_json` (a JSON array of server names, e.g.
///   the `via` of the parent's `m.space.child` event, `[]` for none) as the
///   `server_name` hints of the join request. Returns 0 on success, -1 with the
///   error in `barechat_last_error`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_join_room_via(
    handle: *mut BareChatClient,
    room_id_or_alias: *const c_char,
    via_json: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let via_str = ffi_core::cstr_arg!(bc, via_json).to_owned();
    let via: Vec<String> = if via_str.is_empty() { Vec::new() } else {
        match serde_json::from_str(&via_str) {
            Ok(v) => v,
            Err(_) => { set_err(bc, "via must be a JSON array of server names".to_string()); return -1; }
        }
    };
    join_room_ffi(handle, room_id_or_alias, via)
}

pub(crate) fn join_room_ffi(handle: *mut BareChatClient, room_id_or_alias: *const c_char, via: Vec<String>) -> i32 {
    let bc = handle_mut!(handle, -1);
    let alias_str = ffi_core::cstr_arg!(bc, room_id_or_alias).to_owned();

    let client = match &bc.client {
        Some(c) => c,
        None => return -1,
    };

    tracing::info!("join_room start: {} via {:?}", alias_str, via);
    let result = bc.rt.block_on(join_with_via(&bc.account, client, &alias_str, &via));

    match result {
        Ok(_) => { tracing::info!("join_room outcome: ok {}", alias_str); 0 }
        Err(e) => {
            tracing::info!("join_room outcome: error {}: {}", alias_str, e);
            set_err(bc, e);
            -1
        }
    }
}

// ──────────────── spaces ────────────────
// A Matrix "space" is a plain room whose creation_content.type is "m.space";
// hierarchy is expressed via reciprocal m.space.child (on the space, keyed by
// the child room id) / m.space.parent (on the child, keyed by the space id)
// state events — see https://spec.matrix.org/v1.11/client-server-api/#spaces.

/// The server names to advertise in a `via` list — best-effort: our own
/// homeserver, which can always be used to try to reach a room/space we are
/// a member of.
pub(crate) fn own_via(client: &Client) -> Vec<String> {
    client.user_id().map(|u| vec![u.server_name().to_string()]).unwrap_or_default()
}

/// Create a new space (a room with `creation_content.type == "m.space"`).
/// Async job, polled via barechat_job_poll("create_space") — same pattern as
/// barechat_create_room. Returns `{"room_id": "..."}`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_create_space(
    handle: *mut BareChatClient,
    name: *const c_char,
    topic: *const c_char,
    invitees_json: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();

    let name_str = if name.is_null() { None } else { Some(ffi_core::cstr_arg!(bc, name).to_owned()) };
    let topic_str = if topic.is_null() { None } else { Some(ffi_core::cstr_arg!(bc, topic).to_owned()) };

    let mut invitees: Vec<OwnedUserId> = Vec::new();
    if !invitees_json.is_null() {
        let json = ffi_core::cstr_arg!(bc, invitees_json);
        if let Ok(parsed) = serde_json::from_str::<Vec<String>>(json) {
            for uid_str in parsed {
                if let Ok(uid) = UserId::parse(&uid_str) { invitees.push(uid); }
            }
        }
    }

    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    let account = bc.account.clone();
    let space_name = name_str.clone();
    spawn_async_job(bc, &op, async move {
        let mut creation_content = create_room::v3::CreationContent::new();
        creation_content.room_type = Some(RoomType::Space);
        let raw_creation_content = ruma::serde::Raw::new(&creation_content).map_err(|e| e.to_string())?;

        let mut req = create_room::v3::Request::new();
        req.name = name_str;
        req.topic = topic_str;
        req.invite = invitees;
        req.creation_content = Some(raw_creation_content);
        req.preset = Some(create_room::v3::RoomPreset::PrivateChat);
        let response = client.create_room(req).await.map_err(|e| e.to_string())?;
        // REQ-ROOM-044: presence-based marker (see `room_has_type_marker`'s
        // doc comment) — `creation_content.room_type = Space` above is kept
        // too, for interop with a genuinely spec-compliant homeserver/client
        // that only recognizes the spec field, but can't be relied on
        // against this app's real target homeserver, which drops it. No
        // `enable_encryption()` step exists in this function to order
        // against (spaces aren't encrypted by this app), and state events
        // are never megolm-encrypted regardless of a room's encryption
        // state (only message-like timeline events are), so — unlike
        // `ensure_story_room_impl` below — there is no meaningful
        // before/after-encryption ordering question here.
        response.send_state_event_raw(SPACE_ROOM_MARKER_TYPE, "", serde_json::json!({"marked": true})).await
            .map_err(|e| e.to_string())?;
        note_room_entered(&account, response.room_id().as_str());
        account.chat_list_note_created(crate::chat_list::RowInput {
            id: response.room_id().to_string(),
            name: space_name,
            is_space: true,
            ..Default::default()
        });
        Ok(serde_json::json!({"room_id": response.room_id().to_string()}).to_string())
    })
}

/// Add (or update) a room as a child of a space: writes `m.space.child` on
/// the space room, and best-effort `m.space.parent` on the child room
/// (REQ-ROOM-002/004/013 — child add, suggested flag, ordering all go
/// through this single upsert since a state event overwrite is how Matrix
/// updates any of those fields). `suggested`/`order` mirror the
/// `m.space.child` content fields from the Matrix spec; pass an empty
/// `order` to omit it. Rejects a space being added as a child of itself
/// (REQ-ROOM-001's self-reference validation).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_add_space_child(
    handle: *mut BareChatClient,
    space_id: *const c_char,
    child_room_id: *const c_char,
    suggested: i32,
    order: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let sid = ffi_core::cstr_arg!(bc, space_id).to_owned();
    let cid = ffi_core::cstr_arg!(bc, child_room_id).to_owned();
    if sid == cid {
        set_err(bc, "a space cannot be added as a child of itself");
        return -1;
    }
    let order_str = if order.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, order).to_owned() };
    let space_room = match room_or_int(bc, &sid) { Ok(r) => r, Err(e) => { set_err(bc, "space not found"); return e; } };
    let child_room_opt = room_or_int(bc, &cid).ok();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(e) => return e };
    let via = own_via(&client);

    let res = bc.rt.block_on(async {
        let mut content = serde_json::json!({ "via": via });
        if suggested != 0 { content["suggested"] = serde_json::json!(true); }
        if !order_str.is_empty() { content["order"] = serde_json::json!(order_str); }
        space_room.send_state_event_raw("m.space.child", &cid, content).await
            .map_err(|e| e.to_string())?;
        // Best-effort reciprocal m.space.parent on the child room. This can
        // legitimately fail (e.g. insufficient permission there) without
        // undoing the add — the space-side relation above is what actually
        // governs which rooms show up under the space.
        if let Some(child_room) = &child_room_opt {
            let parent_content = serde_json::json!({ "via": via, "canonical": true });
            let _ = child_room.send_state_event_raw("m.space.parent", &sid, parent_content).await;
        }
        Ok::<(), String>(())
    });
    match res { Ok(()) => 0, Err(e) => { set_err(bc, e); -1 } }
}

/// Remove a room from a space: clears `m.space.child` on the space (empty
/// content unsets the relation per the Matrix spec) and best-effort clears
/// `m.space.parent` on the child room. The room itself is untouched —
/// only the hierarchy relation is removed (REQ-ROOM-004).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_remove_space_child(
    handle: *mut BareChatClient,
    space_id: *const c_char,
    child_room_id: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let sid = ffi_core::cstr_arg!(bc, space_id).to_owned();
    let cid = ffi_core::cstr_arg!(bc, child_room_id).to_owned();
    let space_room = match room_or_int(bc, &sid) { Ok(r) => r, Err(e) => return e };
    let child_room_opt = room_or_int(bc, &cid).ok();

    let res = bc.rt.block_on(async {
        space_room.send_state_event_raw("m.space.child", &cid, serde_json::json!({})).await
            .map_err(|e| e.to_string())?;
        if let Some(child_room) = &child_room_opt {
            let _ = child_room.send_state_event_raw("m.space.parent", &sid, serde_json::json!({})).await;
        }
        Ok::<(), String>(())
    });
    match res { Ok(()) => 0, Err(e) => { set_err(bc, e); -1 } }
}

/// Read the full `m.space.child` list of a space, including `via`,
/// `suggested` and `order` — the rich per-child metadata the space browser
/// needs (REQ-ROOM-002/007/013), as opposed to the plain id list that
/// `room_to_json`'s `space_children` field carries. Sorted per the Matrix
/// spec ordering rules: entries with an `order` string sort lexicographically
/// before those without, ties broken by room id.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_space_children(
    handle: *mut BareChatClient,
    space_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let sid = match RoomId::parse(ffi_core::cstr_arg!(bc, space_id)) { Ok(r) => r, Err(_) => return to_c_string("[]") };
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return to_c_string("[]") };
    let json = bc.rt.block_on(async {
        let events = fetch_space_child_events(&client, &sid).await;
        let mut out: Vec<serde_json::Value> = Vec::new();
        for v in &events {
            let content = v.get("content").cloned().unwrap_or_default();
            let state_key = v.get("state_key").and_then(|s| s.as_str()).unwrap_or("").to_owned();
            if state_key.is_empty() { continue; }
            let via = content.get("via").cloned().unwrap_or_else(|| serde_json::json!([]));
            let suggested = content.get("suggested").and_then(|s| s.as_bool()).unwrap_or(false);
            let order = content.get("order").and_then(|s| s.as_str()).map(|s| s.to_owned());
            out.push(serde_json::json!({
                "room_id": state_key,
                "via": via,
                "suggested": suggested,
                "order": order,
            }));
        }
        out.sort_by(|a, b| {
            let ao = a.get("order").and_then(|o| o.as_str());
            let bo = b.get("order").and_then(|o| o.as_str());
            let rid = |v: &serde_json::Value| v.get("room_id").and_then(|r| r.as_str()).unwrap_or("").to_owned();
            match (ao, bo) {
                (Some(x), Some(y)) => x.cmp(y).then_with(|| rid(a).cmp(&rid(b))),
                (Some(_), None) => std::cmp::Ordering::Less,
                (None, Some(_)) => std::cmp::Ordering::Greater,
                (None, None) => rid(a).cmp(&rid(b)),
            }
        });
        serde_json::to_string(&out).unwrap_or_default()
    });
    to_c_string(&json)
}
