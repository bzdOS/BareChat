// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Behaviour tests of the `"vis"` tag the core puts on timeline events
//!   (`timeline_view::tag_visibility`, `tag_room_events`) and of the split of
//!   `visibility` into `event_class` plus the config toggles.

use crate::timeline_view::*;
use crate::AccountState;
use serde_json::{json, Value};
use std::collections::HashSet;

fn text(id: &str) -> Value {
    json!({"id": id, "sender_id": "@bob:x", "body": "hi", "message_type": "m.text", "event_type": "m.room.message"})
}
fn reaction(id: &str) -> Value {
    json!({"id": id, "sender_id": "@bob:x", "event_type": "m.reaction", "content": {"m.relates_to": {"rel_type": "m.annotation", "event_id": "$t", "key": "x"}}})
}
fn redaction_of(id: &str, target: &str) -> Value {
    json!({"id": id, "sender_id": "@bob:x", "event_type": "m.room.redaction", "redacts": target, "content": {"redacts": target}})
}
fn thread_reply(id: &str) -> Value {
    json!({"id": id, "sender_id": "@bob:x", "body": "in thread", "message_type": "m.text", "event_type": "m.room.message",
           "content": {"m.relates_to": {"rel_type": "m.thread", "event_id": "$root"}}})
}
fn topic(id: &str) -> Value {
    json!({"id": id, "sender_id": "@bob:x", "body": "", "event_type": "m.room.topic", "content": {"topic": "t"}})
}
fn member(id: &str) -> Value {
    json!({"id": id, "sender_id": "@bob:x", "body": "", "event_type": "m.room.member", "content": {"membership": "join"}})
}
fn tags(events: &[Value]) -> Vec<Option<String>> {
    events.iter().map(|e| e.get("vis").and_then(|v| v.as_str()).map(str::to_owned)).collect()
}
fn s(t: &str) -> Option<String> {
    Some(t.to_owned())
}

// (a)
#[test]
fn mixed_page_gets_exact_tags() {
    let mut page = vec![
        reaction("$r"),
        redaction_of("$d", "$r"),
        thread_reply("$th"),
        topic("$st"),
        text("$m"),
        member("$mem"),
    ];
    tag_visibility(&mut page, &HashSet::new());
    assert_eq!(tags(&page), vec![s("reaction"), s("redaction"), s("thread_reply"), s("state_noise"), s("shown"), s("account")]);
    // the other keys are untouched
    assert_eq!(page[4]["body"], json!("hi"));
}

// (a) a redacted reaction (the reaction event itself, body gone) in the same page
#[test]
fn redacted_reaction_in_same_page_is_a_reaction_when_unreact_seen() {
    let redacted = json!({"id": "$r2", "sender_id": "@bob:x", "event_type": "m.room.message", "redacted": true});
    let unreact = json!({"id": "$u", "event_type": "m.room.redaction", "redacts": "$r2", "content": {"redacts": "$r2", "reason": "unreact"}});
    let mut page = vec![unreact, redacted];
    tag_visibility(&mut page, &HashSet::new());
    assert_eq!(tags(&page), vec![s("redaction"), s("reaction")]);
}

// (b)
#[test]
fn reaction_redacted_on_later_page_is_tagged_reaction_via_room_set() {
    let st = AccountState::default();
    let mut page1 = vec![reaction("$r"), text("$m")];
    tag_room_events(&st, "!a:x", &mut page1);
    assert_eq!(tags(&page1), vec![s("reaction"), s("shown")]);
    // page 2: the reaction came back as a redacted tombstone
    let mut page2 = vec![json!({"id": "$r", "sender_id": "@bob:x", "event_type": "m.room.message", "redacted": true})];
    tag_room_events(&st, "!a:x", &mut page2);
    assert_eq!(tags(&page2), vec![s("reaction")]);
    // another room does not know it: a body-less m.room.* tombstone is plain state noise there
    let mut other = vec![json!({"id": "$r", "sender_id": "@bob:x", "event_type": "m.room.message", "redacted": true})];
    tag_room_events(&st, "!b:x", &mut other);
    assert_eq!(tags(&other), vec![s("state_noise")]);
}

#[test]
fn room_set_is_capped_and_keeps_the_newest_page() {
    let st = AccountState::default();
    for chunk in 0..6 {
        let mut page: Vec<Value> = (0..1000).map(|i| reaction(&format!("$r{chunk}_{i}"))).collect();
        tag_room_events(&st, "!a:x", &mut page);
    }
    let m = st.room_reaction_ids.lock().unwrap();
    let set = &m["!a:x"];
    assert_eq!(set.len(), MAX_REACTION_IDS_PER_ROOM);
    assert!((0..1000).all(|i| set.contains(&format!("$r5_{i}"))));
}

// (c)
#[test]
fn malformed_event_gets_no_tag_and_the_rest_are_tagged() {
    // `redacted` must be a bool: this one does not deserialize
    let bad = json!({"id": "$bad", "redacted": "yes"});
    let not_an_object = json!("just a string");
    let mut page = vec![text("$a"), bad, not_an_object, reaction("$r")];
    tag_visibility(&mut page, &HashSet::new());
    assert_eq!(tags(&page), vec![s("shown"), None, None, s("reaction")]);
    assert!(page[1].get("vis").is_none());
}

// (d) reference compose, written independently of the implementation
fn reference(class: EventClass, ev: &EventInput, cfg: &TimelineViewConfig) -> Visibility {
    match class {
        EventClass::Redaction => return Visibility::HiddenRedaction,
        EventClass::Reaction => return Visibility::HiddenReaction,
        EventClass::ThreadReply => return Visibility::HiddenThreadReply,
        _ => {}
    }
    if ev.sender_id.as_deref().map_or(false, |s| cfg.ignored_users.iter().any(|u| u == s)) {
        return Visibility::HiddenOther;
    }
    if class == EventClass::StateNoise && cfg.hide_state_events {
        return Visibility::HiddenState;
    }
    if class == EventClass::Account && (cfg.hide_account_events || (cfg.hide_state_events && ev.is_unimportant_state())) {
        return Visibility::HiddenState;
    }
    Visibility::Shown
}

#[test]
fn visibility_equals_event_class_composed_with_toggles() {
    let samples = vec![
        text("$m"), reaction("$r"), redaction_of("$d", "$r"), thread_reply("$th"), topic("$st"), member("$mem"),
        json!({"id": "$mem2", "sender_id": "@bob:x", "body": "joined", "event_type": "m.room.member"}),
        json!({"id": "$ign", "sender_id": "@ign:x", "body": "x", "message_type": "m.text", "event_type": "m.room.message"}),
        json!({"id": "$ignst", "sender_id": "@ign:x", "body": "", "event_type": "m.room.topic"}),
        json!({"id": "$gone", "sender_id": "@bob:x", "event_type": "m.room.message", "redacted": true}),
        json!({"id": "$enc", "event_type": "m.room.encrypted", "content": {"m.relates_to": {"rel_type": "m.annotation"}}}),
        json!({"id": "$stk", "sender_id": "@bob:x", "event_type": "m.sticker"}),
    ];
    let inputs: Vec<EventInput> = samples.iter().map(|v| serde_json::from_value(v.clone()).unwrap()).collect();
    let mut checked = 0;
    for hs in [false, true] {
        for ha in [false, true] {
            for ignore in [false, true] {
                let cfg = TimelineViewConfig {
                    hide_state_events: hs,
                    hide_account_events: ha,
                    ignored_users: if ignore { vec!["@ign:x".into()] } else { vec![] },
                    search_query: String::new(),
                };
                let mut ctx = VisCtx::from_events(&inputs, &cfg, "@me:x");
                ctx.reaction_ids.insert("$gone".into());
                for e in &inputs {
                    let class = event_class(e, &ctx);
                    assert_eq!(visibility(e, &cfg, &ctx), reference(class, e, &cfg), "event {} cfg {:?}", e.id, cfg);
                    checked += 1;
                }
            }
        }
    }
    assert_eq!(checked, 8 * inputs.len());
}

#[test]
fn search_keeps_thread_replies_but_other_hidden_classes_stay_hidden() {
    let cfg = TimelineViewConfig { search_query: "thread".into(), ..Default::default() };
    let th: EventInput = serde_json::from_value(thread_reply("$th")).unwrap();
    let rd: EventInput = serde_json::from_value(redaction_of("$d", "$r")).unwrap();
    let ctx = VisCtx::from_events(&[th.clone(), rd.clone()], &cfg, "@me:x");
    assert_eq!(event_class(&th, &ctx), EventClass::ThreadReply);
    assert_eq!(visibility(&th, &cfg, &ctx), Visibility::Shown);
    assert_eq!(visibility(&rd, &cfg, &ctx), Visibility::HiddenRedaction);
}
