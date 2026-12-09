// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Behaviour tests of the top-level spaces the chat list state
//!   carries (spaces nobody lists as a child, by display name) and of the
//!   display-name rule behind that order (trusted name, alias, id).

use crate::chat_list::*;

const NOW: i64 = 1_780_000_000_000;

fn space(id: &str, name: Option<&str>) -> RowInput {
    RowInput {
        id: id.into(),
        name: name.map(str::to_owned),
        membership: Membership::Join,
        is_space: true,
        ..Default::default()
    }
}

fn model(rows: Vec<RowInput>) -> ChatListModel {
    let mut m = ChatListModel::new(None);
    m.apply_tick(rows, true);
    m
}

#[test]
fn top_level_spaces_are_ordered_by_name_ignoring_case() {
    let m = model(vec![space("!1:x", Some("banana")), space("!2:x", Some("Apple")), space("!3:x", Some("cherry"))]);
    assert_eq!(m.state(&ChatListConfig::default(), NOW).top_level_spaces, vec!["!2:x", "!1:x", "!3:x"]);
}

#[test]
fn a_child_space_is_not_top_level() {
    let parent = RowInput { space_children: vec!["!c:x".into()], ..space("!p:x", Some("Zed")) };
    let m = model(vec![parent, space("!c:x", Some("Alpha")), space("!o:x", Some("Mid"))]);
    assert_eq!(m.state(&ChatListConfig::default(), NOW).top_level_spaces, vec!["!o:x", "!p:x"]);
}

#[test]
fn plain_rooms_are_never_top_level_spaces() {
    let room = RowInput { id: "!r:x".into(), membership: Membership::Join, ..Default::default() };
    let m = model(vec![room, space("!s:x", Some("S"))]);
    assert_eq!(m.state(&ChatListConfig::default(), NOW).top_level_spaces, vec!["!s:x"]);
}

#[test]
fn name_rule_distrusts_empty_room_placeholder_and_falls_back() {
    let m = model(vec![
        // Placeholder name with members: the alias "#a:x" is its name, not "Empty Room".
        RowInput { member_count: 5, canonical_alias: Some("#a:x".into()), ..space("!9:x", Some("Empty Room")) },
        // No name, no alias: the id is the name.
        space("!b:x", None),
        // A genuinely solo room keeps the placeholder name.
        RowInput { member_count: 1, ..space("!3:x", Some("Empty Room")) },
    ]);
    // By lowercase text: "!b:x" (the id) < "#a:x" (the alias) < "empty room".
    assert_eq!(m.state(&ChatListConfig::default(), NOW).top_level_spaces, vec!["!b:x", "!9:x", "!3:x"]);
}

#[test]
fn equal_names_fall_back_to_id() {
    let m = model(vec![space("!b:x", Some("Same")), space("!a:x", Some("same"))]);
    assert_eq!(m.state(&ChatListConfig::default(), NOW).top_level_spaces, vec!["!a:x", "!b:x"]);
}

#[test]
fn top_level_spaces_survive_the_state_json_and_the_row_alias_key() {
    let rows = r##"[{"id":"!1:x","membership":"join","is_space":true,"name":"Empty Room","member_count":4,"canonical_alias":"#z:x"},
                   {"id":"!2:x","membership":"join","is_space":true,"name":"M"}]"##;
    let v: serde_json::Value = serde_json::from_str(&chat_list_compute_json(rows, "", "{}", NOW)).unwrap();
    assert_eq!(v["state"]["top_level_spaces"], serde_json::json!(["!1:x", "!2:x"]));
}
