// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── polls (MSC3381) ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_poll_response(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    poll_event_id: *const c_char,
    answer_ids_json: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let event_id = match ruma::EventId::parse(ffi_core::cstr_arg!(bc, poll_event_id)) { Ok(e) => e, Err(_) => return -1 };
    let answers: Vec<String> = match serde_json::from_str(ffi_core::cstr_arg!(bc, answer_ids_json)) {
        Ok(a) => a, Err(_) => return -1,
    };
    let content = serde_json::json!({
        "m.relates_to": { "rel_type": "m.reference", "event_id": event_id },
        "m.selections": answers,
    });
    let account = bc.account.clone();
    bc.rt.block_on(async {
        // REQ-E2EE-016: same zero-recipient-device race as ordinary
        // messages — a poll response is a real message-like event
        // (send_raw), Megolm-encrypted for an encrypted room exactly like
        // a chat message.
        ensure_recipient_devices_fresh(&account, &room).await;
        room.send_raw("m.poll.response", content).await.ok()
    });
    0
}

// ──────────────── power levels ────────────────

#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_user_power_level(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    user_id: *const c_char,
    power_level: i32,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let uid = match UserId::parse(ffi_core::cstr_arg!(bc, user_id)) { Ok(u) => u, Err(_) => return -1 };
    let level = ruma::Int::new(power_level as i64).unwrap_or_default();
    let res = bc.rt.block_on(async { room.update_power_levels(vec![(&uid, level)]).await });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

// ──────────────── notification settings (push) ────────────────

/// Read the user-defined notification mode for a room. Returns JSON
/// `{"mode":"all"|"mentions"|"mute"}` or `{"mode":null}` when no
/// user-defined rule exists (the server default applies).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_room_notification_mode(
    handle: *mut BareChatClient,
    room_id: *const c_char,
) -> *mut c_char {
    use matrix_sdk::notification_settings::RoomNotificationMode;
    let bc = handle_mut!(handle, err_json("null client handle"));
    let rid_str = ffi_core::cstr_arg!(bc, room_id);
    let client = match client_or_int(bc) { Ok(c) => c, Err(_) => return err_json("not logged in") };
    let rid = match RoomId::parse(rid_str) { Ok(r) => r, Err(_) => return err_json("invalid room_id") };
    let json = bc.rt.block_on(async {
        // Use the cached NotificationSettings so locally-set push rules are
        // visible without waiting for a sync round-trip.
        let settings = notification_settings_or_init(bc, client).await;
        match settings.get_user_defined_room_notification_mode(&rid).await {
            Some(m) => serde_json::json!({ "mode": match m {
                RoomNotificationMode::AllMessages => "all",
                RoomNotificationMode::MentionsAndKeywordsOnly => "mentions",
                RoomNotificationMode::Mute => "mute",
            }}).to_string(),
            None => serde_json::json!({ "mode": null }).to_string(),
        }
    });
    CString::new(json).unwrap_or_default().into_raw()
}

/// Set the notification mode for a room: 0 = all messages,
/// 1 = mentions & keywords only, 2 = mute.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_room_notification_mode(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    mode: i32,
) -> i32 {
    use matrix_sdk::notification_settings::RoomNotificationMode;
    let bc = handle_mut!(handle, -1);
    let rid_str = ffi_core::cstr_arg!(bc, room_id);
    let client = match client_or_int(bc) { Ok(c) => c, Err(_) => return -1 };
    let rid = match RoomId::parse(rid_str) { Ok(r) => r, Err(_) => return -1 };
    let mode = match mode {
        0 => RoomNotificationMode::AllMessages,
        1 => RoomNotificationMode::MentionsAndKeywordsOnly,
        _ => RoomNotificationMode::Mute,
    };
    let res = bc.rt.block_on(async {
        let settings = notification_settings_or_init(bc, client).await;
        settings.set_room_notification_mode(&rid, mode).await
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// Remove a mute for a room, restoring the default mode.
/// is_encrypted / is_one_to_one: 0 or 1 — used to compute the default.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_unmute_room(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    is_encrypted: i32,
    is_one_to_one: i32,
) -> i32 {
    use matrix_sdk::notification_settings::{IsEncrypted, IsOneToOne};
    let bc = handle_mut!(handle, -1);
    let rid_str = ffi_core::cstr_arg!(bc, room_id);
    let client = match client_or_int(bc) { Ok(c) => c, Err(_) => return -1 };
    let rid = match RoomId::parse(rid_str) { Ok(r) => r, Err(_) => return -1 };
    let res = bc.rt.block_on(async {
        let settings = notification_settings_or_init(bc, client).await;
        settings.unmute_room(&rid, IsEncrypted::from(is_encrypted != 0), IsOneToOne::from(is_one_to_one != 0)).await
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// purpose: What the account's real push rules say about one event: JSON
///   `{"notify": bool, "highlight": bool, "sound": string|null}`, or
///   `{"error": "..."}` when it cannot be told (room or event unknown, the
///   room's push context incomplete). Mute and mentions-only are ordinary rules
///   in that ruleset (see barechat_set_room_notification_mode), so one
///   evaluation covers them, every other client's rules and keyword rules.
/// input: room id, event id. The event is read from the local event cache and
///   fetched from the server only when it is not there.
/// sideEffects: may fetch the event; waits on the server, so call it off the
///   UI isolate.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_event_notify_actions(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(p) => return p };
    let eid = match ruma::EventId::parse(ffi_core::cstr_arg!(bc, event_id)) { Ok(e) => e, Err(_) => return err_json("invalid event_id") };
    let json = bc.rt.block_on(async {
        let ev = match room.load_or_fetch_event(&eid, None).await {
            Ok(e) => e,
            Err(e) => return serde_json::json!({ "error": format!("event unavailable: {e}") }),
        };
        // Evaluate against the rules as they are now; the actions stored with
        // the event are from when it arrived and miss a rule changed since.
        let fresh = room.event_push_actions(ev.raw()).await.ok().flatten();
        match fresh.or_else(|| ev.push_actions().map(|a| a.to_vec())) {
            Some(actions) => notify_actions_json(&actions),
            None => serde_json::json!({ "error": "push context unavailable" }),
        }
    });
    CString::new(json.to_string()).unwrap_or_default().into_raw()
}

// ──────────────── room tags (favourite / low priority / archived) ────────────────

/// REQ-ROOM-030/REQ-FIND-009: this app's own custom room tag for "archived".
/// Matrix's spec only defines m.favourite/m.lowpriority/m.server_notice —
/// there is no standard "archived room" concept — so, like this app's own
/// im.barechat.story event type (see STORY_TYPE), archived state rides on a
/// reverse-DNS-namespaced custom tag rather than the `u.*` user-tag prefix
/// (which is Matrix's convention for user-organized folders, a different
/// concept) or an invented `m.*` tag (that namespace is spec-reserved).
pub(crate) const ARCHIVED_TAG_NAME: &str = "im.barechat.archived";

/// Whether [room] currently carries the [ARCHIVED_TAG_NAME] tag. Unlike
/// `Room::is_favourite()`/`is_low_priority()`, matrix-sdk-base does NOT
/// cache this synchronously (its `RoomNotableTags` bitflag only tracks the
/// two spec tags), so this reads the full tag map via the async
/// `Room::tags()` instead. Best-effort: a local-store read error (the same
/// store every other room field already lives in, so this should be rare)
/// is treated as "not archived" rather than failing the whole room list.
pub(crate) async fn is_room_archived(room: &Room) -> bool {
    room.tags().await
        .ok()
        .flatten()
        .is_some_and(|tags| tags.contains_key(&TagName::from(ARCHIVED_TAG_NAME)))
}

/// Mark/unmark a room as archived (server-side custom `im.barechat.archived`
/// tag). Mirrors [barechat_set_room_favourite]/[barechat_set_room_low_priority]
/// exactly, except it goes through the generic `Room::set_tag`/`remove_tag`
/// (favourite/low-priority have dedicated `set_is_favourite`/
/// `set_is_low_priority` helpers in matrix-sdk; a custom tag has no such
/// helper).
/// is_archived: 1 = set tag, 0 = remove it.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_room_archived(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    is_archived: i32,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let res = bc.rt.block_on(async {
        if is_archived != 0 {
            room.set_tag(TagName::from(ARCHIVED_TAG_NAME), TagInfo::new()).await.map(|_| ())
        } else {
            room.remove_tag(TagName::from(ARCHIVED_TAG_NAME)).await.map(|_| ())
        }
    });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// Mark/unmark a room as favourite (server-side m.favourite tag).
/// is_favourite: 1 = set tag, 0 = remove it.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_room_favourite(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    is_favourite: i32,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let res = bc.rt.block_on(async { room.set_is_favourite(is_favourite != 0, None).await });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// Mark/unmark a room as low priority (server-side m.lowpriority tag).
/// is_low_priority: 1 = set tag, 0 = remove it.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_set_room_low_priority(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    is_low_priority: i32,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let res = bc.rt.block_on(async { room.set_is_low_priority(is_low_priority != 0, None).await });
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}
