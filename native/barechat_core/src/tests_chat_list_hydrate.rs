// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: The chat list model's extra sources (chat_list_hydrate.rs): which
//!   rooms need a preview, which event stands as one, that a hydrated preview
//!   never beats a real one a later tick brought, the join / encryption marks
//!   and the mute set derived from a push ruleset. Plain data in, no network.

use crate::chat_list::{chat_list_state_json, LatestEvent};
use crate::chat_list_hydrate::{apply_hydrated, muted_room_ids, pick_preview, todo_from_need};
use crate::client_types::AccountState;
use ruma::push::{
    Action, EventMatchConditionData, NewConditionalPushRule, NewPushRule, NewSimplePushRule,
    PushCondition, RuleKind, Ruleset,
};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};

const ME: &str = "@me:hs";

fn ev_json(id: &str, ty: &str, ts: i64, body: &str) -> Value {
    json!({
        "id": id, "sender_id": "@bob:hs", "body": body, "message_type": "m.text",
        "event_type": ty, "origin_server_ts": ts, "redacted": false, "content": {"body": body},
    })
}

fn reaction(id: &str, ts: i64) -> Value {
    json!({
        "id": id, "sender_id": "@bob:hs", "event_type": "m.reaction", "origin_server_ts": ts,
        "content": {"m.relates_to": {"rel_type": "m.annotation", "event_id": "$x", "key": "x"}},
    })
}

fn row(id: &str, membership: &str, latest: Value, time: i64) -> Value {
    json!({"id": id, "name": id, "membership": membership, "latest_event": latest,
           "latest_event_time": time, "member_count": 3})
}

fn latest(v: Value) -> LatestEvent {
    serde_json::from_value(v).unwrap()
}

fn state(acc: &AccountState) -> Value {
    let m = acc.chat_list.lock().unwrap();
    serde_json::from_str(&chat_list_state_json(&m, "", 10_000)).unwrap()
}

fn needs(acc: &AccountState) -> Vec<String> {
    acc.chat_list.lock().unwrap().needs_preview().into_iter().map(|(id, _)| id).collect()
}

// (a) which rooms need a preview

#[test]
fn rooms_without_a_previewable_latest_event_need_one() {
    let acc = AccountState::default();
    acc.feed_chat_list(
        Some(ME),
        &[
            row("!none:hs", "join", Value::Null, 0),
            row("!react:hs", "join", reaction("$r", 2_000), 2_000),
            row("!state:hs", "join", ev_json("$s", "m.room.member", 2_000, ""), 2_000),
            row("!good:hs", "join", ev_json("$g", "m.room.message", 2_000, "hi"), 2_000),
            row("!inv:hs", "invite", Value::Null, 0),
            json!({"id": "!space:hs", "membership": "join", "is_space": true, "latest_event": null}),
        ],
        false,
    );
    assert_eq!(needs(&acc), ["!none:hs", "!react:hs", "!state:hs"]);
}

#[test]
fn needs_carry_the_latest_event_time() {
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &[row("!r:hs", "join", reaction("$r", 7_000), 7_000)], false);
    assert_eq!(acc.chat_list.lock().unwrap().needs_preview(), [("!r:hs".to_owned(), 7_000)]);
}

#[test]
fn pick_preview_takes_the_newest_visible_event() {
    let events = vec![
        ev_json("$old", "m.room.message", 1_000, "old"),
        ev_json("$new", "m.room.message", 2_000, "new"),
        reaction("$r", 3_000),
        ev_json("$m", "m.room.member", 3_500, ""),
        json!({"id": "$red", "event_type": "m.room.redaction", "origin_server_ts": 4_000}),
        json!({
            "id": "$edit", "sender_id": "@bob:hs", "event_type": "m.room.message", "origin_server_ts": 5_000,
            "body": "* new!", "content": {"m.relates_to": {"rel_type": "m.replace", "event_id": "$new"}},
        }),
    ];
    assert_eq!(pick_preview(&events).unwrap().id, "$new");
    assert!(pick_preview(&[reaction("$r", 1)]).is_none());
    assert!(pick_preview(&[]).is_none());
}

#[test]
fn a_room_read_empty_three_times_for_the_same_time_is_left_alone() {
    let need = vec![("!a:hs".to_owned(), 5), ("!b:hs".to_owned(), 5), ("!c:hs".to_owned(), 5)];
    let mut tried: HashMap<String, (i64, u32)> = HashMap::new();
    tried.insert("!a:hs".into(), (5, 3)); // exhausted at this time
    tried.insert("!b:hs".into(), (5, 2)); // one more try
    tried.insert("!c:hs".into(), (4, 3)); // the latest time moved: read again
    let todo: Vec<String> = todo_from_need(&need, &tried).into_iter().map(|(i, _)| i).collect();
    assert_eq!(todo, ["!b:hs", "!c:hs"]);
}

// (b) hydration versus a real preview

#[test]
fn a_hydrated_preview_fills_a_room_that_has_none() {
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &[row("!a:hs", "join", reaction("$r", 2_000), 2_000)], false);
    let found = vec![("!a:hs".to_owned(), Some(latest(ev_json("$h", "m.room.message", 1_500, "from cache"))))];
    assert_eq!(apply_hydrated(&mut acc.chat_list.lock().unwrap(), found), 1);
    let s = state(&acc);
    assert_eq!(s["state"]["sections"]["active"][0]["preview"]["text"], "from cache");
    assert!(needs(&acc).is_empty());
}

#[test]
fn a_hydrated_preview_never_overwrites_a_real_one_a_later_tick_brought() {
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &[row("!a:hs", "join", Value::Null, 0)], false);
    // The cache read ran while a later tick delivered the room's real latest event.
    let found = vec![("!a:hs".to_owned(), Some(latest(ev_json("$h", "m.room.message", 1_500, "from cache"))))];
    acc.feed_chat_list(Some(ME), &[row("!a:hs", "join", ev_json("$t", "m.room.message", 9_000, "from tick"), 9_000)], false);
    assert_eq!(apply_hydrated(&mut acc.chat_list.lock().unwrap(), found), 0);
    let s = state(&acc);
    assert_eq!(s["state"]["sections"]["active"][0]["preview"]["text"], "from tick");
}

#[test]
fn a_hydrated_preview_for_a_room_that_left_the_list_is_ignored() {
    let acc = AccountState::default();
    let found = vec![("!gone:hs".to_owned(), Some(latest(ev_json("$h", "m.room.message", 1, "x"))))];
    assert_eq!(apply_hydrated(&mut acc.chat_list.lock().unwrap(), found), 0);
}

#[test]
fn a_sender_name_read_locally_lands_on_the_latest_event() {
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &[row("!a:hs", "join", ev_json("$g", "m.room.message", 2_000, "hi"), 2_000)], false);
    let need = acc.chat_list.lock().unwrap().needs_sender_name();
    assert_eq!(need, [("!a:hs".to_owned(), "@bob:hs".to_owned())]);
    assert!(acc.chat_list.lock().unwrap().set_latest_sender_name("!a:hs", "Bob"));
    assert!(acc.chat_list.lock().unwrap().needs_sender_name().is_empty());
    let s = state(&acc);
    assert_eq!(s["state"]["sections"]["active"][0]["preview"]["sender_name"], "Bob");
}

// (c) join and encryption marks

#[test]
fn a_reported_join_turns_a_pending_invite_into_a_joined_room() {
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &[row("!i:hs", "invite", Value::Null, 0)], false);
    assert_eq!(state(&acc)["state"]["counts"]["invites"], 1);
    assert!(acc.chat_list_mark_joined("!i:hs"));
    let s = state(&acc);
    assert_eq!(s["state"]["counts"]["invites"], 0);
    assert_eq!(s["state"]["sections"]["active"][0]["membership"], "join");
    assert!(!acc.chat_list_mark_joined("!i:hs"), "already joined: nothing changes");
    assert!(!acc.chat_list_mark_joined("!unknown:hs"));
}

#[test]
fn a_confirmed_encryption_sets_the_row_flag() {
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &[row("!e:hs", "join", Value::Null, 0)], false);
    assert!(acc.chat_list_mark_encrypted("!e:hs"));
    assert_eq!(state(&acc)["state"]["sections"]["active"][0]["is_encrypted"], true);
    assert!(!acc.chat_list_mark_encrypted("!e:hs"));
}

// (d) mute from a ruleset

fn override_rule(rs: &mut Ruleset, rule_id: &str, room: &str, actions: Vec<Action>) {
    let cond = PushCondition::EventMatch(EventMatchConditionData::new("room_id".to_owned(), room.to_owned()));
    rs.insert(NewPushRule::Override(NewConditionalPushRule::new(rule_id.to_owned(), vec![cond], actions)), None, None)
        .unwrap();
}

fn ids(v: &[&str]) -> Vec<String> {
    v.iter().map(|s| s.to_string()).collect()
}

#[test]
fn only_an_enabled_silent_override_rule_for_the_room_mutes_it() {
    let mut rs = Ruleset::server_default(ruma::user_id!("@me:hs"));
    override_rule(&mut rs, "!muted:hs", "!muted:hs", vec![]);
    override_rule(&mut rs, "!loud:hs", "!loud:hs", vec![Action::Notify]);
    override_rule(&mut rs, "!off:hs", "!off:hs", vec![]);
    rs.set_enabled(RuleKind::Override, "!off:hs", false).unwrap();
    // "mentions only" is a room rule with no actions: not mute.
    rs.insert(NewPushRule::Room(NewSimplePushRule::new(ruma::RoomId::parse("!men:hs").unwrap(), vec![])), None, None)
        .unwrap();
    let all = ids(&["!muted:hs", "!loud:hs", "!off:hs", "!men:hs", "!plain:hs"]);
    let muted = muted_room_ids(&rs, &all);
    assert_eq!(muted, HashSet::from(["!muted:hs".to_owned()]));
    // A muted room the list does not know is not reported.
    assert!(muted_room_ids(&rs, &ids(&["!plain:hs"])).is_empty());
}

#[test]
fn the_mute_set_marks_rows_and_survives_ticks_until_it_changes() {
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &[row("!a:hs", "join", ev_json("$g", "m.room.message", 2_000, "hi"), 2_000)], false);
    let muted_of = |acc: &AccountState| state(acc)["state"]["sections"]["active"][0]["is_muted"].clone();
    assert_eq!(muted_of(&acc), false);
    acc.chat_list.lock().unwrap().set_muted_ids(HashSet::from(["!a:hs".to_owned()]));
    assert_eq!(muted_of(&acc), true);
    // A tick carries no mute state; it must not clear it.
    acc.feed_chat_list(Some(ME), &[row("!a:hs", "join", ev_json("$h", "m.room.message", 3_000, "again"), 3_000)], false);
    assert_eq!(muted_of(&acc), true);
    // A room first seen after the set was read is marked from the set as well.
    acc.chat_list.lock().unwrap().set_muted_ids(HashSet::from(["!a:hs".to_owned(), "!b:hs".to_owned()]));
    acc.feed_chat_list(Some(ME), &[row("!b:hs", "join", ev_json("$b", "m.room.message", 4_000, "b"), 4_000)], false);
    let s = state(&acc);
    assert!(s["state"]["sections"]["active"].as_array().unwrap().iter().all(|r| r["is_muted"] == true));
    // Unmuted: the set is replaced.
    acc.chat_list.lock().unwrap().set_muted_ids(HashSet::new());
    assert_eq!(muted_of(&acc), false);
}
