// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── state event (custom emoji) ────────────────

/// purpose: The merged content of a room's state events of one type, as
/// `barechat_get_state_event` returns it. Local store only, except an empty
/// answer for `m.room.encryption`, which asks the server once (up to 8 s).
/// A store that could not be read is an error, never `{}`: a caller that edits
/// the content would write the empty one over what the room has.
pub(crate) async fn state_event_json(room: &Room, et: &str) -> Result<String, String> {
    match room.get_state_events(et.into()).await {
        Ok(events) => {
            let mut merged = serde_json::Map::new();
            for ev in events {
                let raw_str = match &ev {
                    matrix_sdk_base::deserialized_responses::RawAnySyncOrStrippedState::Sync(r) => r.json().get().to_owned(),
                    matrix_sdk_base::deserialized_responses::RawAnySyncOrStrippedState::Stripped(r) => r.json().get().to_owned(),
                };
                if let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw_str) {
                    if let Some(content) = v.get("content") {
                        if let Some(m) = content.as_object() {
                            for (k, val) in m { merged.insert(k.clone(), val.clone()); }
                        }
                    }
                }
            }
            // The local state cannot tell "no encryption event" from
            // "state not synced yet" (a sync never marks a plain room's
            // encryption state as known), so an empty local answer for
            // the encryption event asks the server once. Only the
            // server's own answer is reported: "not encrypted" as
            // `{"unencrypted": true}`, "encrypted" as the event content;
            // anything else stays empty.
            if merged.is_empty() && et == "m.room.encryption" {
                let asked = tokio::time::timeout(
                    Duration::from_secs(8),
                    room.latest_encryption_state(),
                )
                .await;
                if let Ok(result) = asked {
                    match latest_encryption_flag(result) {
                        Some(false) => {
                            merged.insert("unencrypted".to_owned(), serde_json::json!(true));
                        }
                        // The server confirmed encryption. The request also
                        // stored the event's content on the room, so pass that
                        // on; a content the SDK keeps without an algorithm is
                        // completed with the one algorithm rooms are
                        // encrypted with, so the caller can tell "encrypted".
                        Some(true) => {
                            if let Some(m) = room.encryption_settings()
                                .and_then(|c| serde_json::to_value(c).ok())
                                .and_then(|v| v.as_object().cloned())
                            {
                                merged = m;
                            }
                            if !merged.get("algorithm").map(|a| a.is_string()).unwrap_or(false) {
                                merged.insert("algorithm".to_owned(), serde_json::json!("m.megolm.v1.aes-sha2"));
                            }
                        }
                        None => {}
                    }
                }
            }
            serde_json::to_string(&serde_json::Value::Object(merged)).map_err(|e| e.to_string())
        }
        Err(e) => Err(format!("room state could not be read: {e}")),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_state_event(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_type: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(_) => return std::ptr::null_mut() };
    let et = ffi_core::cstr_arg!(bc, event_type).to_owned();
    match bc.rt.block_on(state_event_json(&room, &et)) {
        Ok(json) => CString::new(json).unwrap_or_default().into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

/// purpose: Non-blocking twin of `barechat_get_state_event`. Returns 0 at once
/// and runs the read as a job under `op`, result via
/// `barechat_job_poll(handle, op)` as `{"content": "<the merged JSON content as
/// a string>"}` (`"{}"` when the event is absent); -1 when the room is unknown
/// (the blocking call returns NULL there). An empty `m.room.encryption` answer
/// asks the server, up to 8 s. `op` must be unique per call.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_state_event_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_type: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id).to_owned();
    let et = ffi_core::cstr_arg!(bc, event_type).to_owned();
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let Ok(room) = room_or_int(bc, &rid) else { return -1 };
    spawn_async_job(bc, &op_name, async move {
        // Wrapped, because an empty content is `{}`, which the job poll also
        // uses to say "still running".
        Ok(serde_json::json!({"content": state_event_json(&room, &et).await?}).to_string())
    })
}

/// REQ-EMOJI-006/REQ-EMOJI-019: a room's custom-emoji "image pack" per
/// MSC2545 (`im.ponies.room_emotes`, checked alongside `m.image_pack` — the
/// name ruma-events' own doc comment says the MSC would stabilize as —
/// since a homeserver/client that already tracks the spec's eventual name
/// shouldn't be invisible to this app). Deliberately NOT implemented as a
/// thin wrapper around [barechat_get_state_event]: that function's merge is
/// generic and flat — it folds every matching event's whole `content` object
/// into one map, so a SECOND same-type state event (a room may define
/// several image packs, one per state key, per MSC2545) would have its
/// entire `images` object *replace* — not combine with — an earlier one's
/// (`Map::insert` on the "images" key itself). This function merges at the
/// correct (per-shortcode) level instead: every event's `images` entries
/// are folded into one combined map key-by-key, so two differently-keyed
/// packs' emoji both survive (a later pack's entry for the same shortcode
/// does win, since there's no spec-defined tie-break — this only matters
/// for a room that deliberately reuses a shortcode across two packs, an
/// edge case with no "correct" resolution either way). Returns the merged
/// `images` object verbatim (`{"shortcode": {"url": "mxc://...", ...}}`) —
/// same raw-JSON-content contract as barechat_get_state_event, with
/// usage-filtering (a `usage: ["sticker"]`-only image is not meant for
/// inline text) and mxc-URL extraction left to the Dart-side
/// parseCustomEmojiPack, matching how parseTombstone/parseOwnPowerLevel
/// already parse THEIR getStateEvent JSON in Dart rather than Rust.
/// User-level `im.ponies.user_emotes` (MSC2545 account data, global across
/// every room) is a SEPARATE function — [barechat_get_user_image_pack]
/// below — since it has no `room_id` to key off of at all.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_room_image_pack(
    handle: *mut BareChatClient,
    room_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_int(bc, ffi_core::cstr_arg!(bc, room_id)) { Ok(r) => r, Err(_) => return std::ptr::null_mut() };
    let json = bc.rt.block_on(async {
        let mut images = serde_json::Map::new();
        for event_type in ["im.ponies.room_emotes", "m.image_pack"] {
            let Ok(events) = room.get_state_events(event_type.into()).await else { continue };
            for ev in events {
                let raw_str = match &ev {
                    matrix_sdk_base::deserialized_responses::RawAnySyncOrStrippedState::Sync(r) => r.json().get().to_owned(),
                    matrix_sdk_base::deserialized_responses::RawAnySyncOrStrippedState::Stripped(r) => r.json().get().to_owned(),
                };
                let Ok(v) = serde_json::from_str::<serde_json::Value>(&raw_str) else { continue };
                let Some(pack_images) = v.get("content").and_then(|c| c.get("images")).and_then(|i| i.as_object()) else { continue };
                for (shortcode, image) in pack_images {
                    images.insert(shortcode.clone(), image.clone());
                }
            }
        }
        serde_json::to_string(&serde_json::Value::Object(images)).unwrap_or_default()
    });
    CString::new(json).unwrap_or_default().into_raw()
}

/// Per-shortcode merge for [barechat_get_user_image_pack], factored out into
/// a plain, network-free function so the merge logic gets direct Rust unit
/// coverage (see `user_image_pack_tests` below) — this crate has no
/// mock-Matrix-client test harness (no `matrix-sdk-test` dev-dependency, no
/// `MockClientBuilder` used anywhere in this file), so a test exercising the
/// real FFI function end-to-end isn't practical here the way it might be in
/// matrix-sdk's own test suite. [raw_contents] is each matching account-data
/// event's raw JSON *content* — i.e. already just `{"images": {...}, ...}`,
/// NOT a full `{"type": ..., "content": {...}}` event envelope. That's a
/// real (not incidental) difference from [barechat_get_room_image_pack]'s
/// own merge loop, which parses `v.get("content").and_then(|c|
/// c.get("images"))`: room state's raw JSON comes from
/// `RawAnySyncOrStrippedState::json()`, the full wire event, while account
/// data's raw JSON comes from `Account::account_data_raw`, which internally
/// calls matrix-sdk's own `get_raw_content` helper (matrix-sdk-0.18.0's
/// account.rs) to already strip the `content` wrapper before ever handing it
/// back — so this function reads `v.get("images")` directly, one level
/// shallower than the room-state version.
pub(crate) fn merge_user_image_pack_contents(raw_contents: &[String]) -> String {
    let mut images = serde_json::Map::new();
    for raw_str in raw_contents {
        let Ok(v) = serde_json::from_str::<serde_json::Value>(raw_str) else { continue };
        let Some(pack_images) = v.get("images").and_then(|i| i.as_object()) else { continue };
        for (shortcode, image) in pack_images {
            images.insert(shortcode.clone(), image.clone());
        }
    }
    serde_json::to_string(&serde_json::Value::Object(images)).unwrap_or_default()
}

/// REQ-EMOJI-006: the CURRENT USER's account-wide custom-emoji "image pack"
/// per MSC2545 (`im.ponies.user_emotes`, checked alongside `m.image_pack` —
/// same stable-name fallback [barechat_get_room_image_pack] already does for
/// the room-state half of this same MSC, and for the same reason: ruma-
/// events' own image_pack.rs doc comment says `im.ponies.user_emotes` is
/// "the unstable version of `m.image_pack` in account data events"). No
/// `room_id` parameter — unlike the room-state pack, this account data is
/// genuinely global, the same single pack shared across every room the
/// account is in.
///
/// This crate's Cargo.toml deliberately does NOT enable ruma's
/// `unstable-msc2545` feature, and doesn't need to for this function either
/// (confirmed by reading the vendored source directly, not assumed): that
/// feature only gates ruma-events' *typed* `pub mod image_pack`
/// (`AccountImagePackEventContent`/`RoomImagePackEventContent` — see
/// ruma-events-0.34.0's Cargo.toml `unstable-msc2545 = []` and lib.rs's
/// `#[cfg(feature = "unstable-msc2545")] pub mod image_pack`). Every ruma
/// `*EventType` enum — including `GlobalAccountDataEventType`, the type
/// [matrix_sdk::Account::account_data_raw]/[fetch_account_data] take —
/// always carries a hidden `_Custom(PrivOwnedStr)` variant plus a blanket
/// `impl From<&str>` that falls into it for any string not matching a known
/// static variant (ruma-macros-0.19.0's
/// `events/event_enum/event_type.rs`, generated unconditionally, no feature
/// gate at all — ruma-events' own `_custom.rs` uses exactly this via
/// `self.event_type[..].into()` for `CustomGlobalAccountDataEventContent`).
/// So `"im.ponies.user_emotes".into()` reaches `account_data_raw` as a
/// `GlobalAccountDataEventType::_Custom` with no typed struct needed at
/// all — the same "raw JSON via a string event type, no typed struct"
/// technique [barechat_get_room_image_pack] already uses for room state,
/// just via matrix-sdk's account-data API instead of its room-state one.
///
/// Uses `Account::account_data_raw` (the local, already-synced store) —
/// NOT `Account::fetch_account_data` (a live server round trip), and NOT
/// the fresh-server-fetch pattern [fetch_ignored_user_list] uses for
/// ignore/unignore. Those two both exist for a reason that doesn't apply
/// here: [fetch_ignored_user_list]'s own doc comment explains that a fresh
/// fetch is required there because it's the READ half of a
/// read-modify-write (`set_account_data` never updates the local store
/// itself, only the next `/sync` echoing it back does — a real bug was
/// caught, ignore immediately followed by unignore silently no-opping,
/// from exactly this staleness). This function never writes anything; it's
/// a plain display read (populate the emoji picker/inline-render map), the
/// exact same shape of read [barechat_get_room_image_pack] already does
/// against local room state rather than a live network round trip — so
/// the local store (kept current by ordinary `/sync`, the same mechanism
/// that keeps room state current) is both cheaper (no HTTP round trip on
/// every room open) and perfectly consistent with the room-pack half of
/// this same feature.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_get_user_image_pack(handle: *mut BareChatClient) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let client = match client_or_int(bc) { Ok(c) => c.clone(), Err(_) => return std::ptr::null_mut() };
    let raw_contents: Vec<String> = bc.rt.block_on(async {
        let mut out = Vec::new();
        for event_type in ["im.ponies.user_emotes", "m.image_pack"] {
            if let Ok(Some(raw)) = client.account().account_data_raw(event_type.into()).await {
                out.push(raw.json().get().to_owned());
            }
        }
        out
    });
    let json = merge_user_image_pack_contents(&raw_contents);
    CString::new(json).unwrap_or_default().into_raw()
}

#[cfg(test)]
mod user_image_pack_tests {
    // REQ-EMOJI-006: direct coverage of `merge_user_image_pack_contents`
    // (the pure per-shortcode merge [barechat_get_user_image_pack] delegates
    // to), since this crate has no mock-Matrix-client harness to exercise
    // the FFI function itself end-to-end — see that helper's own doc
    // comment for why a plain function, not a live client, is the testable
    // unit here.
    use super::merge_user_image_pack_contents;

    #[test]
    fn single_event_extracts_its_images_verbatim() {
        let raw = r#"{"images":{"blob_wave":{"url":"mxc://example.org/blobwave"}}}"#.to_owned();
        let merged = merge_user_image_pack_contents(&[raw]);
        let v: serde_json::Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(v.as_object().unwrap().len(), 1);
        assert_eq!(v["blob_wave"]["url"], "mxc://example.org/blobwave");
    }

    #[test]
    fn merges_shortcodes_across_the_unstable_and_stable_event_types() {
        // Realistic shape: one event under the unstable `im.ponies.user_emotes`
        // name, another under the eventual stable `m.image_pack` name — both
        // legitimately present at once (a homeserver/other client migrating).
        let unstable = r#"{"images":{"blob_cat":{"url":"mxc://example.org/blobcat"},"party_parrot":{"url":"mxc://example.org/partyparrot","usage":["emoticon"]}}}"#.to_owned();
        let stable = r#"{"images":{"thumbs_up":{"url":"mxc://example.org/thumbsup"}}}"#.to_owned();
        let merged = merge_user_image_pack_contents(&[unstable, stable]);
        let v: serde_json::Value = serde_json::from_str(&merged).unwrap();
        let obj = v.as_object().unwrap();
        assert_eq!(obj.len(), 3);
        assert_eq!(obj["blob_cat"]["url"], "mxc://example.org/blobcat");
        assert_eq!(obj["party_parrot"]["url"], "mxc://example.org/partyparrot");
        assert_eq!(obj["thumbs_up"]["url"], "mxc://example.org/thumbsup");
    }

    #[test]
    fn later_event_wins_on_shortcode_collision_no_spec_defined_tiebreak() {
        let first = r#"{"images":{"wave":{"url":"mxc://example.org/first"}}}"#.to_owned();
        let second = r#"{"images":{"wave":{"url":"mxc://example.org/second"}}}"#.to_owned();
        let merged = merge_user_image_pack_contents(&[first, second]);
        let v: serde_json::Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(v.as_object().unwrap().len(), 1);
        assert_eq!(v["wave"]["url"], "mxc://example.org/second");
    }

    #[test]
    fn empty_images_object_is_valid_and_contributes_nothing() {
        let empty = r#"{"images":{}}"#.to_owned();
        let real = r#"{"images":{"smile":{"url":"mxc://example.org/smile"}}}"#.to_owned();
        let merged = merge_user_image_pack_contents(&[empty, real]);
        let v: serde_json::Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(v.as_object().unwrap().len(), 1);
        assert_eq!(v["smile"]["url"], "mxc://example.org/smile");
    }

    #[test]
    fn no_account_data_events_at_all_yields_the_empty_object() {
        assert_eq!(merge_user_image_pack_contents(&[]), "{}");
    }

    #[test]
    fn a_malformed_event_is_skipped_not_fatal_to_the_rest() {
        let bad = "not json".to_owned();
        let missing_images_key = r#"{"pack":{"display_name":"My Pack"}}"#.to_owned();
        let good = r#"{"images":{"ok":{"url":"mxc://example.org/ok"}}}"#.to_owned();
        let merged = merge_user_image_pack_contents(&[bad, missing_images_key, good]);
        let v: serde_json::Value = serde_json::from_str(&merged).unwrap();
        assert_eq!(v.as_object().unwrap().len(), 1);
        assert_eq!(v["ok"]["url"], "mxc://example.org/ok");
    }
}

/// REQ-CHAT-052: send a well-formed custom Matrix *state* event to a room —
/// a power-user/debug affordance (advanced settings), distinct from
/// `barechat_send_message` which only ever sends timeline *message* events.
/// [content_json] must be a JSON object (the event's `content`); an empty
/// object `{}` is valid (e.g. to unset a relation, as the space-child
/// functions above do). [state_key] may be empty — the empty string is
/// itself a valid (and common, e.g. `m.room.name`) state key.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_state_event(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_type: *const c_char,
    state_key: *const c_char,
    content_json: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };
    let (et, sk, content) = match parse_state_event_args(
        ffi_core::cstr_arg!(bc, event_type), ffi_core::cstr_arg!(bc, state_key), ffi_core::cstr_arg!(bc, content_json),
    ) {
        Ok(v) => v, Err(e) => return err_json(&e),
    };
    let result = bc.rt.block_on(async {
        room.send_state_event_raw(&et, &sk, content).await.map_err(|e| e.to_string())
    });
    match result {
        Ok(resp) => ok_json(&resp.event_id.to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

/// Validate `barechat_send_state_event`'s inputs (shared with the job twin);
/// the error texts are the ones the blocking call always returned.
pub(crate) fn parse_state_event_args(et: &str, sk: &str, cj: &str) -> Result<(String, String, serde_json::Value), String> {
    if et.trim().is_empty() {
        return Err("event type must not be empty".to_string());
    }
    let content: serde_json::Value = match serde_json::from_str(cj) {
        Ok(serde_json::Value::Object(m)) => serde_json::Value::Object(m),
        Ok(_) => return Err("content must be a JSON object".to_string()),
        Err(e) => return Err(format!("invalid JSON content: {}", e)),
    };
    Ok((et.to_owned(), sk.to_owned(), content))
}

/// Non-blocking twin of `barechat_send_state_event`: returns 0 at once, the
/// send runs as a job under `op` (unique per call), result via
/// `barechat_job_poll` (`{"event_id": ...}`; a failure, including a bad
/// argument, is the job error text the blocking call returned as `{"error"}`).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_state_event_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_type: *const c_char,
    state_key: *const c_char,
    content_json: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = unsafe { cstr(op) }.to_owned();
    let room = match room_or_text(bc, unsafe { cstr(room_id) }) {
        Ok(r) => r, Err(e) => return start_failed_job(bc, &op_name, e),
    };
    let (et, sk, content) = match parse_state_event_args(
        unsafe { cstr(event_type) }, unsafe { cstr(state_key) }, unsafe { cstr(content_json) },
    ) {
        Ok(v) => v, Err(e) => return start_failed_job(bc, &op_name, e),
    };
    spawn_async_job(bc, &op_name, async move {
        let resp = room.send_state_event_raw(&et, &sk, content).await.map_err(|e| e.to_string())?;
        Ok(serde_json::json!({"event_id": resp.event_id.to_string()}).to_string())
    })
}

// ──────────────── location beacon (MSC3489 live location) ────────────────
//
// REQ-CHAT-046/REQ-MISC-006: the pre-existing "share location" flow
// (barechat_send_message called with a plain `m.location` body — see
// chat_view.dart's `_sendLocation`) is a one-shot, manually-entered pin,
// not a continuously-updating "live location" beacon. These three
// functions add the real thing per MSC3489: a per-user `m.beacon_info`
// STATE event announces "I am live-sharing for N ms" (state-keyed to the
// sender's own user id, so each user has at most one active beacon per
// room, matching the MSC's own semantics), and each position update is a
// separate `m.beacon` MESSAGE-LIKE event referencing that state event via
// `m.relates_to: {rel_type: "m.reference", ...}`. Stopping is just another
// `m.beacon_info` state event with `live: false` — there is no separate
// "stop" event type.
//
// MSC3489 itself is still unstable, so — like every other real
// implementation (Element included) — the actual wire event types are
// ruma's `type = "org.matrix.msc3672.beacon_info"`/
// `"org.matrix.msc3672.beacon"` (see ruma-events-0.34's beacon_info.rs/
// beacon.rs doc comments: "the unstable version of `m.beacon_info`
// ([MSC3489])"), not literally `m.beacon_info`/`m.beacon`. Using ruma's
// typed `BeaconInfoEventContent`/`BeaconEventContent` (rather than
// hand-rolled JSON, unlike e.g. `barechat_send_poll_response`) means this
// wire shape is exactly what ruma/other clients expect with no risk of a
// hand-typed field name drifting from the spec.

/// Starts (or restarts) this device's live-location share in a room: sends
/// an `m.beacon_info` state event with `live: true`, state-keyed to the
/// sender's own user id. [description] may be empty (sent as `None`).
/// [timeout_ms] is how long the share should be considered live from now —
/// purely informational for other clients' `is_live()` computation
/// (`live && ts + timeout > now`, per ruma's own `BeaconInfoEventContent`
/// helper); it does NOT stop this device from still sending `m.beacon`
/// updates after it elapses — the Dart-side `LocationBeaconUseCase` is
/// responsible for actually stopping the periodic sampling loop (and
/// calling `barechat_stop_location_beacon`) when the chosen duration is up,
/// same as it does for a manual "Stop sharing" tap. Returns the new state
/// event's id — pass it to `barechat_send_beacon_update` as the `m.beacon`
/// events' relation target.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_start_location_beacon(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    description: *const c_char,
    timeout_ms: i32,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };
    let own_id = match bc.client.as_ref().and_then(|c| c.user_id()) {
        Some(u) => u.to_owned(),
        None => return err_json("not logged in"),
    };
    let desc = ffi_core::cstr_arg!(bc, description).to_owned();
    let description = if desc.trim().is_empty() { None } else { Some(desc) };
    let timeout = Duration::from_millis(timeout_ms.max(0) as u64);
    let content = BeaconInfoEventContent::new(description, timeout, true, None);
    let result = bc.rt.block_on(async move {
        room.send_state_event_for_key(&own_id, content).await.map_err(|e| e.to_string())
    });
    match result {
        Ok(resp) => ok_json(&resp.event_id.to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

/// Sends one `m.beacon` position update relating back to
/// [beacon_info_event_id] (the id `barechat_start_location_beacon`
/// returned). [geo_uri] is a `geo:lat,lon` URI (optionally `;u=accuracy`),
/// the same shape the pre-existing one-shot `m.location` share already
/// uses. A real message-like timeline event, so it gets Megolm encryption
/// for free in an encrypted room via the same `Room::send` path every other
/// typed content (edits, replies, reactions) already uses.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_beacon_update(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    beacon_info_event_id: *const c_char,
    geo_uri: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };
    let event_id = match EventId::parse(ffi_core::cstr_arg!(bc, beacon_info_event_id)) {
        Ok(id) => id, Err(_) => return err_json("invalid beacon_info_event_id"),
    };
    let geo = ffi_core::cstr_arg!(bc, geo_uri).to_owned();
    if geo.trim().is_empty() {
        return err_json("geo_uri must not be empty");
    }
    let content = BeaconEventContent::new(event_id, geo, None);
    let account = bc.account.clone();
    let result = bc.rt.block_on(async move {
        // REQ-E2EE-016: same zero-recipient-device race as ordinary
        // messages applies to beacon updates — this is a real message-like
        // timeline event (see this function's own doc comment), so it gets
        // Megolm-encrypted for an encrypted room exactly like a chat
        // message does, and needs recipients' device lists fresh first.
        ensure_recipient_devices_fresh(&account, &room).await;
        room.send(content).await.map_err(|e| e.to_string())
    });
    match result {
        Ok(inner) => ok_json(&inner.response.event_id.to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

/// Stops this device's active beacon in a room: sends a fresh
/// `m.beacon_info` state event (same per-user state key) with `live:
/// false`. Deliberately does NOT try to read back and preserve the
/// original description/timeout first — ruma's own `is_live()` helper
/// (`live && ts + timeout > now`) is false the moment `live` is false
/// regardless of what ts/timeout accompany it, so every other client
/// correctly sees the share as over either way, and skipping the read
/// avoids a whole extra typed-state-fetch/deserialize round trip (and its
/// error cases — no active beacon found, cache not yet populated, etc.) for
/// a value nothing actually consults.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_stop_location_beacon(
    handle: *mut BareChatClient,
    room_id: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };
    let own_id = match bc.client.as_ref().and_then(|c| c.user_id()) {
        Some(u) => u.to_owned(),
        None => return err_json("not logged in"),
    };
    let content = BeaconInfoEventContent::new(None, Duration::from_secs(0), false, None);
    let result = bc.rt.block_on(async move {
        room.send_state_event_for_key(&own_id, content).await.map_err(|e| e.to_string())
    });
    match result {
        Ok(resp) => ok_json(&resp.event_id.to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}
