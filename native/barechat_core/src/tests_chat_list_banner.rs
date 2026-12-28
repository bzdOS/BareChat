// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: REQ-PUSH-002 banner decision (chat_list_banner.rs): grown count,
//!   muted, burst cooling, quiet period, invite, unchanged count. Plain data and
//!   an explicit clock; no server, no sleep.

use crate::chat_list_banner::{banner_decide, banner_json, BannerRow, BannerState};
use crate::client_types::AccountState;

fn row(id: &str, membership: &str, muted: bool, n: u32) -> BannerRow {
    BannerRow { id: id.into(), membership: membership.into(), is_muted: muted, on_screen: false, notification_count: n }
}

/// A state that has already seen `!a` at 0 unread.
fn seeded() -> BannerState {
    let mut st = BannerState::default();
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 0)], 0), None);
    st
}

#[test]
fn a_grown_count_shows_a_banner() {
    let mut st = seeded();
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 1)], 10_000), Some("!a".into()));
}

#[test]
fn a_room_seen_for_the_first_time_does_not_fire() {
    let mut st = BannerState::default();
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 5)], 10_000), None);
}

#[test]
fn a_muted_room_shows_no_banner() {
    let mut st = seeded();
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", true, 1)], 10_000), None);
}

#[test]
fn the_room_on_screen_shows_no_banner_and_quiets_no_other() {
    let mut st = BannerState::default();
    let open = |n| BannerRow { on_screen: true, ..row("!a", "join", false, n) };
    banner_decide(&mut st, &[open(0), row("!b", "join", false, 0)], 0);
    assert_eq!(banner_decide(&mut st, &[open(1), row("!b", "join", false, 0)], 10_000), None);
    assert_eq!(banner_decide(&mut st, &[open(1), row("!b", "join", false, 1)], 10_500), Some("!b".into()));
    // Closed again: what was read on screen is not news.
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 1), row("!b", "join", false, 1)], 20_000), None);
}

#[test]
fn a_second_signal_within_4s_shows_no_banner() {
    let mut st = seeded();
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 1)], 10_000), Some("!a".into()));
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 2)], 13_999), None);
}

#[test]
fn a_burst_keeps_extending_the_cooling() {
    let mut st = seeded();
    banner_decide(&mut st, &[row("!a", "join", false, 1)], 10_000);
    banner_decide(&mut st, &[row("!a", "join", false, 2)], 13_000);
    // 5 s after the first signal, but only 2 s after the second one.
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 3)], 15_000), None);
}

#[test]
fn a_quiet_period_over_4s_shows_a_banner_again() {
    let mut st = seeded();
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 1)], 10_000), Some("!a".into()));
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 2)], 14_000), Some("!a".into()));
}

#[test]
fn an_invite_shows_no_banner() {
    let mut st = BannerState::default();
    banner_decide(&mut st, &[row("!i", "invite", false, 0)], 0);
    assert_eq!(banner_decide(&mut st, &[row("!i", "invite", false, 3)], 10_000), None);
}

#[test]
fn an_unchanged_or_lower_count_shows_no_banner() {
    let mut st = seeded();
    banner_decide(&mut st, &[row("!a", "join", false, 3)], 10_000);
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 3)], 20_000), None);
    assert_eq!(banner_decide(&mut st, &[row("!a", "join", false, 1)], 30_000), None);
}

#[test]
fn two_rooms_growing_in_one_update_give_one_banner() {
    let mut st = BannerState::default();
    banner_decide(&mut st, &[row("!a", "join", false, 0), row("!b", "join", false, 0)], 0);
    let got = banner_decide(&mut st, &[row("!a", "join", false, 1), row("!b", "join", false, 1)], 10_000);
    assert_eq!(got, Some("!a".into()));
}

#[test]
fn the_json_answer_names_the_room_and_the_kind_and_is_empty_otherwise() {
    let acc = AccountState::default();
    assert_eq!(banner_json(&acc, r#"[{"id":"!a","membership":"join","notification_count":0}]"#, 0), "{}");
    let out = banner_json(&acc, r#"[{"id":"!a","membership":"join","notification_count":2}]"#, 10_000);
    let v: serde_json::Value = serde_json::from_str(&out).unwrap();
    assert_eq!(v["room_id"], "!a");
    assert_eq!(v["kind"], "new_message");
    assert!(banner_json(&acc, "nope", 0).contains("\"ok\":false"));
}
