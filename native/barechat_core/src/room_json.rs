// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

// ──────────────── room_to_json ────────────────

pub(crate) fn room_to_json(room: &Room) -> serde_json::Value {
    let room_id = room.room_id().as_str();
    // REQ-ROOM-025: an unnamed room previously fell straight back to the raw
    // room id (e.g. "!abc123:server.org") — matrix-sdk-base's cached
    // computed display name (canonical alias, then a name built from the
    // room's members, e.g. "Alice, Bob", falling all the way back to
    // "Empty Room") is a genuinely "usable name built from its members"
    // per the requirement, and is synchronous/cheap (refilled on every
    // successful sync — see `Room::cached_display_name`'s docs), so this
    // stays a plain fn rather than needing to become async. The raw room id
    // is now only used on the very first sync, before that cache exists.
    //
    // #49: `cached_display_name()`'s OWN alias step could still be
    // bypassed by a stale heroes cache (`num_joined_invited <= 1` for a room
    // that actually has many members), which is how a busy aliased room
    // surfaced as the literal "Empty Room" in daily use. Read the canonical
    // alias straight from the room's state here, BEFORE the cached computed
    // name — the Matrix room-name-calculation order (m.room.name, then
    // m.room.canonical_alias, then heroes) with no stale cache in between.
    let name = room.name().unwrap_or_else(|| {
        room.canonical_alias()
            .map(|a| a.to_string())
            .unwrap_or_else(|| {
                room.cached_display_name()
                    .map(|n| n.to_string())
                    .unwrap_or_else(|| room_id.to_owned())
            })
    });
    let topic = room.topic().unwrap_or_default();
    let avatar_url = room.avatar_url().map(|u| u.to_string());
    let canonical_alias = room.canonical_alias().map(|a| a.to_string());

    let is_space = room.is_space();
    let is_dm = room.is_dm();
    let is_marked_unread = room.is_marked_unread();

    // Matrix join rule (REQ-ROOM-008: surface whether a room is restricted to
    // space members, mirroring how public/invite rules are already exposed).
    let join_rule = room.join_rule().map(|jr| match jr {
        JoinRule::Public => "public".to_string(),
        JoinRule::Invite => "invite".to_string(),
        JoinRule::Private => "private".to_string(),
        JoinRule::Knock => "knock".to_string(),
        JoinRule::Restricted(_) => "restricted".to_string(),
        JoinRule::KnockRestricted(_) => "knock_restricted".to_string(),
        _ => "unknown".to_string(),
    });
    let restricted_allow_room_ids: Vec<String> = room.join_rule().map(|jr| match jr {
        JoinRule::Restricted(r) | JoinRule::KnockRestricted(r) => r.allow.iter()
            .filter_map(|a| match a {
                ruma::room::AllowRule::RoomMembership(m) => Some(m.room_id.to_string()),
                _ => None,
            }).collect(),
        _ => Vec::new(),
    }).unwrap_or_default();

    let counts = room.unread_notification_counts();
    let num_notifications = room.num_unread_notifications();

    let pinned: Vec<String> = room.pinned_event_ids().unwrap_or_default()
        .iter().map(|e| e.to_string()).collect();

    // 0.21: fully_read_event_id() removed; keep None for now (TODO restore)
    let fully_read: Option<String> = None;
    // The read receipt the client's own counts start from, moved by a read on
    // any device; the unread store resets on it.
    let read_marker = room.read_receipts().latest_active.map(|r| r.event_id.to_string());

    let mut last_ts: u64 = 0;
    if let Some(ts) = room.latest_event_timestamp() {
        last_ts = u64::from(ts.get());
    }
    let mut last_event_val = latest_event_value_to_json(&room.latest_event(), room.own_user_id().as_str());
    if room.encryption_state().is_encrypted() && is_plain_edit(&last_event_val) {
        last_event_val = serde_json::Value::Null;
    }

    let member_count = room.joined_members_count();
    // Members whose membership is still `invite` (the room summary's
    // `m.invited_member_count`): people asked in who have not answered yet.
    let invited_member_count = room.invited_members_count();

    let mut obj = serde_json::json!({
        "id": room_id,
        "name": name,
        "topic": topic,
        "avatar_url": avatar_url,
        "canonical_alias": canonical_alias,
        "is_direct_chat": is_dm,
        "is_space": is_space,
        // The room's own state, so no producer of this JSON can omit it:
        // `barechat_get_rooms` (joined rooms only) once wrote none, and the
        // Dart side read a missing field as `unknown` for every room a sync
        // batch did not list. The sync buckets still overwrite it with the
        // bucket a room appeared in (join/invite/leave).
        "membership": room_state_str(room.state()),
        "is_favourite": room.is_favourite(),
        "is_low_priority": room.is_low_priority(),
        // Overwritten with the real value in `room_to_json_async` below —
        // unlike is_favourite/is_low_priority this needs an async store
        // read (see `is_room_archived`'s doc comment), which this sync fn
        // can't perform. Defaults to false here only so a hypothetical
        // future caller of this sync fn on its own gets a safe fallback
        // rather than a missing field.
        "is_archived": false,
        "is_marked_unread": is_marked_unread,
        "join_rule": join_rule,
        "restricted_allow_room_ids": restricted_allow_room_ids,
        "notification_count": counts.notification_count,
        "highlight_count": counts.highlight_count,
        "unread_count": num_notifications,
        "has_new_messages": num_notifications > 0,
        "tags": serde_json::Map::new(),
        "pinned_event_ids": pinned,
        "fully_read": fully_read,
        "read_marker": read_marker,
        "latest_event": last_event_val,
        "latest_event_time": last_ts,
        "member_count": member_count,
        "invited_member_count": invited_member_count,
    });
    obj
}

/// The chat-list `latest_event` object for the SDK's stored latest-event value.
/// `own_user` is the sender of a `LocalHasBeenSent` value, which carries only
/// the content the user sent (no sender, no server timestamp of its own).
pub(crate) fn latest_event_value_to_json(latest: &LatestEventValue, own_user: &str) -> serde_json::Value {
    let Some(ev_id) = latest.event_id() else { return serde_json::Value::Null };
    if let LatestEventValue::Remote(remote) = latest {
        // Enrich with sender/body/msgtype so the Dart layer can build real
        // notification content and skip the user's own messages.
        let raw = remote.kind.raw().json().get().to_owned();
        let sender = remote.kind.raw().get_field::<String>("sender")
            .ok().flatten().unwrap_or_default();
        let mut json = raw_timeline_to_json(&raw, &ev_id.to_string(), &sender);
        mark_arrival(&mut json, matches!(remote.kind, matrix_sdk_common::deserialized_responses::TimelineEventKind::Decrypted(_)));
        json
    } else if let LatestEventValue::LocalHasBeenSent { value, .. } = latest {
        // The store keeps only what the user sent (a restored process has seen
        // no sync echo yet), so rebuild the event the server would have echoed.
        let (content, event_type) = value.content.raw();
        let content: serde_json::Value = serde_json::from_str(content.json().get())
            .unwrap_or(serde_json::Value::Null);
        let raw = serde_json::json!({
            "type": event_type,
            "content": content,
            "event_id": ev_id.to_string(),
            "sender": own_user,
            "origin_server_ts": u64::from(value.timestamp.get()),
        });
        raw_timeline_to_json(&raw.to_string(), &ev_id.to_string(), own_user)
    } else {
        serde_json::json!({"id": ev_id.to_string()})
    }
}

pub(crate) fn raw_timeline_to_json(raw: &str, event_id: &str, sender: &str) -> serde_json::Value {
    let mut body = String::new();
    let mut formatted_body = String::new();
    let mut msgtype = String::new();
    let mut event_type = String::new();
    let mut content = serde_json::Value::Null;
    let mut ts: u64 = 0;
    let mut redacted = false;

    if let Ok(val) = serde_json::from_str::<serde_json::Value>(raw) {
        content = val["content"].clone();
        body = val["content"]["body"].as_str().unwrap_or_default().to_owned();
        formatted_body = val["content"]["formatted_body"].as_str().unwrap_or_default().to_owned();
        msgtype = val["content"]["msgtype"].as_str().unwrap_or_default().to_owned();
        event_type = val["type"].as_str().unwrap_or_default().to_owned();
        ts = val["origin_server_ts"].as_u64().unwrap_or(0);
        // REQ-MOD-003 (bulk room-wide redact): this used to hardcode `false`
        // unconditionally, so every consumer of barechat_get_messages (the
        // pagination this app's whole timeline — and now the bulk-redact
        // full-history scan — is built on) had no way to tell an
        // already-redacted historical event apart from a live one. Fixed
        // using the exact same "redacted_because present, or content
        // stripped to empty" check fetch_story_items()/barechat_get_event
        // already apply for their own redaction honesty (FC #269) — just
        // never applied here before. `content` is empty only for a genuinely
        // redacted event in practice (every real message/reaction/state
        // event this app sends always has at least one content key), so
        // this doesn't misclassify normal events with sparse content.
        let content_empty = val.get("content").and_then(|c| c.as_object()).map(|o| o.is_empty()).unwrap_or(true);
        redacted = val.get("unsigned").and_then(|u| u.get("redacted_because")).is_some() || content_empty;
    }

    let mut out = serde_json::json!({
        "id": event_id,
        "sender_id": sender,
        "body": body,
        "formatted_body": formatted_body,
        "message_type": msgtype,
        "event_type": event_type,
        "origin_server_ts": ts,
        "redacted": redacted,
        "status": "sent",
        "content": content,
    });
    // Threads: the bundled summary a thread root carries and the root a thread
    // reply points at. Present only when the event has them.
    if let Ok(val) = serde_json::from_str::<serde_json::Value>(raw) {
        if let Some(obj) = out.as_object_mut() {
            if let Some(s) = thread_summary_json(&val) { obj.insert("thread_summary".to_owned(), s); }
            if let Some(t) = thread_root_id(&val) { obj.insert("thread_root_id".to_owned(), serde_json::Value::String(t)); }
            // The transaction id the sending device gave this event; the server
            // hands it back in `unsigned` to that device only, so it appears on
            // the own account's events and names the local echo of the same send.
            if let Some(t) = val.get("unsigned").and_then(|u| u.get("transaction_id")).and_then(|t| t.as_str()) {
                obj.insert("transaction_id".to_owned(), serde_json::Value::String(t.to_owned()));
            }
            // A state event is told by its `state_key`; one that took the place
            // of an earlier one is not the first of its kind in the room.
            if let Some(k) = val.get("state_key").and_then(|k| k.as_str()) {
                obj.insert("state_key".to_owned(), serde_json::Value::String(k.to_owned()));
                let replaces = val.get("unsigned")
                    .is_some_and(|u| u.get("replaces_state").is_some() || u.get("prev_content").is_some());
                if replaces { obj.insert("replaces_state".to_owned(), serde_json::Value::Bool(true)); }
            }
        }
    }
    out
}

#[cfg(test)]
mod transaction_id_json_tests {
    use super::timeline_event_json;

    #[test]
    fn a_state_event_says_its_key_and_whether_it_replaced_one() {
        let first = timeline_event_json(r#"{"type":"m.room.encryption","event_id":"$e","sender":"@a:s","state_key":"","content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#);
        assert_eq!(first["state_key"], "");
        assert!(first.get("replaces_state").is_none(), "{first}");
        for unsigned in [r#"{"replaces_state":"$e"}"#, r#"{"prev_content":{}}"#] {
            let again = timeline_event_json(&format!(r#"{{"type":"m.room.encryption","event_id":"$f","sender":"@a:s","state_key":"","content":{{"algorithm":"m.megolm.v1.aes-sha2"}},"unsigned":{unsigned}}}"#));
            assert_eq!(again["replaces_state"], true, "{again}");
        }
        let message = timeline_event_json(r#"{"type":"m.room.encryption","event_id":"$m","sender":"@a:s","content":{"x":1}}"#);
        assert!(message.get("state_key").is_none(), "{message}");
    }

    #[test]
    fn own_event_with_unsigned_transaction_id_carries_it() {
        let raw = r#"{"type":"m.room.message","event_id":"$a","sender":"@me:s","origin_server_ts":5,
            "content":{"msgtype":"m.text","body":"x"},"unsigned":{"transaction_id":"txn-1"}}"#;
        assert_eq!(timeline_event_json(raw)["transaction_id"], serde_json::json!("txn-1"));
    }

    #[test]
    fn event_without_one_has_no_key() {
        let raw = r#"{"type":"m.room.message","event_id":"$a","sender":"@o:s","origin_server_ts":5,
            "content":{"msgtype":"m.text","body":"x"},"unsigned":{"age":3}}"#;
        assert!(timeline_event_json(raw).get("transaction_id").is_none());
    }
}

/// Convert one raw sync-timeline [`TimelineEvent`] (decrypted, UTD, or
/// plaintext — same three-way match `barechat_get_event` uses) to the same
/// JSON shape [`raw_timeline_to_json`] produces. Used to build each poll's
/// `new_events` list: the per-room "latest_event" field only ever carries
/// the SINGLE most-recent event, so anything sent between two poll cycles
/// (e.g. several `m.call.candidates` events fired in a burst while trickling
/// ICE candidates) would otherwise be silently skipped. `new_events` instead
/// carries every message-like event this room's timeline update contains,
/// in order — needed for real-time call signaling (REQ-CALL-002/003,
/// REQ-E2EE-006) but generically useful for any consumer that cares about
/// more than just the newest event.
pub fn timeline_event_to_json(ev: &matrix_sdk_common::deserialized_responses::TimelineEvent) -> Option<serde_json::Value> {
    let raw_str = match &ev.kind {
        matrix_sdk_common::deserialized_responses::TimelineEventKind::PlainText { event } |
        matrix_sdk_common::deserialized_responses::TimelineEventKind::UnableToDecrypt { event, .. } =>
            event.json().get().to_owned(),
        matrix_sdk_common::deserialized_responses::TimelineEventKind::Decrypted(d) =>
            d.event.json().get().to_owned(),
    };
    // A parse miss must not delete the event. This used to be `.ok()?`, and
    // the `filter_map` at the `barechat_get_messages` call site turned that
    // `None` into a shorter — or empty — page with nothing logged anywhere: the
    // room then rendered as "no messages yet" while the server had sent every
    // one of them. `raw_timeline_to_json` already degrades one field at a time,
    // so an event we cannot read whole is still better shown than dropped.
    let mut json = timeline_event_json(&raw_str);
    if let matrix_sdk_common::deserialized_responses::TimelineEventKind::UnableToDecrypt { utd_info, .. } = &ev.kind {
        if let Some(obj) = json.as_object_mut() {
            obj.insert("utd_reason".to_owned(), serde_json::Value::String(utd_reason_label(&utd_info.reason).to_owned()));
        }
    }
    mark_arrival(&mut json, matches!(ev.kind, matrix_sdk_common::deserialized_responses::TimelineEventKind::Decrypted(_)));
    // Whether the push rules evaluated for this event carry the highlight
    // tweak (an @mention of the own user, or a keyword rule). This is what
    // "mentions only" rooms notify on; the client no longer searches the body
    // for the user id.
    if let Some(obj) = json.as_object_mut() {
        obj.insert(
            "highlight".to_owned(),
            serde_json::Value::Bool(push_actions_highlight(ev.push_actions())),
        );
    }
    Some(json)
}

/// purpose: Record on a server event how it arrived, as `was_encrypted`:
///   true for a decrypted one (which also proves its room is encrypted,
///   whatever the room's own flag says yet), false for a message that came in
///   clear. No key on anything else (state, undecryptable, redacted), and
///   nothing here is called for an event made on this device.
pub(crate) fn mark_arrival(json: &mut serde_json::Value, decrypted: bool) {
    let message = matches!(
        json.get("event_type").and_then(|t| t.as_str()),
        Some("m.room.message" | "m.sticker" | "m.poll.start" | "org.matrix.msc3381.poll.start")
    ) && json.get("redacted").and_then(|r| r.as_bool()) != Some(true);
    if let Some(obj) = json.as_object_mut() {
        if decrypted || message {
            obj.insert("was_encrypted".to_owned(), serde_json::Value::Bool(decrypted));
        }
    }
}

/// True for an event that is known to have arrived in clear.
fn arrived_plain(e: &serde_json::Value) -> bool {
    e.get("was_encrypted").and_then(|v| v.as_bool()) == Some(false)
}

/// True for a replacement that arrived in clear.
pub(crate) fn is_plain_edit(e: &serde_json::Value) -> bool {
    is_replace_event(e) && arrived_plain(e)
}

/// The events of a delta a preview may use: in an encrypted room an edit that
/// came in clear counts only when its target is here and came in clear too.
pub(crate) fn preview_events_of_room(mut events: Vec<serde_json::Value>, encrypted: bool) -> Vec<serde_json::Value> {
    if encrypted {
        let clear: Vec<serde_json::Value> =
            events.iter().filter(|e| arrived_plain(e)).filter_map(|e| e.get("id").cloned()).collect();
        events.retain(|e| {
            !is_plain_edit(e)
                || e.pointer("/content/m.relates_to/event_id").is_some_and(|t| clear.contains(t))
        });
    }
    events
}

/// purpose: True when any of an event's push actions is the highlight tweak.
///   `None` (the actions were never computed) is not a highlight.
pub(crate) fn push_actions_highlight(actions: Option<&[ruma::push::Action]>) -> bool {
    actions.is_some_and(|a| a.iter().any(|x| x.is_highlight()))
}

#[cfg(test)]
mod was_encrypted_tests {
    use super::timeline_event_to_json;
    use matrix_sdk_common::deserialized_responses::TimelineEvent;

    #[test]
    fn a_message_in_clear_says_so() {
        let raw = ruma::serde::Raw::from_json_string(r#"{"type":"m.room.message","event_id":"$p:s","sender":"@o:s","origin_server_ts":5,"content":{"msgtype":"m.text","body":"x"}}"#.to_owned()).unwrap();
        let j = timeline_event_to_json(&TimelineEvent::from_plaintext(raw)).expect("json");
        assert_eq!(j["was_encrypted"], false, "{j}");
    }

    #[test]
    fn only_server_messages_carry_the_mark() {
        for ty in ["m.room.member", "m.room.encrypted", "m.reaction"] {
            let mut j = serde_json::json!({"event_type": ty});
            super::mark_arrival(&mut j, false);
            assert!(j.get("was_encrypted").is_none(), "{j}");
        }
        let mut gone = serde_json::json!({"event_type": "m.room.message", "redacted": true});
        super::mark_arrival(&mut gone, false);
        assert!(gone.get("was_encrypted").is_none(), "{gone}");
    }

    #[test]
    fn a_preview_keeps_the_encrypted_text_under_an_edit_in_clear() {
        let message = |sealed: bool| serde_json::json!({"id": "$m", "event_type": "m.room.message", "was_encrypted": sealed});
        let edit = serde_json::json!({"id": "$e", "event_type": "m.room.message", "was_encrypted": false,
            "content": {"m.relates_to": {"rel_type": "m.replace", "event_id": "$m"}}});
        let kept = |events: Vec<serde_json::Value>, room: bool| super::preview_events_of_room(events, room).len();
        assert_eq!(kept(vec![message(true), edit.clone()], true), 1);
        assert_eq!(kept(vec![edit.clone()], true), 0);
        assert_eq!(kept(vec![message(false), edit.clone()], true), 2);
        assert_eq!(kept(vec![message(true), edit], false), 2);
    }
}

#[cfg(test)]
mod push_highlight_tests {
    use super::push_actions_highlight;
    use ruma::push::{Action, HighlightTweakValue, SoundTweakValue, Tweak};

    #[test]
    fn highlight_tweak_is_a_highlight() {
        let a = [Action::Notify, Action::SetTweak(Tweak::Highlight(HighlightTweakValue::Yes))];
        assert!(push_actions_highlight(Some(&a)));
    }

    #[test]
    fn notify_without_the_tweak_is_not() {
        let a = [Action::Notify, Action::SetTweak(Tweak::Sound(SoundTweakValue::Default)),
                 Action::SetTweak(Tweak::Highlight(HighlightTweakValue::No))];
        assert!(!push_actions_highlight(Some(&a)));
    }

    #[test]
    fn never_computed_or_empty_is_not() {
        assert!(!push_actions_highlight(None));
        assert!(!push_actions_highlight(Some(&[])));
    }
}

/// purpose: The push actions of one event as the JSON the client reads:
///   `{"notify": bool, "highlight": bool, "sound": string|null}`. `notify` is
///   true when any action is `notify`; an empty list (a `dont_notify` rule, a
///   muted room) is therefore not a notification. `sound` is the sound tweak's
///   name (`"default"` or the custom sound id), null when the rule has none.
pub(crate) fn notify_actions_json(actions: &[ruma::push::Action]) -> serde_json::Value {
    let sound = actions.iter().find_map(|a| a.sound()).and_then(|s| serde_json::to_value(s).ok());
    serde_json::json!({
        "notify": actions.iter().any(|a| a.should_notify()),
        "highlight": actions.iter().any(|a| a.is_highlight()),
        "sound": sound.filter(|v| v.is_string()),
    })
}

/// purpose: Evaluate one raw event against a ruleset in a room context, the
///   same call the SDK makes for every synced event (`PushContext::for_event`).
pub(crate) async fn evaluate_event_actions(
    ruleset: &ruma::push::Ruleset,
    ctx: &ruma::push::PushConditionRoomCtx,
    event: &ruma::serde::Raw<ruma::events::AnySyncTimelineEvent>,
) -> Vec<ruma::push::Action> {
    ruleset.get_actions(event, ctx).await.to_vec()
}

#[cfg(test)]
mod notify_actions_tests {
    use super::{evaluate_event_actions, notify_actions_json};
    use ruma::push::{
        Action, NewPushRule, NewSimplePushRule, PushConditionRoomCtx, Ruleset, Tweak,
    };
    use ruma::serde::Raw;
    use ruma::{owned_room_id, owned_user_id, room_id, user_id, uint};
    use serde_json::json;

    const ME: &str = "@me:s";

    fn ctx(room: &str, members: u64) -> PushConditionRoomCtx {
        PushConditionRoomCtx::new(
            ruma::RoomId::parse(room).unwrap(),
            members.try_into().unwrap(),
            owned_user_id!("@me:s"),
            "Me".to_owned(),
        )
    }

    fn msg(body: &str, mentions: Option<serde_json::Value>) -> Raw<ruma::events::AnySyncTimelineEvent> {
        let mut content = json!({"msgtype": "m.text", "body": body});
        if let Some(m) = mentions { content["m.mentions"] = m; }
        let v = json!({
            "type": "m.room.message", "event_id": "$e:s", "sender": "@o:s",
            "origin_server_ts": 1, "content": content,
        });
        Raw::new(&v).unwrap().cast_unchecked()
    }

    async fn eval(rs: &Ruleset, room: &str, members: u64, ev: &Raw<ruma::events::AnySyncTimelineEvent>) -> serde_json::Value {
        notify_actions_json(&evaluate_event_actions(rs, &ctx(room, members), ev).await)
    }

    fn muted(room: &str) -> Ruleset {
        let mut rs = Ruleset::server_default(user_id!("@me:s"));
        // what set_room_notification_mode(Mute) writes for a plain room: a room
        // rule with no actions
        rs.insert(
            NewPushRule::Room(NewSimplePushRule::new(ruma::RoomId::parse(room).unwrap(), vec![])),
            None, None,
        ).unwrap();
        rs
    }

    #[tokio::test]
    async fn default_group_message_notifies_without_highlight() {
        let rs = Ruleset::server_default(user_id!("@me:s"));
        let r = eval(&rs, "!g:s", 5, &msg("hello all", None)).await;
        assert_eq!(r["notify"], true);
        assert_eq!(r["highlight"], false);
    }

    #[tokio::test]
    async fn mention_highlights() {
        let rs = Ruleset::server_default(user_id!("@me:s"));
        let r = eval(&rs, "!g:s", 5, &msg("hi", Some(json!({"user_ids": [ME]})))).await;
        assert_eq!(r["notify"], true);
        assert_eq!(r["highlight"], true);
    }

    #[tokio::test]
    async fn muted_room_does_not_notify() {
        let rs = muted("!g:s");
        let r = eval(&rs, "!g:s", 5, &msg("hello all", None)).await;
        assert_eq!(r["notify"], false);
        assert_eq!(r["highlight"], false);
        // a rule for another room does not mute this one
        let other = eval(&rs, "!other:s", 5, &msg("hello all", None)).await;
        assert_eq!(other["notify"], true);
    }

    #[tokio::test]
    async fn mention_in_a_muted_room_still_notifies() {
        // Matrix spec order: the override .m.rule.is_user_mention outranks room rules.
        let rs = muted("!g:s");
        let r = eval(&rs, "!g:s", 5, &msg("hi", Some(json!({"user_ids": [ME]})))).await;
        assert_eq!(r["notify"], true);
        assert_eq!(r["highlight"], true);
    }

    #[test]
    fn sound_is_reported_by_name() {
        let a = [Action::Notify, Action::SetTweak(Tweak::Sound(ruma::push::SoundTweakValue::Default))];
        assert_eq!(notify_actions_json(&a)["sound"], "default");
        assert_eq!(notify_actions_json(&[Action::Notify])["sound"], serde_json::Value::Null);
        assert_eq!(notify_actions_json(&[])["notify"], false);
    }
}

/// Stable, SDK-independent label for why an event could not be decrypted,
/// emitted as `utd_reason` in the event JSON (Dart never sees SDK enum names):
/// - `"waiting"`: the room key is merely missing and may still arrive
///   (`MissingMegolmSession` without a withheld code, `UnknownMegolmMessageIndex`)
///   -- exactly the SDK's own `is_missing_room_key()`.
/// - `"unavailable"`: the key will not arrive: the sender withheld it on purpose
///   (`MissingMegolmSession` with a withheld code: unverified device, not in the
///   room when sent, blacklisted ...) or the sender's identity is not trusted
///   (`SenderIdentityNotTrusted`).
/// - `"unknown"`: anything else (malformed event, MAC failure, unknown reason);
///   Dart treats it as an absent reason, i.e. the pre-existing text.
pub(crate) fn utd_reason_label(r: &matrix_sdk_common::deserialized_responses::UnableToDecryptReason) -> &'static str {
    use matrix_sdk_common::deserialized_responses::UnableToDecryptReason as R;
    match r {
        R::MissingMegolmSession { withheld_code: None } | R::UnknownMegolmMessageIndex => "waiting",
        R::MissingMegolmSession { withheld_code: Some(_) } | R::SenderIdentityNotTrusted(_) => "unavailable",
        _ => "unknown",
    }
}

/// The conversion half of [`timeline_event_to_json`], split out so it can be
/// tested without a `TimelineEvent`: a raw event that does not parse must still
/// come out the other end as a JSON value, because the caller's `filter_map`
/// drops whatever arrives as `None` — silently, with no log line anywhere.
pub(crate) fn timeline_event_json(raw_str: &str) -> serde_json::Value {
    let val: serde_json::Value =
        serde_json::from_str(raw_str).unwrap_or(serde_json::Value::Null);
    let event_id = val.get("event_id").and_then(|v| v.as_str()).unwrap_or_default().to_owned();
    let sender = val.get("sender").and_then(|v| v.as_str()).unwrap_or_default().to_owned();
    raw_timeline_to_json(raw_str, &event_id, &sender)
}

// START_PREVIEW_EVENT_FROM_DELTA
/// purpose: Pick the event of a sync timeline delta that should stand for the
///   room's chat-list preview, as the text a client shows for the room's last
///   message. The last event wins, except:
///   - a trailing `m.reaction` only annotates another event, so the annotated
///     event is the candidate (`None` when it is not in this delta: nothing
///     here is worth previewing and the caller's existing `latest_event` stays);
///   - a trailing `m.replace` edit is not a message of its own, so the candidate
///     is the last real message (`m.room.message`, `m.room.encrypted`,
///     `m.sticker`) before it; when the delta has none, the edit itself stands in.
///   Whatever the candidate is, the LATEST `m.replace` of the delta that targets
///   it from the same sender (Matrix spec: edits by anyone else are invalid)
///   replaces its body with the edit's `m.new_content.body` (no leading "* ").
///   The candidate keeps its own id, sender and `origin_server_ts`, so the
///   caller's latest_event_time guard behaves as for the unedited message.
///   Edits that target an older message do not touch the preview.
/// input: events: &[serde_json::Value] - this delta's events in
///   `timeline_event_to_json` shape, oldest first.
/// output: Option<serde_json::Value> - the preview event, or `None`.
/// sideEffects: none
// END_PREVIEW_EVENT_FROM_DELTA
pub(crate) fn preview_event_from_delta(events: &[serde_json::Value]) -> Option<serde_json::Value> {
    let etype = |e: &serde_json::Value| e.get("event_type").and_then(|t| t.as_str()).unwrap_or("").to_owned();
    let last = events.last()?;
    let cand_idx = if etype(last) == "m.reaction" {
        let target = last
            .pointer("/content/m.relates_to/event_id")
            .and_then(|v| v.as_str())?;
        events
            .iter()
            .rposition(|e| e.get("id").and_then(|v| v.as_str()) == Some(target))?
    } else if is_replace_event(last) {
        let is_message = |e: &serde_json::Value| {
            !is_replace_event(e) && matches!(etype(e).as_str(), "m.room.message" | "m.room.encrypted" | "m.sticker")
        };
        match events.iter().rposition(is_message) {
            Some(i) => i,
            None => return Some(last.clone()),
        }
    } else {
        events.len() - 1
    };
    let cand = &events[cand_idx];
    let cand_id = cand.get("id").and_then(|v| v.as_str());
    let cand_sender = cand.get("sender_id").and_then(|v| v.as_str());
    let edit = events
        .iter()
        .enumerate()
        .skip(cand_idx + 1)
        .filter(|(_, e)| {
            is_replace_event(e)
                && cand_id.is_some()
                && e.pointer("/content/m.relates_to/event_id").and_then(|v| v.as_str()) == cand_id
                && e.get("sender_id").and_then(|v| v.as_str()) == cand_sender
                && (!arrived_plain(e) || arrived_plain(cand))
        })
        .max_by_key(|(i, e)| (e.get("origin_server_ts").and_then(|t| t.as_u64()).unwrap_or(0), *i))
        .map(|(_, e)| e);
    let mut out = cand.clone();
    if let Some(e) = edit {
        out["body"] = serde_json::json!(preview_body_of(e));
        // The original's formatted text is the unedited one: never show it.
        out["formatted_body"] = serde_json::json!(e
            .pointer("/content/m.new_content/formatted_body")
            .and_then(|v| v.as_str())
            .unwrap_or_default());
    }
    Some(out)
}

/// True for an `m.replace` edit event (`content.m.relates_to.rel_type`).
// Matrix spec (event replacements): an `m.replace` event is an edit of an
// earlier event, not a message of its own, so it must not stand for the room.
pub(crate) fn is_replace_event(e: &serde_json::Value) -> bool {
    e.pointer("/content/m.relates_to/rel_type").and_then(|v| v.as_str()) == Some("m.replace")
}

/// The JSON stored as a room's `latest_event`: `ev` itself, except an edit,
/// whose `body` is replaced by its `m.new_content` body (no leading "* ").
pub(crate) fn preview_event_value(ev: &serde_json::Value) -> serde_json::Value {
    let mut v = ev.clone();
    if is_replace_event(ev) {
        v["body"] = serde_json::json!(preview_body_of(ev));
    }
    v
}

/// The text a preview should show for `ev`: for an edit its `m.new_content`
/// body, otherwise the event's own `body`.
pub(crate) fn preview_body_of(ev: &serde_json::Value) -> String {
    if is_replace_event(ev) {
        if let Some(b) = ev.pointer("/content/m.new_content/body").and_then(|v| v.as_str()) {
            return b.to_owned();
        }
        let b = ev.get("body").and_then(|v| v.as_str()).unwrap_or_default();
        return b.strip_prefix("* ").unwrap_or(b).to_owned();
    }
    ev.get("body").and_then(|v| v.as_str()).unwrap_or_default().to_owned()
}

// START_PREVIEW_EVENTS_WITHOUT_IGNORED
/// purpose: The preview candidates after dropping events sent by ignored users, so the chat
///   list never previews a message the timeline already hides. The ids come from the single
///   core read point (`social::ignored_user_ids`); the Dart side does not repeat this filter.
/// input: events: this sync delta in `timeline_event_to_json` shape, oldest first;
///   ignored: the account's ignored user ids.
/// output: the events whose sender is not in `ignored`; no sender is kept.
/// sideEffects: none.
// END_PREVIEW_EVENTS_WITHOUT_IGNORED
pub(crate) fn preview_events_without_ignored(
    events: &[serde_json::Value],
    ignored: &[String],
) -> Vec<serde_json::Value> {
    events
        .iter()
        .filter(|e| {
            e.get("sender")
                .or_else(|| e.get("sender_id"))
                .and_then(|v| v.as_str())
                .map_or(true, |s| !ignored.iter().any(|u| u == s))
        })
        .cloned()
        .collect()
}

#[cfg(test)]
mod preview_ignored_tests {
    use super::*;
    use serde_json::json;

    fn msg(id: &str, sender: &str, body: &str) -> serde_json::Value {
        json!({"event_id": id, "sender": sender, "sender_id": sender,
               "event_type": "m.room.message", "body": body, "origin_server_ts": 1})
    }

    #[test]
    fn preview_hides_ignored_sender_and_restores_on_unignore() {
        let ev = vec![msg("$a", "@alice:x", "kept"), msg("$b", "@bob:x", "hidden")];
        let ignored = vec!["@bob:x".to_owned()];
        let filtered = preview_events_without_ignored(&ev, &ignored);
        assert_eq!(filtered.len(), 1);
        assert_eq!(preview_event_value(&preview_event_from_delta(&filtered).unwrap())["body"], "kept");
        let restored = preview_events_without_ignored(&ev, &[]);
        assert_eq!(preview_event_value(&preview_event_from_delta(&restored).unwrap())["body"], "hidden");
    }
}

// ──────────────── space hierarchy helpers ────────────────

/// Direct server fetch (`GET .../state`) of a space's live `m.space.child`
/// events, bypassing the local sync cache entirely. Deliberately NOT backed
/// by `room.get_state_events()` (the local cache, as used by e.g.
/// `barechat_get_state_event` for custom emoji): a caller here is almost
/// always right after add/remove/suggest-toggle (see space_browser.dart's
/// `_load()`), and the local cache only reflects a state write once the next
/// background sync happens to pick it up. A direct fetch gives
/// read-after-write consistency instead of a stale/empty list — verified by
/// the E2E check, which failed with an empty list here before this fetched
/// from the server directly. Events with empty `content` (a removed
/// relation) are already filtered out.
pub(crate) async fn fetch_space_child_events(client: &Client, space_id: &RoomId) -> Vec<serde_json::Value> {
    try_fetch_space_child_events(client, space_id).await.unwrap_or_default()
}

async fn try_fetch_space_child_events(client: &Client, space_id: &RoomId) -> Option<Vec<serde_json::Value>> {
    let req = ruma::api::client::state::get_state_events::v3::Request::new(space_id.to_owned());
    let events = match client.send(req).await {
        Ok(resp) => resp.room_state,
        Err(_) => return None,
    };
    let mut out = Vec::new();
    for ev in &events {
        let Ok(v) = serde_json::from_str::<serde_json::Value>(ev.json().get()) else { continue };
        if v.get("type").and_then(|t| t.as_str()) != Some("m.space.child") { continue; }
        let has_content = v.get("content").and_then(|c| c.as_object()).is_some_and(|o| !o.is_empty());
        if !has_content { continue; }
        out.push(v);
    }
    Some(out)
}

/// The room ids a space lists as children in the stored state: no network.
/// The store can lag behind the server (see [`fetch_space_child_events`]), so
/// a caller that shows this first refreshes it in the background.
pub(crate) async fn stored_space_children_ids(room: &Room) -> Vec<String> {
    use matrix_sdk_base::deserialized_responses::RawAnySyncOrStrippedState;
    let kind = matrix_sdk::ruma::events::StateEventType::SpaceChild;
    let stored = room.get_state_events(kind).await.unwrap_or_default();
    let events = stored.iter().filter_map(|ev| {
        let raw = match ev {
            RawAnySyncOrStrippedState::Sync(r) => r.json().get(),
            RawAnySyncOrStrippedState::Stripped(r) => r.json().get(),
        };
        serde_json::from_str::<serde_json::Value>(raw).ok()
    });
    child_ids(events)
}

/// The state keys of the `m.space.child` events that still carry content (an
/// empty one is a removed relation).
fn child_ids(events: impl Iterator<Item = serde_json::Value>) -> Vec<String> {
    events
        .filter(|v| v.get("content").and_then(|c| c.as_object()).is_some_and(|o| !o.is_empty()))
        .filter_map(|v| v.get("state_key").and_then(|s| s.as_str()).map(str::to_owned))
        .filter(|s| !s.is_empty())
        .collect()
}

/// The room ids a space currently lists as children via `m.space.child`.
/// Caller (`room_to_json_async`) already gates this on `is_space` (the
/// REQ-ROOM-044 presence check below), so this no longer re-checks
/// `room.is_space()` itself — see that check's own doc comment for why a
/// bare `room.is_space()` gate here would silently hide every space's
/// children against the real target homeserver.
/// `None` when the server did not answer: the caller keeps what it had.
pub(crate) async fn space_children_ids(client: &Client, room: &Room) -> Option<Vec<String>> {
    let events = try_fetch_space_child_events(client, room.room_id()).await?;
    Some(child_ids(events.into_iter()))
}

/// REQ-ROOM-044: the custom state-event marker (empty state key, non-empty
/// content) `barechat_create_space` sends right after the space room itself
/// is created — the SPACE analogue of `STORY_ROOM_MARKER_TYPE` below. See
/// `room_has_type_marker`'s doc comment for the shared mechanism and why a
/// marker replaces `creation_content.type`/`room.is_space()` here.
pub(crate) const SPACE_ROOM_MARKER_TYPE: &str = "im.barechat.space_room";

/// REQ-ROOM-044: detects a room's application-defined "special type" by the
/// PRESENCE of a dedicated custom state event ([marker_type], sent with an
/// empty state key — see `barechat_add_space_child`'s `m.space.child` for
/// the identical shape) rather than by reading `creation_content.type` back
/// (`room.room_type()`/`Room::is_space()`, which reads the identical field —
/// matrix-sdk-base-0.18.0 `room/mod.rs:153-155`).
///
/// WHY a marker at all: this app's real target homeserver (127.0.0.1:8449,
/// mrgd's — not ours, its behavior can't be reconfigured to make a test
/// pass) silently drops creation_content's `type` key for every room it
/// creates, for any value (custom or the Matrix spec's own `m.space`), so
/// `room.room_type()` never resolves against it — proven three independent
/// ways in `room_type_never_resolves_against_real_homeserver` below
/// (REQ-ROOM-035's audit). `m.space.child`/`m.space.parent` already prove a
/// plain custom state event DOES persist correctly and sync down to every
/// member — including a fresh client/session with no prior local cache —
/// against this exact homeserver, so the same shape replaces
/// `creation_content.type` here instead of inventing a new mechanism.
///
/// WHY the `fallback_room_type` check stays, and is checked SECOND: (a) a
/// room created by an older BareChat build predates this marker and never
/// got one, and (b) a genuinely spec-compliant homeserver that DOES persist
/// `creation_content.type` correctly should still be recognized — this app
/// has no such homeserver to test against today, but nothing about the
/// marker fix assumes every homeserver has this defect, so the old field is
/// kept as a fallback rather than dropped. Either signal being present is
/// sufficient; the marker is checked first since it is the one guaranteed
/// to work against this app's actual real target homeserver.
///
/// DIRECT SERVER FETCH, deliberately NOT `Room::get_state_events()`'s local
/// cache — a real, live finding, not a stylistic choice: an early version of
/// this function used the local cache (matching what
/// `fetch_space_child_events`'s own doc comment warns about, which this
/// function's first version didn't take seriously enough) and passed for a
/// FRESH client/session belonging to the room's own CREATOR, but silently
/// returned `false` for a genuinely separate member (an invited viewer) who
/// had already been syncing *incrementally* (a `since`-token sync, as any
/// real client is by the time it accepts an invite) rather than doing a
/// from-scratch initial sync — proven live in
/// `story_room_marker_req_room_044::story_room_marker_resolves_for_fresh_session_and_other_members`'s
/// development against this exact real homeserver: a direct, raw
/// `GET .../state/{type}/{key}` for the SAME room, SAME viewer session,
/// found the marker every time (proof it really was persisted and really
/// was visible to that account), while `Room::get_state_events()` kept
/// returning `Ok([])` for it even after `full_state(true)` sync rounds. That
/// is exactly the failure mode `fetch_space_child_events` was already built
/// to avoid ("the local cache only reflects a state write once the next
/// background sync happens to pick it up") — generalized here to apply
/// to incremental syncs receiving a DIFFERENT member's already-existing
/// custom state too, not just to a state write this same session just made.
/// Costs one network round trip per call — accepted because it is the only
/// mechanism proven to actually work against this real target homeserver for
/// the case that matters most (`barechat_story_feed` identifying another
/// account's story room), even though both scan call sites below now pay it
/// once per candidate room.
pub(crate) async fn room_has_type_marker(client: &Client, room: &Room, marker_type: &str, fallback_room_type: &str) -> bool {
    if fetch_type_marker(client, room, marker_type).await { return true; }
    room.room_type().as_ref().map(|t| t.as_str()) == Some(fallback_room_type)
}

/// The network half of [`room_has_type_marker`]: one
/// `GET /rooms/{id}/state/{marker_type}`; any error (a 404 included) means
/// "marker absent".
pub(crate) async fn fetch_type_marker(client: &Client, room: &Room, marker_type: &str) -> bool {
    let req = ruma::api::client::state::get_state_event_for_key::v3::Request::new(
        room.room_id().to_owned(),
        marker_type.into(),
        String::new(),
    );
    match client.send(req).await {
        Ok(resp) => serde_json::from_str::<serde_json::Value>(resp.event_or_content.get())
            .ok()
            .and_then(|v| v.as_object().map(|o| !o.is_empty()))
            .unwrap_or(false),
        Err(_) => false,
    }
}

// ──────────────── member counts after a membership change ────────────────

/// The `membership` values a delta's `m.room.member` events carry, per user:
/// `(user_id, membership)`, in event order, later events of a user replacing
/// earlier ones.
fn member_changes_in_delta(update: &matrix_sdk::sync::JoinedRoomUpdate) -> Vec<(String, String)> {
    use matrix_sdk_base::sync::State;
    let mut raw: Vec<serde_json::Value> = Vec::new();
    match &update.state {
        State::Before(evs) | State::After(evs) => {
            raw.extend(evs.iter().filter_map(|e| e.deserialize_as::<serde_json::Value>().ok()));
        }
    }
    raw.extend(update.timeline.events.iter().filter_map(|e| {
        e.raw().deserialize_as::<serde_json::Value>().ok()
    }));
    let mut out: Vec<(String, String)> = Vec::new();
    for ev in raw {
        if ev.get("type").and_then(|t| t.as_str()) != Some("m.room.member") { continue; }
        let Some(user) = ev.get("state_key").and_then(|s| s.as_str()) else { continue };
        let membership = ev.pointer("/content/membership").and_then(|m| m.as_str()).unwrap_or("").to_owned();
        out.retain(|(u, _)| u != user);
        out.push((user.to_owned(), membership));
    }
    out
}

/// Pure rule behind [`reconcile_member_counts`].
///
/// `sdk_*` are the counts the SDK holds (the last room summary, which the SDK
/// never updates from member events); `local_*` are the joined / invited
/// members counted in the local state store; `changes` are the membership
/// values the current sync delta carried.
///
/// Lazy-loaded member lists may be incomplete, so the local count is never
/// trusted to LOWER a count by itself:
///  - joined  = max(local_joined,  sdk_joined  - users now not `join`)
///  - invited = max(local_invited, sdk_invited - users now not `invite`)
/// A join seen locally raises the joined count (it is part of `local_joined`),
/// a leave/ban in the delta lowers it by one per leaving user at most, and a
/// complete local list gives the exact answer. Known limit: an invitee who
/// declines (invite -> leave) is counted as one leaver of the joined count too
/// when the local list is incomplete, so the joined count may read one low in
/// that rare case until the next summary.
pub(crate) fn reconciled_member_counts(
    sdk_joined: u64, sdk_invited: u64,
    local_joined: u64, local_invited: u64,
    changes: &[(String, String)],
) -> (u64, u64) {
    let not_joined = changes.iter().filter(|(_, m)| m != "join").count() as u64;
    let not_invited = changes.iter().filter(|(_, m)| m != "invite").count() as u64;
    (
        local_joined.max(sdk_joined.saturating_sub(not_joined)),
        local_invited.max(sdk_invited.saturating_sub(not_invited)),
    )
}

// START_ROW_EVIDENCE
/// purpose: The room-list row fields that the SDK's single accessor can leave
///   empty although the sync already carried other evidence, derived from ALL
///   the evidence in one documented order of preference. Pure rules; the
///   async [`fill_row_evidence`] gathers the inputs and applies them.
///   - latest_event_time / latest_event: the decrypted latest event
///     (`Room::latest_event`, which ignores undecryptable events) -> the newest
///     event of ANY kind in the room's event cache (an `m.room.encrypted` event
///     without keys included). The room recency stamp is sliding-sync only
///     and is not a server timestamp, so it is not used. A room with nothing
///     at all keeps 0/null: no time is made up.
///   - member_count: the larger of the summary's joined count
///     (`Room::joined_members_count`) and the joined members loaded in the
///     local state store, the store being read only when the summary counts
///     at most one member (a summary that lags the own join says 1 while the
///     store already holds both members; a big room is never read) -> the
///     room heroes plus the own user (a lower bound, only when nothing else
///     counted anyone). The same max rule as [`reconciled_member_counts`],
///     which [`joined_room_json_async`] applies after membership changes.
///   - invited_member_count: the summary's invited count -> the invited
///     members loaded locally.
///   - unread_count / has_new_messages: the client-computed notification count
///     -> the server's `unread_notifications.notification_count` when the
///     client count is 0 (it cannot count what it cannot decrypt).
// END_ROW_EVIDENCE
pub(crate) fn row_member_counts(
    sdk_joined: u64, sdk_invited: u64,
    local_joined: u64, local_invited: u64,
    heroes: u64, own_joined: bool,
) -> (u64, u64) {
    let joined = if sdk_joined != 0 || local_joined != 0 {
        sdk_joined.max(local_joined)
    } else {
        heroes + if heroes > 0 && own_joined { 1 } else { 0 }
    };
    let invited = if sdk_invited != 0 { sdk_invited } else { local_invited };
    (joined, invited)
}

/// The preview event and its timestamp from the room's cached events (any
/// kind, undecryptable included), or `None` when the cache is empty.
pub(crate) fn row_latest_from_cached(events: &[serde_json::Value]) -> Option<(u64, serde_json::Value)> {
    let ev = preview_event_from_delta(events)?;
    let ts = ev.get("origin_server_ts").and_then(|t| t.as_u64()).unwrap_or(0);
    if ts == 0 { return None; }
    Some((ts, preview_event_value(&ev)))
}

/// Fills the evidence-derived fields of `json` (built by [`room_to_json`]);
/// see the row-evidence block above for the order. Local reads only, no network.
pub(crate) async fn fill_row_evidence(room: &Room, json: &mut serde_json::Value) {
    // Time and preview: only when the decrypted latest event gave neither.
    if json["latest_event_time"].as_u64().unwrap_or(0) == 0 || json["latest_event"].is_null() {
        if let Some(ec) = room.client().event_cache() {
            if let Ok((cache, _handles)) = ec.room(room.room_id()).await {
                if let Ok(events) = cache.events().await {
                let jsons: Vec<serde_json::Value> = events.iter().filter_map(timeline_event_to_json).collect();
                if let Some((ts, ev)) = row_latest_from_cached(&jsons) {
                    if json["latest_event_time"].as_u64().unwrap_or(0) == 0 {
                        json["latest_event_time"] = serde_json::json!(ts);
                    }
                    if json["latest_event"].is_null() {
                        json["latest_event"] = ev;
                    }
                }
            }
        }
        }
    }
    let sdk_joined = json["member_count"].as_u64().unwrap_or(0);
    let sdk_invited = json["invited_member_count"].as_u64().unwrap_or(0);
    if sdk_joined <= 1 || sdk_invited == 0 {
        let local_joined = if sdk_joined <= 1 {
            room.members_no_sync(RoomMemberships::JOIN).await.map(|m| m.len() as u64).unwrap_or(0)
        } else { 0 };
        let local_invited = if sdk_invited == 0 {
            room.members_no_sync(RoomMemberships::INVITE).await.map(|m| m.len() as u64).unwrap_or(0)
        } else { 0 };
        let own_joined = matches!(room.state(), matrix_sdk::RoomState::Joined);
        // matrix-sdk 0.21: Room::heroes() removed; use 0 (local member counts dominate when sdk counts missing)
        let heroes_len: u64 = 0;
        let (j, i) = row_member_counts(sdk_joined, sdk_invited, local_joined, local_invited, heroes_len, own_joined);
        json["member_count"] = serde_json::json!(j);
        json["invited_member_count"] = serde_json::json!(i);
    }
    if json["unread_count"].as_u64().unwrap_or(0) == 0 {
        let server = room.unread_notification_counts().notification_count;
        if server > 0 {
            json["unread_count"] = serde_json::json!(server);
            json["has_new_messages"] = serde_json::json!(true);
        }
    }
}

/// `room_to_json_async` for a room of this tick's `rooms.join`, with the
/// member counts corrected after a membership change.
///
/// matrix-sdk-base changes `joined_members_count()` / `invited_members_count()`
/// only when a sync carries a room `summary` (or via sliding sync), so on a
/// server that omits the summary a join or leave left the count stale. When
/// this sync carried a summary that changed a count (`before` is the SDK's
/// `(joined, invited)` taken before the sync) the summary wins and nothing is
/// read. Otherwise, only when the delta has an `m.room.member` event or the SDK
/// count is 0, the member lists the SDK already stored from the sync are read
/// locally (no network) and combined per [`reconciled_member_counts`].
pub(crate) async fn joined_room_json_async(
    state: &Arc<AccountState>,
    client: &Client,
    room: &Room,
    update: &matrix_sdk::sync::JoinedRoomUpdate,
    before: Option<(u64, u64)>,
) -> serde_json::Value {
    let mut json = room_to_json_async(state, client, room).await;
    // The SDK's own counts, not the row's: the row may already carry counts
    // filled from local evidence by `fill_row_evidence`.
    let sdk_joined = room.joined_members_count();
    let sdk_invited = room.invited_members_count();
    // The SDK exposes no "this sync had a summary" flag on the delta, but its
    // counts change only through a summary, so a count that differs from the
    // one before the sync means a summary was sent: it wins.
    if let Some(b) = before {
        if b != (sdk_joined, sdk_invited) { return json; }
    }
    let changes = member_changes_in_delta(update);
    if changes.is_empty() && sdk_joined != 0 { return json; }
    let local_joined = match room.members_no_sync(RoomMemberships::JOIN).await {
        Ok(m) => m.len() as u64,
        Err(_) => return json,
    };
    let local_invited = match room.members_no_sync(RoomMemberships::INVITE).await {
        Ok(m) => m.len() as u64,
        Err(_) => return json,
    };
    let (j, i) = reconciled_member_counts(sdk_joined, sdk_invited, local_joined, local_invited, &changes);
    json["member_count"] = serde_json::json!(j);
    json["invited_member_count"] = serde_json::json!(i);
    json
}

/// Whether a tick's room row needs the server's full member list: the row's
/// count is at most 1, the delta carries a membership change and the room is
/// Joined. A join sync of a lazy-loading server lists only the joiner and has
/// no summary, so every local source says 1 although the room has more joined
/// members. The tick never fetches (it must not wait on the network); the sync
/// loop spawns [`crate::sync_loop::spawn_member_recount`] for such rooms.
/// Solo rooms without a membership change, and every tick without one, never
/// qualify, so they cost no request.
pub(crate) fn member_fetch_wanted(
    room: &Room,
    update: &matrix_sdk::sync::JoinedRoomUpdate,
    row: &serde_json::Value,
) -> bool {
    row["member_count"].as_u64().unwrap_or(0) <= 1
        && !member_changes_in_delta(update).is_empty()
        && matches!(room.state(), matrix_sdk::RoomState::Joined)
}

/// The SDK's `(joined, invited)` counts of every joined room, in memory (no
/// store or network read), taken before a sync round for
/// [`joined_room_json_async`].
pub(crate) fn member_count_snapshot(client: &Client) -> std::collections::HashMap<matrix_sdk::ruma::OwnedRoomId, (u64, u64)> {
    client.joined_rooms().into_iter()
        .map(|r| (r.room_id().to_owned(), (r.joined_members_count(), r.invited_members_count())))
        .collect()
}
