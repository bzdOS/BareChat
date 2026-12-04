// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// REQ-CALL-001/002/003, REQ-E2EE-006: send a Matrix VoIP call-signaling
/// event (`m.call.invite` / `m.call.answer` / `m.call.candidates` /
/// `m.call.hangup` / `m.call.reject` / ...) as a real message-like timeline
/// event via `Room::send_raw`. Deliberately NOT `barechat_send_message`,
/// which only knows how to build a `RoomMessageEventContent` and silently
/// falls back to a plain-text message for anything else (see that
/// function's own doc comment) — an `m.call.invite` payload doesn't
/// deserialize as `RoomMessageEventContent`, so routing it through
/// `barechat_send_message` would have shipped a plain-text message reading
/// "invite_call_...", not a real call event.
///
/// This is also where REQ-E2EE-006 (call encryption) actually happens:
/// matrix-sdk-0.18.0's `Room::send_raw` (see `room/futures.rs`,
/// `SendRawMessageLikeEvent::into_future`) checks
/// `room.latest_encryption_state().is_encrypted()` and, if true, runs the
/// event through the SAME Megolm `encrypt_room_event_raw` path used for
/// `m.room.message` before sending it as `m.room.encrypted` — for ANY
/// message-like event type, not just chat messages. So a call's SDP
/// offer/answer/ICE-candidate payloads get real end-to-end encryption for
/// free, with zero special-casing here, as long as the call happens in an
/// encrypted room.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_call_event(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_type: *const c_char,
    content_json: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };
    let et = ffi_core::cstr_arg!(bc, event_type).to_owned();
    let cj = ffi_core::cstr_arg!(bc, content_json);
    if et.trim().is_empty() {
        return err_json("event type must not be empty");
    }
    let content: serde_json::Value = match serde_json::from_str(cj) {
        Ok(serde_json::Value::Object(m)) => serde_json::Value::Object(m),
        Ok(_) => return err_json("content must be a JSON object"),
        Err(e) => return err_json(&format!("invalid JSON content: {}", e)),
    };
    let account = bc.account.clone();
    let result = bc.rt.block_on(async {
        // REQ-E2EE-016/REQ-E2EE-018: same zero-recipient-device race as
        // ordinary messages applies to encrypted call signaling.
        ensure_recipient_devices_fresh(&account, &room).await;
        room.send_raw(&et, content).await.map_err(|e| e.to_string())
    });
    match result {
        Ok(resp) => ok_json(&resp.response.event_id.to_string()),
        Err(e) => { set_err(bc, &e); err_json(&e) }
    }
}

// START_ROOM_REACTION_SENDER
/// purpose: Send one reaction annotation into a room through the same path
///   both reaction FFI entry points use, so an encrypted room gets an
///   encrypted reaction and the two-process probes exercise the product path.
/// input: state: &AccountState - the sending account's state (key-query throttle); room: &Room - the target room; event_id: OwnedEventId - the event
///   being annotated; key: String - the reaction key (an emoji).
/// output: Result<OwnedEventId, String> - the reaction event's id.
/// sideEffects: may refresh the room members' device lists, then sends one event.
// END_ROOM_REACTION_SENDER
pub async fn send_reaction_to_room(
    state: &AccountState,
    room: &Room,
    event_id: ruma::OwnedEventId,
    key: String,
) -> Result<ruma::OwnedEventId, String> {
    // REQ-E2EE-016: same zero-recipient-device race as ordinary messages.
    ensure_recipient_devices_fresh(state, room).await;
    let annotation = Annotation::new(event_id, key);
    room.send(ReactionEventContent::new(annotation))
        .await
        .map(|r| r.response.event_id)
        .map_err(|e| e.to_string())
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_reaction(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
    reaction: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id);
    let eid = ffi_core::cstr_arg!(bc, event_id);
    let react = ffi_core::cstr_arg!(bc, reaction).to_owned();

    let room = match room_or_int(bc, rid) { Ok(r) => r, Err(e) => return e };
    let event_id = match EventId::parse(eid) { Ok(id) => id, Err(_) => return -1 };

    let res = bc.rt.block_on(send_reaction_to_room(&bc.account, &room, event_id, react));
    if let Err(e) = res { set_err(bc, e); -1 } else { 0 }
}

/// Non-blocking twin of `barechat_send_reaction`: returns 0 at once, the send
/// runs as a job under `op` (unique per call), result via `barechat_job_poll`
/// (`{"ok":true}`; any failure is the job error "Reaction failed: <error text>",
/// where the blocking call's -1 became a bare "Reaction failed" on the Dart side).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_reaction_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
    reaction: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let rid = ffi_core::cstr_arg!(bc, room_id);
    let eid = ffi_core::cstr_arg!(bc, event_id);
    let react = ffi_core::cstr_arg!(bc, reaction).to_owned();
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let failed = "Reaction failed".to_string();
    let room = match room_or_int(bc, rid) {
        Ok(r) => r, Err(_) => return start_failed_job(bc, &op_name, failed),
    };
    let event_id = match EventId::parse(eid) {
        Ok(id) => id, Err(_) => return start_failed_job(bc, &op_name, failed),
    };
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        match send_reaction_to_room(&account, &room, event_id, react).await {
            Ok(_) => Ok("{\"ok\":true}".to_string()),
            // Keep the generic kind, append the SDK error text (same "<what>: {e}" shape as
            // other job errors) so the Dart side shows why the send was refused.
            Err(e) => Err(format!("{failed}: {e}")),
        }
    })
}

ffi_core::ffi_room_str2!(BareChatClient, barechat_redact, |room: Room, eid: String, reason: String| async move {
    let eid = EventId::parse(eid).map_err(|_| "invalid event id".to_string())?;
    let r = if reason.is_empty() { None } else { Some(reason.as_str()) };
    room.redact(&eid, r, None).await.map_err(|e| e.to_string())
});

/// Non-blocking twin of `barechat_redact`: returns 0 at once, the redaction
/// runs as a job under `op` (unique per call), result via `barechat_job_poll`
/// (`{"ok":true}`; a failure is the job error text — the matrix-sdk error
/// the blocking call recorded for `barechat_last_error`, or "invalid event
/// id" / "room not found" for argument problems).
#[unsafe(no_mangle)]
pub extern "C" fn barechat_redact_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    event_id: *const c_char,
    reason: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = unsafe { cstr(op) }.to_owned();
    let eid_str = unsafe { cstr(event_id) }.to_owned();
    // The blocking call accepts a null reason (Dart passes nullptr).
    let reason_str = if reason.is_null() { String::new() } else { unsafe { cstr(reason) }.to_owned() };
    let room = match room_or_text(bc, unsafe { cstr(room_id) }) {
        Ok(r) => r, Err(e) => return start_failed_job(bc, &op_name, e),
    };
    let eid = match EventId::parse(eid_str) {
        Ok(id) => id, Err(_) => return start_failed_job(bc, &op_name, "invalid event id".to_string()),
    };
    spawn_async_job(bc, &op_name, async move {
        let r = if reason_str.is_empty() { None } else { Some(reason_str.as_str()) };
        room.redact(&eid, r, None).await.map_err(|e| e.to_string())?;
        Ok("{\"ok\":true}".to_string())
    })
}

ffi_core::ffi_room_str!(BareChatClient, barechat_set_typing, |room: Room, ts: String| async move {
    let typing = ts == "1" || ts == "true";
    room.typing_notice(typing).await
});

// REQ-CHAT-013: sends BOTH the private `m.fully_read` marker (this
// client's own "read up to here" bookmark — never shared with other users)
// AND a public `m.read` receipt (the one Matrix actually federates to other
// members, and the one `barechat_get_receipts` reads back for "Message
// Info"). Previously this only sent `FullyRead`, which is invisible to
// everyone else — so no other client could ever show "seen by" for a
// message this client read, regardless of the 'sendReadReceipts' setting.
ffi_core::ffi_room_str!(BareChatClient, barechat_mark_read, |room: Room, eid: String| async move {
    let eid = EventId::parse(eid).map_err(|_| "invalid event id".to_string())?;
    let receipts = matrix_sdk::room::Receipts::new()
        .fully_read_marker(Some(eid.clone()))
        .public_read_receipt(Some(eid));
    room.send_multiple_receipts(receipts).await.map_err(|e| e.to_string())
});

/// purpose: Threaded read receipt: tell the server the user has read a thread
///   up to `eid`. Sends an `m.read` receipt whose `thread_id` is the thread
///   root (Matrix "Threading": a receipt for an event inside a thread must name
///   the thread, otherwise the server counts the thread as still unread). The
///   main-timeline `m.fully_read` marker is not touched.
/// input: room_id, thread_id (the thread root event id), event_id (the newest
///   event of the thread the user has seen; the root itself for an empty one).
/// output: 0 on success, -1 on error (`barechat_last_error` has the text).
ffi_core::ffi_room_str2!(BareChatClient, barechat_mark_thread_read, |room: Room, thread: String, eid: String| async move {
    let thread = EventId::parse(thread).map_err(|_| "invalid thread id".to_string())?;
    let eid = EventId::parse(eid).map_err(|_| "invalid event id".to_string())?;
    room.send_single_receipt(
        matrix_sdk::ruma::api::client::receipt::create_receipt::v3::ReceiptType::Read,
        ReceiptThread::Thread(thread),
        eid,
    ).await.map_err(|e| e.to_string())
});

/// Build message content with markdown → HTML when formatting detected.
/// [msgtype] preserves the original event's type across an edit (REQ-CHAT-011):
/// without this, editing an `m.emote`/`m.notice` message would silently
/// downgrade it to a plain `m.text` replacement, losing the emote/notice
/// styling the moment it's edited. Unknown/empty msgtypes fall back to text.
pub(crate) fn md_content(text: &str, msgtype: &str) -> RoomMessageEventContentWithoutRelation {
    let html = text
        .replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
        .replace("**", "<b>").replace("~~", "<del>");
    let formatted = html != text;
    match msgtype {
        "m.emote" => if formatted {
            RoomMessageEventContentWithoutRelation::emote_html(text, html)
        } else {
            RoomMessageEventContentWithoutRelation::emote_plain(text)
        },
        "m.notice" => if formatted {
            RoomMessageEventContentWithoutRelation::notice_html(text, html)
        } else {
            RoomMessageEventContentWithoutRelation::notice_plain(text)
        },
        _ => if formatted {
            RoomMessageEventContentWithoutRelation::text_html(text, html)
        } else {
            RoomMessageEventContentWithoutRelation::text_plain(text)
        },
    }
}

/// REQ-CHAT-045: parse the optional `mentions_json` FFI param (a bare
/// `{"user_ids": [...], "room": bool}` object, matching the shape
/// `ChatController._buildMentions` already sends inline on the plain-compose
/// path via `m.mentions`) into a `Mentions`. Null/empty/invalid all mean "no
/// mentions" rather than an error — an edit/reply should never fail just
/// because the mentions metadata couldn't be parsed.
pub(crate) fn mentions_from_json(ptr: *const c_char) -> Option<Mentions> {
    if ptr.is_null() { return None; }
    let s = unsafe { cstr(ptr) };
    if s.is_empty() { return None; }
    serde_json::from_str::<Mentions>(s).ok()
}

/// One room member as `resolve_mentions` sees it (the `user_id` /
/// `display_name` pair of the member JSON the core already hands the UI).
#[derive(Debug, Clone, serde::Deserialize)]
pub(crate) struct MentionMember {
    pub(crate) user_id: String,
    #[serde(default)]
    pub(crate) display_name: Option<String>,
}

/// What `resolve_mentions` found in a message text.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize)]
pub(crate) struct MentionResolution {
    /// Distinct ids of the members the text mentions, in member order.
    pub(crate) user_ids: Vec<String>,
    /// `@token`s that match no member (see `resolve_mentions`).
    pub(crate) unmatched: Vec<String>,
}

/// ECMAScript `\s` (what Dart's `RegExp` uses): the Unicode white space set
/// plus the BOM. Not `char::is_whitespace`, which differs on U+FEFF.
pub(crate) fn is_js_space(c: char) -> bool {
    matches!(c,
        '\t' | '\n' | '\u{0B}' | '\u{0C}' | '\r' | ' ' | '\u{A0}' | '\u{1680}'
        | '\u{2000}'..='\u{200A}' | '\u{2028}' | '\u{2029}' | '\u{202F}'
        | '\u{205F}' | '\u{3000}' | '\u{FEFF}')
}

/// The part of a member id before the first `:`, without a leading `@`.
pub(crate) fn mxid_local_part(user_id: &str) -> &str {
    let rest = user_id.strip_prefix('@').unwrap_or(user_id);
    if user_id.starts_with('@') { rest.split(':').next().unwrap_or("") } else { user_id }
}

/// The single-word `@token`s of `text`: an `@` at the start or right after
/// white space, then `[A-Za-z0-9_][A-Za-z0-9_.-]*` (what the Dart regex
/// `(?:^|(?<=\s))@([A-Za-z0-9_][A-Za-z0-9_.-]*)` found; the regex crate has no
/// look-behind, so this is a scan).
pub(crate) fn mention_tokens(text: &str) -> Vec<String> {
    let chars: Vec<char> = text.chars().collect();
    let mut out = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        let at_boundary = i == 0 || is_js_space(chars[i - 1]);
        if chars[i] == '@' && at_boundary
            && i + 1 < chars.len()
            && (chars[i + 1].is_ascii_alphanumeric() || chars[i + 1] == '_')
        {
            let mut j = i + 2;
            while j < chars.len()
                && (chars[j].is_ascii_alphanumeric() || matches!(chars[j], '_' | '.' | '-'))
            {
                j += 1;
            }
            out.push(chars[i + 1..j].iter().collect());
            i = j;
        } else {
            i += 1;
        }
    }
    out
}

/// REQ-CHAT-045: which room members a message text mentions, and which
/// `@token`s match nobody. Moved here from the Dart `mentionedUserIds` /
/// `unmatchedMentionTokens`, with the same rules:
/// - a member is mentioned when `@<display name>` or `@<mxid local part>`
///   appears anywhere in `text` as a plain SUBSTRING (so `@bob` also matches
///   inside `@bobby`; kept on purpose, it is what the composer's own
///   autocomplete inserts and what senders already rely on);
/// - a token is unmatched when no member's local part equals it (ignoring
///   case), no single-word display name equals it (ignoring case), and no
///   member's display name appears as `@<name>` in `text`; the literal
///   `@room` is never unmatched; each token is reported once, in text order.
pub(crate) fn resolve_mentions(text: &str, members: &[MentionMember]) -> MentionResolution {
    let mut user_ids: Vec<String> = Vec::new();
    for m in members {
        let name = m.display_name.as_deref().unwrap_or("");
        let by_name = !name.is_empty() && text.contains(&format!("@{name}"));
        let local = mxid_local_part(&m.user_id);
        let by_local = !by_name && !local.is_empty() && text.contains(&format!("@{local}"));
        if (by_name || by_local) && !user_ids.contains(&m.user_id) {
            user_ids.push(m.user_id.clone());
        }
    }
    let mut unmatched: Vec<String> = Vec::new();
    for token in mention_tokens(text) {
        let lower = token.to_lowercase();
        if lower == "room" { continue; }
        let recognized = members.iter().any(|m| {
            let local = mxid_local_part(&m.user_id);
            if !local.is_empty() && local.to_lowercase() == lower { return true; }
            let name = match m.display_name.as_deref() {
                Some(n) if !n.is_empty() => n,
                _ => return false,
            };
            if !name.contains(' ') && name.to_lowercase() == lower { return true; }
            // A multi-word name is recognized only for the token that starts
            // it (`@Bob Smith` -> token `Bob`), and only when the whole
            // `@<name>` is in the text; an unrelated token (`@zed`) must not
            // be swallowed just because some other member is mentioned.
            let name_lower = name.to_lowercase();
            match name_lower.strip_prefix(lower.as_str()) {
                Some(rest) => {
                    let continues = rest.chars().next()
                        .is_some_and(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '-'));
                    !continues && text.contains(&format!("@{name}"))
                }
                None => false,
            }
        });
        if !recognized && !unmatched.contains(&token) { unmatched.push(token); }
    }
    MentionResolution { user_ids, unmatched }
}

/// REQ-CHAT-045: FFI face of [resolve_mentions]. Pure: no handle, no network.
/// `members_json` is a JSON array of `{"user_id", "display_name"?}`; returns
/// `{"user_ids": [...], "unmatched": [...]}`, or `{"error": ...}` when
/// either argument is null or the members JSON is not that array.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_resolve_mentions(text: *const c_char, members_json: *const c_char) -> *mut c_char {
    if text.is_null() || members_json.is_null() {
        return to_c_string(&serde_json::json!({"error": "null argument"}).to_string());
    }
    let (text, members) = unsafe { (cstr(text), cstr(members_json)) };
    match serde_json::from_str::<Vec<MentionMember>>(members) {
        Ok(members) => to_c_string(
            &serde_json::to_string(&resolve_mentions(text, &members)).unwrap_or_default(),
        ),
        Err(e) => to_c_string(&serde_json::json!({"error": format!("invalid members json: {e}")}).to_string()),
    }
}

#[cfg(test)]
mod resolve_mentions_tests {
    // covers: REQ-CHAT-045
    use super::*;

    fn members() -> Vec<MentionMember> {
        vec![
            MentionMember { user_id: "@alice:example.org".into(), display_name: Some("Alice".into()) },
            MentionMember { user_id: "@bob:example.org".into(), display_name: Some("Bob Smith".into()) },
            // no display name: matched by local part
            MentionMember { user_id: "@carol:example.org".into(), display_name: None },
        ]
    }
    fn ids(t: &str) -> Vec<String> { resolve_mentions(t, &members()).user_ids }
    fn unmatched(t: &str) -> Vec<String> { resolve_mentions(t, &members()).unmatched }
    fn v(xs: &[&str]) -> Vec<String> { xs.iter().map(|s| s.to_string()).collect() }

    // mentionedUserIds cases
    #[test] fn by_display_name() { assert_eq!(ids("hey @Alice, check this out"), v(&["@alice:example.org"])); }
    #[test] fn by_local_part_without_display_name() { assert_eq!(ids("cc @carol please"), v(&["@carol:example.org"])); }
    #[test] fn multiple_distinct() {
        let got = ids("@Alice and @Bob Smith, thoughts?");
        assert_eq!(got.len(), 2);
        assert!(got.contains(&"@alice:example.org".to_string()) && got.contains(&"@bob:example.org".to_string()));
    }
    #[test] fn unknown_mention_matches_nobody() { assert!(ids("hey @nobody are you there").is_empty()); }
    #[test] fn no_at_returns_empty() { assert!(ids("just a plain message").is_empty()); }

    // unmatchedMentionTokens cases
    #[test] fn typo_is_reported() { assert_eq!(unmatched("hey @Blice are you there"), v(&["Blice"])); }
    #[test] fn display_name_token_is_recognized() { assert!(unmatched("hey @Alice, check this out").is_empty()); }
    #[test] fn local_part_token_is_recognized() { assert!(unmatched("cc @carol please").is_empty()); }
    #[test] fn multi_word_name_in_full_is_recognized() { assert!(unmatched("@Bob Smith, thoughts?").is_empty()); }
    #[test] fn room_is_never_unmatched() { assert!(unmatched("@room please read this").is_empty()); }
    #[test] fn plain_text_has_no_tokens() { assert!(unmatched("just a plain message").is_empty()); }
    #[test] fn several_unmatched_in_order() { assert_eq!(unmatched("cc @nobody and also @nobody2"), v(&["nobody", "nobody2"])); }
    #[test] fn repeated_token_reported_once() { assert_eq!(unmatched("@ghost is that @ghost again"), v(&["ghost"])); }
    #[test] fn at_inside_a_word_is_not_a_token() { assert!(unmatched("reach me at bob@example.org").is_empty()); }

    // rules the Dart code had that the ported cases above do not pin
    #[test] fn substring_semantics_kept() {
        // `@bob` matches inside `@bobby`: deliberate, not a bug to fix here.
        assert_eq!(ids("hi @bobby"), v(&["@bob:example.org"]));
    }
    #[test] fn second_word_of_multi_word_name_alone_is_unmatched() {
        // "Bob Smith" is not matched by a bare `@Smith` (and `@Bob` alone is
        // recognized only because the local part is `bob`).
        assert_eq!(unmatched("@Smith alone"), v(&["Smith"]));
        assert!(unmatched("@Bob alone").is_empty());
    }
    #[test] fn unmatched_token_next_to_a_mentioned_name_is_reported() {
        // a recognized `@Alice` elsewhere in the text must not hide `@zed`
        assert_eq!(unmatched("hey @Alice and @zed"), v(&["zed"]));
        assert_eq!(unmatched("@Bob Smith and @Smith"), v(&["Smith"]));
    }
    #[test] fn token_match_ignores_case() { assert!(unmatched("@ALICE @Carol").is_empty()); }
    #[test] fn token_after_any_js_space() {
        assert_eq!(unmatched("x\u{A0}@ghost y\u{3000}@spook"), v(&["ghost", "spook"]));
    }
    #[test] fn ffi_roundtrip_and_errors() {
        use std::ffi::CString;
        let t = CString::new("hey @Alice and @zed").unwrap();
        let m = CString::new(r#"[{"user_id":"@alice:example.org","display_name":"Alice"}]"#).unwrap();
        let out = barechat_resolve_mentions(t.as_ptr(), m.as_ptr());
        let s = unsafe { CString::from_raw(out) }.into_string().unwrap();
        let j: serde_json::Value = serde_json::from_str(&s).unwrap();
        assert_eq!(j["user_ids"], serde_json::json!(["@alice:example.org"]));
        assert_eq!(j["unmatched"], serde_json::json!(["zed"]));
        let bad = CString::new("{").unwrap();
        let out = barechat_resolve_mentions(t.as_ptr(), bad.as_ptr());
        let s = unsafe { CString::from_raw(out) }.into_string().unwrap();
        assert!(serde_json::from_str::<serde_json::Value>(&s).unwrap().get("error").is_some());
        let out = barechat_resolve_mentions(std::ptr::null(), m.as_ptr());
        assert!(unsafe { CString::from_raw(out) }.into_string().unwrap().contains("error"));
    }
}

/// REQ-MEDIA-044: msgtypes whose content carries an attachment (`url`/
/// `file`/`info`) that a generic text-only edit must never drop. Checked by
/// [barechat_send_edit] to route into the media-preserving branch below
/// instead of [md_content]'s plain/html text builder.
pub(crate) fn is_media_msgtype(msgtype: &str) -> bool {
    matches!(msgtype, "m.image" | "m.video" | "m.file" | "m.audio")
}

/// REQ-MEDIA-044: build the replacement's content for an edit — for a media
/// msgtype, via the original content's own url/file/info (so the attachment
/// survives the edit); for anything else, via `md_content`'s markdown-aware
/// plain/html text builder. Shared by the blocking `barechat_send_edit` and
/// the job-based `barechat_send_edit_start`; the error texts are the ones the
/// blocking call always returned.
pub(crate) fn build_edit_content(text: &str, mt: &str, orig_json: &str) -> Result<RoomMessageEventContentWithoutRelation, String> {
    if is_media_msgtype(mt) {
        let mut data = match serde_json::from_str::<serde_json::Value>(orig_json) {
            Ok(serde_json::Value::Object(m)) => m,
            _ => return Err("editing this message's caption requires the original attachment content".to_string()),
        };
        // `MessageType::new` inserts `body` itself and matches on `msgtype`
        // to deserialize `data` into the real typed content (e.g.
        // `ImageMessageEventContent`, whose `source` field requires `url`
        // or `file` to be present) — neither key belongs in `data`.
        data.remove("body");
        data.remove("msgtype");
        match MessageType::new(mt, text.to_string(), data) {
            Ok(m) => Ok(RoomMessageEventContentWithoutRelation::new(m)),
            Err(e) => Err(format!("invalid original attachment content: {e}")),
        }
    } else {
        Ok(md_content(text, mt))
    }
}

/// Start a job that fails at once with `msg` (same text the blocking twin
/// returns as `{"error": msg}`), for argument problems found before any
/// network work. Returns 0 like a started job.
pub(crate) fn start_failed_job(bc: &BareChatClient, op: &str, msg: String) -> i32 {
    spawn_async_job(bc, op, async move { Err(msg) })
}

/// REQ-MEDIA-044: `original_content_json` is the ORIGINAL event's own
/// content (minus body/msgtype — e.g. `{"url": "mxc://...", "info": {...}}`),
/// required (non-null, non-empty) whenever `msgtype` is a media type.
/// Without this, editing an image/video/file/audio message's caption used
/// to fall straight into md_content's plain-text builder below regardless
/// of the real msgtype, converting the message into a text-only
/// replacement on the server and losing the attachment — the exact bug
/// this param exists to close. Null/empty for a text/emote/notice edit,
/// which has no attachment to preserve and keeps using md_content as
/// before.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_edit(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    edit_event_id: *const c_char,
    new_text: *const c_char,
    msgtype: *const c_char,
    mentions_json: *const c_char,
    original_content_json: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };
    let original_id = ffi_core::cstr_arg!(bc, edit_event_id);
    let text = ffi_core::cstr_arg!(bc, new_text).to_owned();
    let mt_raw = if msgtype.is_null() { "" } else { ffi_core::cstr_arg!(bc, msgtype) };
    let mt = if mt_raw.is_empty() { "m.text" } else { mt_raw };
    // REQ-CHAT-045: an edited message can carry `m.mentions` too, same as a
    // freshly-composed one — previously only `sendText`'s plain-send branch
    // ever attached this field.
    let mentions = mentions_from_json(mentions_json);

    let event_id = match EventId::parse(original_id) {
        Ok(id) => id, Err(_) => return err_json("invalid event_id"),
    };

    let orig_json = if original_content_json.is_null() { "" } else { ffi_core::cstr_arg!(bc, original_content_json) };
    let content = match build_edit_content(&text, mt, orig_json) {
        Ok(c) => c, Err(e) => return err_json(&e),
    };

    let account = bc.account.clone();
    let result = bc.rt.block_on(async {
        let replacement = Replacement::new(event_id.to_owned(), content.clone());
        let event = content.with_relation(Some(Relation::Replacement(replacement)));
        let event = match mentions { Some(m) => event.add_mentions(m), None => event };
        // REQ-E2EE-016: same zero-recipient-device race as ordinary messages.
        ensure_recipient_devices_fresh(&account, &room).await;
        room.send(event).await
    });

    match result {
        Ok(inner) => ok_json(&inner.response.event_id.to_string()),
        Err(e) => { set_err(bc, e); err_json("edit failed") }
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_reply(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    reply_to_event_id: *const c_char,
    text: *const c_char,
    mentions_json: *const c_char,
) -> *mut c_char {
    let bc = handle_mut!(handle, err_json("null client handle"));
    let room = match room_or_string(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return e,
    };
    let reply_id = ffi_core::cstr_arg!(bc, reply_to_event_id);
    let body = ffi_core::cstr_arg!(bc, text).to_owned();
    // REQ-CHAT-045: a reply can carry `m.mentions` too, same as a freshly-
    // composed message — previously only `sendText`'s plain-send branch
    // ever attached this field, so a mention inside a reply relied solely
    // on the legacy display-name-in-body server push rule.
    let mentions = mentions_from_json(mentions_json);

    let account = bc.account.clone();
    let result = bc.rt.block_on(async {
        let event_id = match EventId::parse(reply_id) { Ok(id) => id, Err(_) => return Err("invalid event id".to_string()) };
        let reply = Reply::new(InReplyTo::new(event_id.to_owned()));
        let content = md_content(&body, "m.text")
            .with_relation(Some(Relation::Reply(reply)));
        let content = match mentions { Some(m) => content.add_mentions(m), None => content };
        // REQ-E2EE-016: same zero-recipient-device race as ordinary messages.
        ensure_recipient_devices_fresh(&account, &room).await;
        room.send(content).await.map_err(|e| e.to_string())
    });

    match result {
        Ok(inner) => ok_json(&inner.response.event_id.to_string()),
        Err(e) => { set_err(bc, e); err_json("reply failed") }
    }
}

/// Non-blocking twin of `barechat_send_edit`: same arguments plus `op`,
/// returns 0 at once; the result (`{"event_id"}`, or a job error with the
/// blocking call's error text) arrives through `barechat_job_poll(handle, op)`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_edit_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    edit_event_id: *const c_char,
    new_text: *const c_char,
    msgtype: *const c_char,
    mentions_json: *const c_char,
    original_content_json: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let room = match room_or_text(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return start_failed_job(bc, &op_name, e),
    };
    let original_id = ffi_core::cstr_arg!(bc, edit_event_id);
    let text = ffi_core::cstr_arg!(bc, new_text).to_owned();
    let mt_raw = if msgtype.is_null() { "" } else { ffi_core::cstr_arg!(bc, msgtype) };
    let mt = if mt_raw.is_empty() { "m.text" } else { mt_raw };
    let mentions = mentions_from_json(mentions_json);
    let event_id = match EventId::parse(original_id) {
        Ok(id) => id, Err(_) => return start_failed_job(bc, &op_name, "invalid event_id".to_string()),
    };
    let orig_json = if original_content_json.is_null() { "" } else { ffi_core::cstr_arg!(bc, original_content_json) };
    let content = match build_edit_content(&text, mt, orig_json) {
        Ok(c) => c, Err(e) => return start_failed_job(bc, &op_name, e),
    };
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        let replacement = Replacement::new(event_id.to_owned(), content.clone());
        let event = content.with_relation(Some(Relation::Replacement(replacement)));
        let event = match mentions { Some(m) => event.add_mentions(m), None => event };
        // REQ-E2EE-016: same zero-recipient-device race as ordinary messages.
        ensure_recipient_devices_fresh(&account, &room).await;
        match room.send(event).await {
            Ok(inner) => Ok(serde_json::json!({"event_id": inner.response.event_id.to_string()}).to_string()),
            Err(_) => Err("edit failed".to_string()),
        }
    })
}

/// Non-blocking twin of `barechat_send_reply`: same arguments plus `op`,
/// returns 0 at once; the result arrives through `barechat_job_poll`.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_send_reply_start(
    handle: *mut BareChatClient,
    room_id: *const c_char,
    reply_to_event_id: *const c_char,
    text: *const c_char,
    mentions_json: *const c_char,
    op: *const c_char,
) -> i32 {
    let bc = handle_mut!(handle, -1);
    let op_name = ffi_core::cstr_arg!(bc, op).to_owned();
    let room = match room_or_text(bc, ffi_core::cstr_arg!(bc, room_id)) {
        Ok(r) => r, Err(e) => return start_failed_job(bc, &op_name, e),
    };
    let reply_id = ffi_core::cstr_arg!(bc, reply_to_event_id);
    let body = ffi_core::cstr_arg!(bc, text).to_owned();
    let mentions = mentions_from_json(mentions_json);
    let event_id = match EventId::parse(reply_id) {
        Ok(id) => id, Err(_) => return start_failed_job(bc, &op_name, "invalid event id".to_string()),
    };
    let account = bc.account.clone();
    spawn_async_job(bc, &op_name, async move {
        let reply = Reply::new(InReplyTo::new(event_id.to_owned()));
        let content = md_content(&body, "m.text")
            .with_relation(Some(Relation::Reply(reply)));
        let content = match mentions { Some(m) => content.add_mentions(m), None => content };
        // REQ-E2EE-016: same zero-recipient-device race as ordinary messages.
        ensure_recipient_devices_fresh(&account, &room).await;
        match room.send(content).await {
            Ok(inner) => Ok(serde_json::json!({"event_id": inner.response.event_id.to_string()}).to_string()),
            Err(_) => Err("reply failed".to_string()),
        }
    })
}
