// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Behaviour tests of the chat-list membership rule: a confirmed
//!   join is not undone by a stale invite/unknown tick (Matrix has no
//!   join -> invite transition without a leave).

use crate::chat_list::*;

const NOW: i64 = 1_780_000_000_000;

fn input(id: &str, m: Membership) -> RowInput {
    RowInput { id: id.into(), membership: m, ..Default::default() }
}
fn model() -> ChatListModel {
    ChatListModel::new(Some("@me:x".into()))
}
fn cfg() -> ChatListConfig {
    ChatListConfig { inactive_days: 0, ..Default::default() }
}
fn tick(m: &mut ChatListModel, id: &str, ms: Membership) {
    m.apply_tick(vec![input(id, ms)], false);
}
fn invites(m: &ChatListModel) -> Vec<String> {
    m.state(&cfg(), NOW).sections.invites.into_iter().map(|r| r.id).collect()
}
fn all(m: &ChatListModel) -> Vec<String> {
    m.state(&cfg(), NOW).ids()
}

#[test]
fn stale_invite_tick_after_mark_joined_keeps_join() {
    let mut m = model();
    tick(&mut m, "!a:x", Membership::Invite);
    assert_eq!(invites(&m), vec!["!a:x".to_string()]);
    assert!(m.mark_joined("!a:x"));
    tick(&mut m, "!a:x", Membership::Invite);
    assert!(invites(&m).is_empty(), "stale invite tick turned a joined row back into an invite");
    assert_eq!(all(&m), vec!["!a:x".to_string()]);
}

#[test]
fn stale_unknown_tick_after_mark_joined_keeps_join() {
    let mut m = model();
    tick(&mut m, "!a:x", Membership::Invite);
    assert!(m.mark_joined("!a:x"));
    tick(&mut m, "!a:x", Membership::Unknown);
    assert!(invites(&m).is_empty());
    assert_eq!(all(&m), vec!["!a:x".to_string()], "unknown tick dropped the joined row");
}

#[test]
fn leave_tick_after_join_still_removes_the_row() {
    let mut m = model();
    tick(&mut m, "!a:x", Membership::Join);
    tick(&mut m, "!a:x", Membership::Leave);
    // A leave is confirmed by a later tick that does not mention the room.
    tick(&mut m, "!b:x", Membership::Join);
    assert_eq!(all(&m), vec!["!b:x".to_string()]);
}

#[test]
fn reinvite_after_leave_is_shown_as_invite() {
    let mut m = model();
    tick(&mut m, "!a:x", Membership::Join);
    tick(&mut m, "!a:x", Membership::Leave);
    tick(&mut m, "!a:x", Membership::Invite);
    assert_eq!(invites(&m), vec!["!a:x".to_string()]);
}

#[test]
fn invite_after_a_confirmed_join_is_taken() {
    // Once a tick confirmed the local join, an invite (a kick and a new invite
    // within one sync) is a real one and shows.
    let mut m = model();
    tick(&mut m, "!a:x", Membership::Invite);
    assert!(m.mark_joined("!a:x"));
    tick(&mut m, "!a:x", Membership::Join);
    tick(&mut m, "!a:x", Membership::Invite);
    assert_eq!(invites(&m), vec!["!a:x".to_string()]);
}

#[test]
fn a_room_joined_by_sync_alone_takes_every_tick() {
    let mut m = model();
    tick(&mut m, "!a:x", Membership::Join);
    tick(&mut m, "!a:x", Membership::Invite);
    assert_eq!(invites(&m), vec!["!a:x".to_string()]);
}

#[test]
fn created_room_is_listed_before_sync_and_yields_to_the_real_row() {
    let mut m = model();
    m.note_created(input("!new:x", Membership::Unknown), NOW);
    assert_eq!(all(&m), vec!["!new:x".to_string()], "a created room waits for sync");
    let real = RowInput { name: Some("Real".into()), ..input("!new:x", Membership::Join) };
    m.apply_tick(vec![real], false);
    let rows = m.state(&cfg(), NOW).sections.active;
    assert_eq!(rows.len(), 1, "the created row is doubled");
    assert_eq!(all(&m), vec!["!new:x".to_string()]);
}

#[test]
fn a_tick_before_the_create_reply_leaves_one_row() {
    let mut m = model();
    let real = RowInput { name: Some("Real".into()), ..input("!new:x", Membership::Join) };
    m.apply_tick(vec![real], false);
    m.note_created(input("!new:x", Membership::Unknown), NOW);
    assert_eq!(all(&m), vec!["!new:x".to_string()]);
}
