// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: The chat list model's extra sources (chat_list_hydrate.rs): the
//!   join / encryption marks and the mute set derived from a push ruleset.
//!   Plain data in, no network.

use crate::chat_list::chat_list_state_json;
use crate::chat_list_hydrate::muted_room_ids;
use crate::client_types::AccountState;
use ruma::push::{
    Action, EventMatchConditionData, NewConditionalPushRule, NewPushRule, NewSimplePushRule,
    PushCondition, RuleKind, Ruleset,
};
use serde_json::{json, Value};
use std::collections::HashSet;

const ME: &str = "@me:hs";

fn ev_json(id: &str, ty: &str, ts: i64, body: &str) -> Value {
    json!({
        "id": id, "sender_id": "@bob:hs", "body": body, "message_type": "m.text",
        "event_type": ty, "origin_server_ts": ts, "redacted": false, "content": {"body": body},
    })
}

fn row(id: &str, membership: &str, latest: Value, time: i64) -> Value {
    json!({"id": id, "name": id, "membership": membership, "latest_event": latest,
           "latest_event_time": time, "member_count": 3})
}

fn state(acc: &AccountState) -> Value {
    let m = acc.chat_list.lock().unwrap();
    serde_json::from_str(&chat_list_state_json(&m, "", 10_000)).unwrap()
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
