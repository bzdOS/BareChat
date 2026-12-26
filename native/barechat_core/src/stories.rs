// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── stories (REQ-CHAT-016 / REQ-MISC-018) ────────────────
//
// Ephemeral photo/video posts with viewer lists. Upstream FluffyChat dropped
// its own Stories feature years ago after issues FC #258/#265/#267/#268/
// #269/#270/#272/#274/#275/#276/#287/#520 (all stale since 2023) — this is
// an original redesign informed by what those issues said was wrong with
// that implementation, not a port of it.
//
// One dedicated Matrix room per user who posts a story, custom room type
// `im.barechat.story` set on `creation_content.room_type` at creation (kept
// as a REQ-ROOM-044 backward-compat fallback only — see
// STORY_ROOM_MARKER_TYPE/room_has_type_marker: the real target homeserver
// silently drops this field, so a dedicated presence-based state-event
// marker sent right after creation is the mechanism find_own_story_room and
// barechat_story_feed actually rely on today), created lazily on first use,
// invite-only (RoomPreset::PrivateChat, same preset barechat_create_space
// uses), creator at PL100 by Matrix default. Always encrypted BEFORE
// anything is ever posted: enable_encryption() is called right after
// create_room and before the room id is ever returned to Dart — the direct,
// by-construction fix for FC #520 ("first stories appear to be
// unencrypted"). The STORY_ROOM_MARKER_TYPE marker is sent AFTER
// enable_encryption() (see ensure_story_room_impl's comment) — the ordering
// matters for a same reason unrelated to the marker being encrypted (it
// never is; state events aren't).
//
// A story item is a plain `m.room.message` with `msgtype:
// "im.barechat.story"` sent via room.send() (auto-encrypted, since the room
// is always encrypted by construction) — see fetch_story_items for the
// exact content shape read back out, and FC #269's fix (redacted items are
// reported honestly, never silently dropped) in particular.
//
// "Seen" bookkeeping (barechat_mark_story_seen) is local-only, stored under
// Client::state_store()'s generic custom-value KV table — the same
// per-account sqlite store the session itself already lives in (every store
// backend, including matrix-sdk-sqlite, implements get/set_custom_value) —
// rather than server-side account_data. The contract requires this call be
// synchronous and network-free, which a `PUT /account_data` round trip could
// never be. Documented tradeoff: "seen" state is per-device, not synced
// across this user's other sessions the way account_data would be —
// acceptable for a local read-marker with no correctness requirement beyond
// "don't keep re-notifying this device about a story it already opened".
// The same KV table also caches this account's own story room id (see
// find_own_story_room) — needed because a room this account JUST created is,
// for a moment, a bare local stub (power_levels/the just-sent
// STORY_ROOM_MARKER_TYPE state event aren't necessarily reflected in the
// local room-state cache read by `get_state_events` until the next sync
// lands — see room_has_type_marker), so the marker-presence scan the
// contract specifies can't reliably recognize it as "mine" if
// ensure_story_room is called again before that sync happens. The scan
// itself is still the canonical/durable mechanism (needed on a fresh
// session/device where this local cache is empty but the room has already
// synced down from a previous device) — the cache is purely a fast path
// that also closes this same-session race.

/// The literal string is reused for two distinct purposes by design (see the
/// contract in the module doc above): it is both the room's custom
/// `creation_content.room_type` (now a REQ-ROOM-044 fallback only — see
/// STORY_ROOM_MARKER_TYPE and room_has_type_marker) AND every story
/// message's `msgtype`.
pub(crate) const STORY_TYPE: &str = "im.barechat.story";
pub(crate) const STORY_WINDOW_MILLIS: u64 = 24 * 60 * 60 * 1000;
pub(crate) const STORY_ROOM_ID_CACHE_KEY: &[u8] = b"im.barechat.own_story_room_id";

/// REQ-ROOM-044: the custom state-event marker `ensure_story_room_impl`
/// sends right after creating+encrypting a story room. See
/// `room_has_type_marker`'s doc comment (space hierarchy helpers section,
/// above) for the shared mechanism this and `SPACE_ROOM_MARKER_TYPE` both
/// use, and why: this real target homeserver silently drops
/// `creation_content.room_type` for every room (proven in
/// `room_type_never_resolves_against_real_homeserver` below), so
/// `find_own_story_room`'s and `barechat_story_feed`'s STORY_TYPE scans
/// (immediately below) now detect a story room by this marker's PRESENCE
/// instead, falling back to the old `creation_content.room_type` field only
/// for a room an older BareChat build created, or a genuinely
/// spec-compliant homeserver.
pub(crate) const STORY_ROOM_MARKER_TYPE: &str = "im.barechat.story_room";

/// Finds this account's own story room — fast local-cache lookup first (see
/// module doc above for why), falling back to scanning joined rooms for one
/// already owned by this user (marked with `STORY_ROOM_MARKER_TYPE` — see
/// `room_has_type_marker` — or, as a backward-compat fallback,
/// `creation_content.room_type == "im.barechat.story"`) and this account
/// among the room's immutable `m.room.create` creators — set once, at
/// creation, and never affected by a later power-level grant).
///
/// FC #267 ("Inviting multiple users with PL100 to a story room merges their
/// story into the first user"): this used to check "does this account
/// currently hold power level >= 100 in this story-typed room" instead of
/// "did this account create this room". Story rooms are ordinary Matrix
/// rooms with no special exemption from the generic
/// `barechat_set_user_power_level` (room_settings.dart's member list can
/// promote anyone in any room the same way), so an owner promoting an
/// invited viewer to PL100 — whether deliberately, as an informal
/// "co-admin", or by mistake — used to make `find_own_story_room` treat that
/// *other* member's own future `ensure_story_room_impl`/post-story calls as
/// belonging to the *same*, already-existing room, silently merging their
/// posts into the original owner's story room instead of creating a
/// separate room of their own. `Room::creators()` (via matrix-sdk's `Deref`
/// to `matrix_sdk_base::room::Room` → `RoomInfo::creators()`) reads the
/// `m.room.create` event's sender/creator field(s) directly — the one
/// room-identity signal a subsequent power-level change can never alter —
/// so a later PL100 grant to someone else no longer makes this function (or
/// `barechat_story_feed`'s parallel checks below) mistake their room for
/// this account's own. Caches the id on a successful scan hit too.
pub(crate) async fn find_own_story_room(client: &Client, own_id: &UserId) -> Option<Room> {
    if let Ok(Some(cached)) = client.state_store().get_custom_value(STORY_ROOM_ID_CACHE_KEY).await {
        if let Ok(cached_str) = String::from_utf8(cached) {
            if let Ok(rid) = RoomId::parse(&cached_str) {
                if let Some(room) = client.get_room(&rid) {
                    return Some(room);
                }
            }
        }
    }
    for room in client.joined_rooms() {
        if !room_has_type_marker(client, &room, STORY_ROOM_MARKER_TYPE, STORY_TYPE).await { continue; }
        let is_creator = room.creators().is_some_and(|c| c.iter().any(|u| u == own_id));
        if is_creator {
            let _ = client.state_store()
                .set_custom_value(STORY_ROOM_ID_CACHE_KEY, room.room_id().to_string().into_bytes())
                .await;
            return Some(room);
        }
    }
    None
}

/// Idempotent: returns this account's own story room if one already exists,
/// otherwise creates a fresh encrypted `im.barechat.story` room and returns
/// that. Shared by barechat_ensure_story_room and barechat_invite_story_viewer
/// (which must ensure a room exists before it can invite anyone into it).
pub(crate) async fn ensure_story_room_impl(client: &Client) -> Result<Room, String> {
    let own_id = client.user_id().ok_or_else(|| "not logged in".to_string())?.to_owned();
    if let Some(room) = find_own_story_room(client, &own_id).await {
        return Ok(room);
    }

    let mut creation_content = create_room::v3::CreationContent::new();
    creation_content.room_type = Some(RoomType::from(STORY_TYPE));
    let raw_creation_content = ruma::serde::Raw::new(&creation_content).map_err(|e| e.to_string())?;

    let mut req = create_room::v3::Request::new();
    req.preset = Some(create_room::v3::RoomPreset::PrivateChat);
    req.creation_content = Some(raw_creation_content);

    let room = client.create_room(req).await.map_err(|e| e.to_string())?;
    // Must be encrypted before anything is ever posted (FC #520) — done here,
    // before this function (and therefore ensure_story_room/
    // invite_story_viewer's job result) ever returns to Dart.
    room.enable_encryption().await.map_err(|e| e.to_string())?;
    // REQ-ROOM-044: presence-based marker, sent AFTER enable_encryption()
    // succeeds — deliberately, not merely incidentally. State events are
    // never megolm-encrypted regardless of a room's encryption state (only
    // message-like timeline events are), so this ordering has no bearing on
    // the marker's own visibility to the server or other members. It matters
    // for a different reason: `find_own_story_room`'s scan below now trusts
    // this marker's presence to mean "safe to return as my story room". If
    // the marker were sent BEFORE `enable_encryption()`, a room whose
    // `enable_encryption()` call failed (this fn would return Err, but the
    // room already exists server-side) could still be found and returned by
    // a later retry — via the marker — even though it was never actually
    // encrypted, silently reintroducing FC #520 ("first stories appear
    // unencrypted") through the back door. Sending the marker last means a
    // room is only ever presence-marked once every step that must precede
    // "safe to post to" has actually succeeded.
    room.send_state_event_raw(STORY_ROOM_MARKER_TYPE, "", serde_json::json!({"marked": true})).await
        .map_err(|e| e.to_string())?;
    let _ = client.state_store()
        .set_custom_value(STORY_ROOM_ID_CACHE_KEY, room.room_id().to_string().into_bytes())
        .await;
    Ok(room)
}

/// Fetches [room]'s story items from the last 24h directly from the server
/// (`/messages`, backward from the latest event) with a client-side time
/// filter — 100 events is far more than any real account posts to one story
/// room in a rolling 24h window, so a single page is enough.
///
/// A story room is always encrypted (by construction — see
/// ensure_story_room_impl), so on the wire every real story item arrives as
/// a bare `m.room.encrypted` envelope, not `m.room.message` — a raw
/// `/messages` fetch (unlike matrix-sdk's own timeline/event-cache API)
/// never decrypts anything for you. This was a real, found-via-live-E2E-test
/// bug in an earlier version of this function: filtering directly on
/// `type == "m.room.message"` silently matched zero events for every story
/// ever posted, since the wire type is always `m.room.encrypted`. Fixed by
/// decrypting each `m.room.encrypted` envelope (`Room::decrypt_event`, the
/// same primitive matrix-sdk's own timeline uses internally) before
/// inspecting its real (inner) type/content. Redaction is checked on the
/// OUTER envelope first, before attempting decryption — a redacted
/// encrypted event has its ciphertext stripped, so decrypting it would
/// merely fail and (without this ordering) wrongly look identical to
/// "undecryptable for some other reason" rather than "redacted"; checking
/// first preserves FC #269's fix (a redacted item is reported with
/// `"redacted": true` and no media fields, never silently dropped).
pub(crate) async fn fetch_story_items(client: &Client, room: &Room) -> Result<Vec<serde_json::Value>, String> {
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0);
    let cutoff = now.saturating_sub(STORY_WINDOW_MILLIS);

    let mut req = get_message_events::v3::Request::new(room.room_id().to_owned(), Direction::Backward);
    req.limit = UInt::new(100).unwrap_or_default();
    let response = client.send(req).await.map_err(|e| e.to_string())?;

    let mut items = Vec::new();
    for raw in &response.chunk {
        let Ok(outer) = serde_json::from_str::<serde_json::Value>(raw.json().get()) else { continue };
        let outer_type = outer.get("type").and_then(|t| t.as_str()).unwrap_or("");
        if outer_type != "m.room.message" && outer_type != "m.room.encrypted" { continue; }

        let ts = outer.get("origin_server_ts").and_then(|t| t.as_u64()).unwrap_or(0);
        if ts < cutoff { continue; }

        let event_id = raw.get_field::<String>("event_id").ok().flatten().unwrap_or_default();
        let sender = raw.get_field::<String>("sender").ok().flatten().unwrap_or_default();

        // Redaction check on the OUTER envelope, before any decryption
        // attempt — see the doc comment above for why the order matters.
        let outer_content_empty = outer.get("content").and_then(|c| c.as_object()).map(|o| o.is_empty()).unwrap_or(true);
        let redacted = outer.get("unsigned").and_then(|u| u.get("redacted_because")).is_some() || outer_content_empty;
        if redacted {
            items.push(serde_json::json!({
                "event_id": event_id, "sender": sender, "ts": ts, "redacted": true,
            }));
            continue;
        }

        // Decrypt m.room.encrypted envelopes to reach the real (inner)
        // im.barechat.story content. cast_ref_unchecked is the same pattern
        // matrix-sdk's own Room::try_decrypt_event uses internally — safe
        // here because `outer_type` was already confirmed to be
        // "m.room.encrypted" JSON, matching the target type's wire shape.
        let content: serde_json::Value = if outer_type == "m.room.encrypted" {
            let encrypted_raw = raw.cast_ref_unchecked::<ruma::events::room::encrypted::OriginalSyncRoomEncryptedEvent>();
            let Ok(decrypted) = room.decrypt_event(encrypted_raw, None).await else { continue };
            let Ok(inner) = serde_json::from_str::<serde_json::Value>(decrypted.raw().json().get()) else { continue };
            if inner.get("type").and_then(|t| t.as_str()) != Some("m.room.message") { continue; }
            inner.get("content").cloned().unwrap_or(serde_json::Value::Null)
        } else {
            outer.get("content").cloned().unwrap_or(serde_json::Value::Null)
        };

        // Confirm this is actually one of ours (not some other m.room.message
        // that happens to land in this room) before reporting it as a story.
        let is_story = content.as_object()
            .and_then(|o| o.get("msgtype"))
            .and_then(|m| m.as_str())
            == Some(STORY_TYPE);
        if !is_story { continue; }

        items.push(story_item(&content, &event_id, &sender, ts));
    }
    Ok(items)
}

/// One entry of the story viewer's list, from a story event's content.
pub(crate) fn story_item<I, S, T>(content: &serde_json::Value, event_id: I, sender: S, ts: T) -> serde_json::Value
where
    I: serde::Serialize,
    S: serde::Serialize,
    T: serde::Serialize,
{
    let field = |name: &str| content.get(name).cloned().unwrap_or(serde_json::Value::Null);
    // A story sent without encryption has `url` alone.
    let file = content.get("file").cloned()
        .or_else(|| content.get("url").map(|u| serde_json::json!({"url": u})))
        .unwrap_or(serde_json::Value::Null);
    serde_json::json!({
        "event_id": event_id,
        "sender": sender,
        "ts": ts,
        "story_media_msgtype": field("story_media_msgtype"),
        "file": file,
        "info": field("info"),
        "overlay_text": field("story_overlay_text"),
        "overlay_dx": field("story_overlay_dx"),
        "overlay_dy": field("story_overlay_dy"),
        "redacted": false,
    })
}

#[cfg(test)]
mod story_item_tests {
    use super::story_item;
    use serde_json::json;

    #[test]
    fn an_unencrypted_story_keeps_its_attachment() {
        let plain = story_item(&json!({"url": "mxc://s/a", "story_media_msgtype": "m.video"}), "$e", "@a:s", 1);
        assert_eq!(plain["file"], json!({"url": "mxc://s/a"}));
        assert_eq!(plain["story_media_msgtype"], "m.video");
        let enc = story_item(&json!({"file": {"url": "mxc://s/b", "v": "v2"}}), "$e", "@a:s", 1);
        assert_eq!(enc["file"], json!({"url": "mxc://s/b", "v": "v2"}));
    }
}

/// Idempotent room bootstrap: returns this account's own story room,
/// creating (and encrypting) one on first use.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_ensure_story_room(handle: *mut BareChatClient, op: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        let room = ensure_story_room_impl(&client).await?;
        Ok(serde_json::json!({"room_id": room.room_id().to_string()}).to_string())
    })
}

/// Uploads [data] into [room_id] (room-aware — see upload_bytes_for_room;
/// always the encrypted `file` shape here, since a story room is always
/// encrypted) and posts it as an `im.barechat.story` message.
/// [story_media_msgtype] is `"m.image"` or `"m.video"`. `overlay_text` empty
/// means no overlay; `overlay_dx`/`overlay_dy` of exactly -1.0 mean "not
/// set" (a sentinel, not `Option<f64>`, since that can't cross the C ABI).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_post_story(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    data: *const u8,
    len: i32,
    mime_type: *const c_char,
    filename: *const c_char,
    story_media_msgtype: *const c_char,
    overlay_text: *const c_char,
    overlay_dx: f64,
    overlay_dy: f64,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let mime_str = ffi_core::cstr_arg!(bc, mime_type).to_owned();
    let fname = if filename.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, filename).to_owned() };
    let media_msgtype = ffi_core::cstr_arg!(bc, story_media_msgtype).to_owned();
    let overlay = if overlay_text.is_null() { String::new() } else { ffi_core::cstr_arg!(bc, overlay_text).to_owned() };
    let Some(data_vec) = unsafe { ffi_bytes(data, len) }.map(<[u8]>::to_vec) else { return -1 };
    let data_len = data_vec.len();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    let account = bc.account.clone();
    spawn_async_job(bc, &op, async move {
        let upload_json = upload_bytes_for_room(&client, &room, data_vec, mime_str.clone(), fname).await?;
        let upload_val: serde_json::Value = serde_json::from_str(&upload_json).map_err(|e| e.to_string())?;

        let mut data_obj = serde_json::Map::new();
        data_obj.insert("story_media_msgtype".to_string(), serde_json::json!(media_msgtype));
        if let Some(file) = upload_val.get("file") {
            data_obj.insert("file".to_string(), file.clone());
        } else if let Some(url) = upload_val.get("url") {
            // Defensive fallback only — a story room is always encrypted by
            // construction (ensure_story_room_impl), so upload_bytes_for_room
            // should always take the `file` branch here in practice.
            data_obj.insert("url".to_string(), url.clone());
        }
        data_obj.insert("info".to_string(), serde_json::json!({
            "mimetype": mime_str, "size": data_len,
        }));
        if !overlay.is_empty() {
            data_obj.insert("story_overlay_text".to_string(), serde_json::json!(overlay));
        }
        if overlay_dx >= 0.0 {
            data_obj.insert("story_overlay_dx".to_string(), serde_json::json!(overlay_dx));
        }
        if overlay_dy >= 0.0 {
            data_obj.insert("story_overlay_dy".to_string(), serde_json::json!(overlay_dy));
        }

        let body = if media_msgtype == "m.video" { "Sent a video story".to_string() } else { "Sent a photo story".to_string() };
        let msgtype = MessageType::new(STORY_TYPE, body, data_obj).map_err(|e| e.to_string())?;
        let content = RoomMessageEventContent::new(msgtype);
        // REQ-E2EE-016: same zero-recipient-device race as ordinary
        // messages — a story room is always encrypted by construction
        // (ensure_story_room_impl), and this is a real message-like send
        // (room.send), so a viewer whose device list hasn't been queried
        // yet (e.g. just invited/joined) would otherwise get a
        // megolm-undecryptable story exactly like the original bug.
        ensure_recipient_devices_fresh(&account, &room).await;
        let sent = room.send(content).await.map_err(|e| e.to_string())?;
        Ok(serde_json::json!({"event_id": sent.response.event_id.to_string()}).to_string())
    })
}

/// Invites [user_id] to view this account's story, creating the story room
/// first if this is the very first invite ever sent.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_invite_story_viewer(handle: *mut BareChatClient, user_id: *const c_char, op: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let uid_str = ffi_core::cstr_arg!(bc, user_id).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        let uid = UserId::parse(&uid_str).map_err(|_| "invalid user id".to_string())?;
        let room = ensure_story_room_impl(&client).await?;
        room.invite_user_by_id(&uid).await.map_err(|e| e.to_string())?;
        Ok(r#"{"ok":true}"#.to_string())
    })
}

/// Kicks [user_id] from this account's own story room. Errors if this
/// account has never posted a story (no room to remove anyone from) —
/// unlike invite, there is nothing sensible to auto-create here.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_remove_story_viewer(handle: *mut BareChatClient, user_id: *const c_char, op: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let uid_str = ffi_core::cstr_arg!(bc, user_id).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        let uid = UserId::parse(&uid_str).map_err(|_| "invalid user id".to_string())?;
        let own_id = client.user_id().ok_or_else(|| "not logged in".to_string())?.to_owned();
        let room = find_own_story_room(&client, &own_id).await.ok_or_else(|| "no story room".to_string())?;
        room.kick_user(&uid, None).await.map_err(|e| e.to_string())?;
        Ok(r#"{"ok":true}"#.to_string())
    })
}

/// Everyone currently invited-or-joined to this account's own story room
/// (excluding self). An empty list (not an error) when this account has
/// never posted a story — nothing to configure visibility for yet, which is
/// a normal state for REQ-MISC-018's settings screen to render, not a
/// failure.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_list_story_viewers(handle: *mut BareChatClient, op: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        let own_id = client.user_id().ok_or_else(|| "not logged in".to_string())?.to_owned();
        let Some(room) = find_own_story_room(&client, &own_id).await else {
            return Ok(serde_json::json!({"viewers": []}).to_string());
        };
        let members = room.members_no_sync(RoomMemberships::empty()).await.map_err(|e| e.to_string())?;
        let viewers: Vec<serde_json::Value> = members.iter()
            .filter(|m| m.user_id().as_str() != own_id.as_str())
            .filter(|m| { let ms = m.membership().to_string(); ms == "join" || ms == "invite" })
            .map(|m| serde_json::json!({
                "user_id": m.user_id().as_str(),
                "display_name": m.display_name(),
                "avatar_url": m.avatar_url().map(|u| u.to_string()),
            }))
            .collect();
        Ok(serde_json::json!({"viewers": viewers}).to_string())
    })
}

/// One entry per *other* user whose story room this account is a member of
/// (invited or joined) with at least one story posted in the last 24h.
/// `has_unseen` compares the room's latest story item against whatever
/// barechat_mark_story_seen last recorded for it.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_story_feed(handle: *mut BareChatClient, op: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        let own_id = client.user_id().ok_or_else(|| "not logged in".to_string())?.to_owned();
        let mut candidates = client.joined_rooms();
        candidates.extend(client.invited_rooms());

        let mut authors = Vec::new();
        for room in candidates {
            if !room_has_type_marker(&client, &room, STORY_ROOM_MARKER_TYPE, STORY_TYPE).await { continue; }
            // FC #267: "am I this room's owner" is whether *I created it*
            // (room.creators(), the immutable m.room.create signal — see
            // find_own_story_room's doc comment), not whether I currently
            // hold PL100 here. A bare PL100 check would wrongly skip a room
            // as "my own" (or, below, wrongly attribute it to whichever
            // PL100 member the member list happens to list first) the
            // moment its real owner promotes this account — or some other
            // account — to co-admin.
            let creators = room.creators();
            if creators.as_ref().is_some_and(|c| c.iter().any(|u| u == &own_id)) {
                continue; // this account's OWN story room, not "another user"'s
            }

            let members = room.members_no_sync(RoomMemberships::empty()).await.map_err(|e| e.to_string())?;
            let owner = creators.as_ref()
                .and_then(|c| c.first())
                .and_then(|creator_id| members.iter().find(|m| m.user_id() == creator_id))
                // Fallback for the (spec-edge-case) rare room whose create
                // event hasn't synced/cached yet: same arbitrary-PL100-member
                // behaviour as before, better than showing no entry at all.
                .or_else(|| members.iter().find(|m| {
                    matches!(m.power_level(), UserPowerLevel::Infinite) || m.power_level() >= ruma::Int::from(100)
                }));
            let Some(owner) = owner else { continue };

            let items = fetch_story_items(&client, &room).await?;
            let Some(latest) = items.first() else { continue };
            let latest_ts = latest.get("ts").and_then(|t| t.as_u64()).unwrap_or(0);
            let latest_event_id = latest.get("event_id").and_then(|t| t.as_str()).unwrap_or("").to_string();

            let seen_key = format!("im.barechat.story_seen:{}", room.room_id());
            let seen_event_id = client.state_store().get_custom_value(seen_key.as_bytes()).await.ok()
                .flatten()
                .and_then(|b| String::from_utf8(b).ok());
            let has_unseen = seen_event_id.as_deref() != Some(latest_event_id.as_str());

            authors.push(serde_json::json!({
                "room_id": room.room_id().to_string(),
                "user_id": owner.user_id().as_str(),
                "display_name": owner.display_name(),
                "avatar_url": owner.avatar_url().map(|u| u.to_string()),
                "latest_ts": latest_ts,
                "has_unseen": has_unseen,
            }));
        }
        Ok(serde_json::json!({"authors": authors}).to_string())
    })
}

/// This story room's items from the last 24h — see fetch_story_items.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_story_items(handle: *mut BareChatClient, room_id: *const c_char, op: *const c_char) -> i32 {
    let bc = handle_mut!(handle, -1);
    // REQ-ROOM-046: the job slot is named by the caller, one per call.
    let op = ffi_core::cstr_arg!(bc, op).to_owned();
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(e) => return e };
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    spawn_async_job(bc, &op, async move {
        let items = fetch_story_items(&client, &room).await?;
        Ok(serde_json::json!({"items": items}).to_string())
    })
}

/// Local-only (no network) "seen up to this event" bookkeeping for
/// [room_id] — see the module doc comment above for why this is stored under
/// Client::state_store()'s custom-value table rather than account_data.
/// Synchronous like barechat_redact: this is small local disk I/O, not a
/// network round trip, so there is nothing to poll.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_mark_story_seen(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let eid = ffi_core::cstr_arg!(bc, event_id).to_owned();
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return -1 };

    let key = format!("im.barechat.story_seen:{}", rid);
    let res = bc.rt.block_on(async {
        client.state_store().set_custom_value(key.as_bytes(), eid.into_bytes()).await
    });
    match res { Ok(_) => 0, Err(e) => { set_err(bc, e); -1 } }
}

ffi_core::ffi_room_str!(BareChatClient, barechat_delete_story, |room: Room, eid: String| async move {
    let eid = EventId::parse(eid).map_err(|_| "invalid event id".to_string())?;
    room.redact(&eid, None, None).await.map_err(|e| e.to_string())
});
