// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Behaviour tests of the pure chat-list model (`chat_list.rs`). Each
//!   test names the Dart test whose assertion it ports.

use crate::chat_list::*;

const ME: &str = "@me:x";
const DAY: i64 = 86_400_000;
const NOW: i64 = 1_780_000_000_000;

fn row(id: &str) -> RowInput {
    RowInput { id: id.into(), membership: Membership::Join, ..Default::default() }
}
fn at(id: &str, t: i64) -> RowInput {
    RowInput { latest_event_time: t, ..row(id) }
}
fn ev(id: &str, ts: i64) -> LatestEvent {
    LatestEvent {
        id: id.into(),
        sender_id: Some("@bot:x".into()),
        event_type: Some("m.room.message".into()),
        message_type: Some("m.text".into()),
        body: Some("b".into()),
        origin_server_ts: ts,
        ..Default::default()
    }
}
fn with_ev(id: &str, e: LatestEvent) -> RowInput {
    RowInput { latest_event_time: e.origin_server_ts, latest_event: Some(e), ..row(id) }
}
fn model() -> ChatListModel {
    ChatListModel::new(Some(ME.into()))
}
fn cfg() -> ChatListConfig {
    ChatListConfig { inactive_days: 0, ..Default::default() }
}
fn ids(m: &ChatListModel, c: &ChatListConfig) -> Vec<String> {
    m.state(c, NOW).ids()
}
fn order(m: &ChatListModel) -> Vec<String> {
    ids(m, &cfg())
}
fn tick(m: &mut ChatListModel, rows: Vec<RowInput>) {
    m.apply_tick(rows, false);
}
fn preview(m: &ChatListModel, id: &str) -> Preview {
    let s = m.state(&cfg(), NOW);
    let sec = s.sections;
    sec.invites
        .into_iter()
        .chain(sec.favourites)
        .chain(sec.active)
        .chain(sec.inactive)
        .find(|r| r.id == id)
        .unwrap()
        .preview
}

// ---- ordering (room_sort_notice_no_bump_test.dart) ----

fn notice_model() -> ChatListModel {
    let mut m = model();
    let mut a = ev("$a1", 100);
    a.sender_id = Some("@u:x".into());
    let mut b = ev("$b1", 200);
    b.sender_id = Some("@u:x".into());
    tick(&mut m, vec![with_ev("!a", a), with_ev("!b", b)]);
    m
}
fn notice(id: &str, ts: i64) -> LatestEvent {
    LatestEvent { message_type: Some("m.notice".into()), ..ev(id, ts) }
}

#[test]
fn notice_from_another_user_does_not_lift_its_room() {
    // room_sort_notice_no_bump_test.dart: 'notice from another user does not lift its room'
    let mut m = notice_model();
    assert_eq!(order(&m), ["!b", "!a"]);
    tick(&mut m, vec![with_ev("!a", notice("$a2", 300))]);
    assert_eq!(order(&m), ["!b", "!a"]);
    // the preview still shows the notice
    assert_eq!(m.row("!a").unwrap().latest_event.as_ref().unwrap().id, "$a2");
    tick(&mut m, vec![with_ev("!a", notice("$a3", 400))]);
    assert_eq!(order(&m), ["!b", "!a"]);
}

#[test]
fn text_from_another_user_and_own_notice_lift() {
    // room_sort_notice_no_bump_test.dart: 'text from another user lifts its room', 'own notice lifts its room'
    let mut m = notice_model();
    tick(&mut m, vec![with_ev("!a", notice("$a2", 300))]);
    tick(&mut m, vec![with_ev("!a", ev("$a3", 350))]);
    assert_eq!(order(&m), ["!a", "!b"]);
    let mut m = notice_model();
    let mut own = notice("$a2", 300);
    own.sender_id = Some(ME.into());
    tick(&mut m, vec![with_ev("!a", own)]);
    assert_eq!(order(&m), ["!a", "!b"]);
}

#[test]
fn edit_reaction_redaction_and_state_do_not_lift_but_encrypted_does() {
    // room_sort_notice_no_bump_test.dart: 'edit, reaction, redaction and state event do not lift',
    // 'encrypted event (undecryptable) lifts its room'
    let mut m = notice_model();
    let mut edit = ev("$e", 300);
    edit.content = Some(serde_json::json!({"m.relates_to": {"rel_type": "m.replace", "event_id": "$a1"}}));
    tick(&mut m, vec![with_ev("!a", edit)]);
    assert_eq!(order(&m), ["!b", "!a"]);
    for (t, ty) in [(310, "m.reaction"), (320, "m.room.redaction"), (330, "m.room.topic")] {
        let e = LatestEvent { event_type: Some(ty.into()), message_type: None, ..ev("$x", t) };
        tick(&mut m, vec![with_ev("!a", e)]);
        assert_eq!(order(&m), ["!b", "!a"], "{ty}");
    }
    let enc = LatestEvent { event_type: Some("m.room.encrypted".into()), message_type: None, ..ev("$u", 300) };
    tick(&mut m, vec![with_ev("!a", enc)]);
    assert_eq!(order(&m), ["!a", "!b"]);
}

#[test]
fn notice_only_rooms_keep_first_seen_order() {
    // room_sort_notice_no_bump_test.dart: 'notice-only rooms keep first-seen order, not each new notice'
    let mut m = notice_model();
    tick(&mut m, vec![with_ev("!n1", notice("$n1", 500)), with_ev("!n2", notice("$n2", 600))]);
    assert_eq!(order(&m), ["!n2", "!n1", "!b", "!a"]);
    tick(&mut m, vec![with_ev("!n1", notice("$n3", 700))]);
    assert_eq!(order(&m), ["!n2", "!n1", "!b", "!a"]);
}

// ---- new-room order (room_store_merged_test.dart: room_store_new_room_order_test group) ----

#[test]
fn just_created_room_without_messages_sorts_first_and_sort_time_falls_back() {
    // room_store_merged_test.dart: 'just-created room without messages sorts first',
    // 'sortTime prefers the last event, falls back to join time'
    let mut m = model();
    tick(&mut m, vec![at("!a", 1000), at("!b", 2000), at("!c", 3000)]);
    tick(&mut m, vec![RowInput { joined_at: 9000, ..row("!new") }]);
    assert_eq!(order(&m)[0], "!new");
    assert_eq!(m.sort_time("!new"), Some(9000));
    let mut m = model();
    tick(&mut m, vec![RowInput { latest_event_time: 5, joined_at: 9, ..row("!a") }, RowInput { joined_at: 9, ..row("!b") }, row("!z")]);
    assert_eq!(m.sort_time("!a"), Some(5));
    assert_eq!(m.sort_time("!b"), Some(9));
    assert_eq!(m.sort_time("!z"), Some(0));
}

#[test]
fn restored_room_keeps_join_time_and_old_room_is_not_pushed_by_stale_join() {
    // room_store_merged_test.dart: 'restored room with no back-filled event keeps its join time',
    // 'an older room is not pushed up by a stale join time'
    let mut m = model();
    tick(&mut m, vec![at("!a", 1000), RowInput { joined_at: 8000, ..row("!r") }]);
    tick(&mut m, vec![row("!r")]);
    assert_eq!(order(&m)[0], "!r");
    let mut m = model();
    tick(&mut m, vec![RowInput { joined_at: 100, latest_event_time: 500, ..row("!j") }, at("!a", 400)]);
    assert_eq!(order(&m)[0], "!j");
}

// ---- preview survives a tick without latest event ----

#[test]
fn tick_without_latest_event_keeps_preview_and_time() {
    // room_store_tick_without_latest_keeps_preview_test.dart: 'tick without latest event and same time keeps the preview'
    let mut m = model();
    tick(&mut m, vec![with_ev("!r", ev("$e", 5000))]);
    tick(&mut m, vec![at("!r", 5000)]);
    let r = m.row("!r").unwrap();
    assert_eq!(r.latest_event.as_ref().unwrap().id, "$e");
    assert_eq!(r.latest_event_time, 5000);
}

#[test]
fn empty_batch_entry_does_not_erase_a_known_preview() {
    // e2ee_preview_after_restart_test.dart: 'an empty batch entry does not erase a known preview'
    let mut m = model();
    tick(&mut m, vec![with_ev("!a", ev("$1", 5))]);
    tick(&mut m, vec![row("!a")]);
    assert_eq!(m.row("!a").unwrap().latest_event.as_ref().unwrap().body.as_deref(), Some("b"));
}

#[test]
fn hydrated_preview_survives_a_tick_without_cached_event() {
    // room_store_merged_test.dart: 'hydrated preview survives a sync tick without a cached event'
    // (also e2ee_preview_after_restart_test.dart: cold-loaded encrypted room gets its last message)
    let mut m = model();
    m.apply_tick(vec![at("!a", 1000), at("!b", 2000), row("!new")], true);
    assert!(m.hydrate_preview("!new", ev("$e", 9000)));
    assert_eq!(order(&m)[0], "!new");
    tick(&mut m, vec![at("!a", 1000), at("!b", 2000), row("!new")]);
    assert_eq!(order(&m)[0], "!new");
    assert!(m.row("!new").unwrap().latest_event.is_some());
    // a hydrate never overrides a real preview
    assert!(!m.hydrate_preview("!new", ev("$f", 9999)));
}

// The next three have no Dart test: the create-event time as the join time of a
// room that was there before the sign-in is core-only. A row whose tick had no
// event time is ordered by its join time (`activity_for`'s last resort); the first
// event time a later read brings takes its place.

fn joined(id: &str, t: i64) -> RowInput {
    RowInput { joined_at: t, ..row(id) }
}

#[test]
fn hydrated_preview_replaces_the_join_time_a_row_was_ordered_by() {
    let mut m = model();
    tick(&mut m, vec![at("!a", 5000), joined("!new", 100)]);
    assert_eq!(m.sort_time("!new"), Some(100), "no event time yet: ordered by the join time");
    assert_eq!(order(&m), vec!["!a", "!new"]);
    assert!(m.hydrate_preview("!new", ev("$e", 9000)));
    assert_eq!(m.sort_time("!new"), Some(9000), "the event time replaces the join time");
    assert_eq!(order(&m), vec!["!new", "!a"]);
}

#[test]
fn backfilled_time_replaces_the_join_time_a_row_was_ordered_by() {
    let mut m = model();
    tick(&mut m, vec![at("!a", 5000), joined("!new", 100)]);
    assert!(m.apply_backfill("!new", 9000, 0));
    assert_eq!(m.sort_time("!new"), Some(9000), "the read's time replaces the join time");
    assert_eq!(order(&m), vec!["!new", "!a"]);
}

#[test]
fn a_backfill_leaves_the_event_time_of_a_tick_alone() {
    let mut m = model();
    tick(&mut m, vec![RowInput { joined_at: 100, ..at("!r", 7000) }]);
    assert!(!m.apply_backfill("!r", 9000, 0), "a real tick value always wins");
    assert_eq!(m.sort_time("!r"), Some(7000));
}

// ---- leave handling (room_store_test.dart / room_store_merged_test.dart pending-leave groups) ----

fn with_m(id: &str, mem: Membership) -> RowInput {
    RowInput { membership: mem, ..row(id) }
}

#[test]
fn leave_is_confirmed_one_tick_later_and_reversal_keeps_the_room() {
    // room_store_test.dart: 'a genuine leave (never reversed) still eventually removes the room',
    // 'an invite reversing a leave also reconciles'; room_store_merged_test.dart:
    // 'leave room disappears from list after confirmation tick', 'non-leave membership clears pendingLeave'
    let mut m = model();
    tick(&mut m, vec![with_m("!r", Membership::Join)]);
    tick(&mut m, vec![with_m("!r", Membership::Leave)]);
    assert!(m.row("!r").is_some());
    tick(&mut m, vec![]);
    assert!(m.row("!r").is_none());
    tick(&mut m, vec![]);
    assert!(m.row("!r").is_none(), "room left elsewhere does not return on later ticks");

    let mut m = model();
    tick(&mut m, vec![with_m("!r", Membership::Join)]);
    tick(&mut m, vec![with_m("!r", Membership::Leave)]);
    tick(&mut m, vec![with_m("!r", Membership::Invite)]);
    tick(&mut m, vec![]);
    assert_eq!(m.row("!r").unwrap().membership, Membership::Invite);

    // a join tick after the drop resurrects it (the hold is released)
    let mut m = model();
    tick(&mut m, vec![with_m("!r", Membership::Join)]);
    tick(&mut m, vec![with_m("!r", Membership::Leave)]);
    tick(&mut m, vec![]);
    tick(&mut m, vec![with_m("!r", Membership::Join)]);
    assert!(m.row("!r").is_some());
}

#[test]
fn leave_is_kept_while_marked_unread_and_late_seed_cannot_bring_it_back() {
    // room_store.dart merge 'kept while marked unread' (room_store_test.dart helper room(isMarkedUnread));
    // addMissing: a dropped room is not added back by a stale local-store read
    let mut m = model();
    tick(&mut m, vec![RowInput { is_marked_unread: true, ..with_m("!r", Membership::Join) }]);
    tick(&mut m, vec![RowInput { is_marked_unread: true, ..with_m("!r", Membership::Leave) }]);
    tick(&mut m, vec![]);
    assert!(m.row("!r").is_some());

    let mut m = model();
    tick(&mut m, vec![with_m("!g", Membership::Join)]);
    tick(&mut m, vec![with_m("!g", Membership::Leave)]);
    tick(&mut m, vec![]);
    m.apply_tick(vec![with_m("!g", Membership::Join), row("!k")], true);
    assert!(m.row("!g").is_none());
    assert!(m.row("!k").is_some());
}

// ---- unread merge (room_store_test.dart) ----

fn unread(id: &str, n: u32, u: u32, h: bool, fr: &str, merged: bool) -> RowInput {
    RowInput {
        notification_count: n,
        unread_count: u,
        has_new_messages: h,
        fully_read: Some(fr.into()),
        unread_merged: merged,
        ..row(id)
    }
}

#[test]
fn unread_is_monotonic_until_read_marker_advances() {
    // room_store_test.dart: 'unread count stays monotonic until read marker advances'
    let mut m = model();
    tick(&mut m, vec![RowInput { notification_count: 10, has_new_messages: true, ..row("!r") }]);
    tick(&mut m, vec![RowInput { notification_count: 1, has_new_messages: true, ..row("!r") }]);
    assert_eq!(m.row("!r").unwrap().notification_count, 10);
    tick(&mut m, vec![RowInput { fully_read: Some("$e5".into()), ..row("!r") }]);
    assert_eq!(m.row("!r").unwrap().notification_count, 0);
}

#[test]
fn merged_unread_is_verbatim_and_unmerged_stays_monotonic() {
    // room_store_test.dart: 'merged_* fields present are taken verbatim even when lower',
    // 'merged_* zero resets counts without a fully_read change',
    // 'without merged_* the old monotonic rule still applies'
    let mut m = model();
    tick(&mut m, vec![unread("!m", 5, 5, true, "$e1", false)]);
    tick(&mut m, vec![unread("!m", 2, 1, false, "$e1", true)]);
    let r = m.row("!m").unwrap();
    assert_eq!((r.notification_count, r.unread_count, r.has_new_messages), (2, 1, false));
    tick(&mut m, vec![unread("!m", 0, 0, false, "$e1", true)]);
    let r = m.row("!m").unwrap();
    assert_eq!((r.notification_count, r.has_new_messages), (0, false));

    let mut m = model();
    tick(&mut m, vec![unread("!m", 5, 5, true, "$e1", false)]);
    tick(&mut m, vec![unread("!m", 2, 1, false, "$e1", false)]);
    let r = m.row("!m").unwrap();
    assert_eq!((r.notification_count, r.unread_count, r.has_new_messages), (5, 5, true));
}

// ---- encryption never reverts ----

#[test]
fn encryption_never_reverts_and_a_missing_reading_keeps_it() {
    // models.dart copyWith/encryptionReported + room_store.dart 318-325 (no Dart test names it)
    let mut m = model();
    tick(&mut m, vec![RowInput { is_encrypted: Some(true), ..row("!e") }]);
    tick(&mut m, vec![RowInput { is_encrypted: Some(false), ..row("!e") }]);
    assert_eq!(m.row("!e").unwrap().is_encrypted, Some(true));
    tick(&mut m, vec![row("!e")]);
    assert_eq!(m.row("!e").unwrap().is_encrypted, Some(true));
    // an unreported room stays unknown, not false
    tick(&mut m, vec![row("!u")]);
    assert_eq!(m.row("!u").unwrap().is_encrypted, None);
}

// ---- rev ----

#[test]
fn rev_is_unchanged_by_an_identical_tick_and_bumps_on_a_change() {
    let mut m = model();
    let rows = vec![with_ev("!a", ev("$1", 10)), at("!b", 5)];
    tick(&mut m, rows.clone());
    let r1 = m.rev;
    assert!(r1 > 0);
    tick(&mut m, rows.clone());
    assert_eq!(m.rev, r1);
    tick(&mut m, vec![]);
    assert_eq!(m.rev, r1);
    let mut changed = rows;
    changed[1].name = Some("renamed".into());
    tick(&mut m, changed);
    assert_eq!(m.rev, r1 + 1);
    assert_eq!(m.state(&cfg(), NOW).rev, m.rev);
}

// ---- deterministic order ----

#[test]
fn same_rows_in_any_input_order_give_the_same_list() {
    let rows = vec![at("!a", 100), at("!b", 100), at("!c", 300), at("!d", 100), RowInput { is_favourite: true, ..at("!f", 1) }];
    let mut m1 = model();
    tick(&mut m1, rows.clone());
    let mut m2 = model();
    let mut rev = rows.clone();
    rev.reverse();
    m2.apply_tick(rev, true);
    let mut m3 = model();
    for r in rows.iter().rev() {
        tick(&mut m3, vec![r.clone()]);
    }
    assert_eq!(order(&m1), order(&m2));
    assert_eq!(order(&m1), order(&m3));
    assert_eq!(order(&m1), ["!f", "!c", "!a", "!b", "!d"]);
}

#[test]
fn equal_timestamps_are_ordered_by_room_id() {
    let mut m = model();
    tick(&mut m, vec![at("!z", 50), at("!m", 50), at("!a", 50)]);
    assert_eq!(order(&m), ["!a", "!m", "!z"]);
}

#[test]
fn unread_first_with_space_aggregation_then_time() {
    // chat_list.dart comparator 335-350 and `_isUnread` with REQ-ROOM-007 aggregation
    let mut m = model();
    let space = RowInput { is_space: true, space_children: vec!["!child".into()], ..at("!space", 1) };
    let child = RowInput { notification_count: 3, has_new_messages: true, ..at("!child", 2) };
    tick(&mut m, vec![at("!new", 900), space, child, at("!old", 100)]);
    let mut c = cfg();
    c.view.filter = Filter::Unread;
    assert_eq!(ids(&m, &c), ["!child"]);
    let s = m.state(&cfg(), NOW);
    // the child is out of All (space child), the space is unread through it
    assert_eq!(s.ids(), ["!space", "!new", "!old"]);
    assert_eq!(s.sections.active[0].notification_count, 3);
    assert!(s.sections.active[0].unread);
    assert_eq!(s.counts.unread_rooms, 2);
    assert_eq!(s.counts.total_notifications, 3);
}

// ---- inactive rule (room_activity_test.dart + room_auto_archive_test.dart) ----

fn inactive_cfg() -> ChatListConfig {
    ChatListConfig::default()
}
fn is_in_inactive_section(r: RowInput) -> bool {
    let mut m = model();
    let id = r.id.clone();
    tick(&mut m, vec![r]);
    m.state(&inactive_cfg(), NOW).sections.inactive.iter().any(|x| x.id == id)
}

#[test]
fn inactive_threshold_boundary_and_default_is_30_days() {
    // room_activity_test.dart: 'threshold is 30 days', 'older than threshold is inactive, newer or equal is active';
    // room_auto_archive_test.dart: '30 days: 31 days old is archived', '30 days: 29 days old stays in main', 'off: nothing is hidden'
    assert_eq!(ChatListConfig::default().inactive_days, 30);
    assert!(is_in_inactive_section(at("!r", NOW - 31 * DAY)));
    assert!(is_in_inactive_section(at("!r", NOW - 30 * DAY - 1000)));
    assert!(!is_in_inactive_section(at("!r", NOW - 30 * DAY)));
    assert!(!is_in_inactive_section(at("!r", NOW - 29 * DAY)));
    let mut m = model();
    tick(&mut m, vec![at("!r", NOW - 2000 * DAY)]);
    let off = ChatListConfig { inactive_days: 0, ..Default::default() };
    assert!(m.state(&off, NOW).sections.inactive.is_empty());
    // the threshold is a config field
    let ninety = ChatListConfig { inactive_days: 90, ..Default::default() };
    let mut m = model();
    tick(&mut m, vec![at("!r", NOW - 60 * DAY)]);
    assert!(m.state(&ninety, NOW).sections.inactive.is_empty());
    assert_eq!(m.state(&inactive_cfg(), NOW).sections.inactive.len(), 1);
}

#[test]
fn inactive_never_for_attention_favourite_invite_or_unknown_time() {
    // room_activity_test.dart: 'unread, highlight, marked-unread, new messages keep a room active',
    // 'favourite and invite stay active', 'unknown activity time is not old';
    // room_auto_archive_test.dart: 'unread notifications or highlights keep the room in main', 'favourite stays in main',
    // 'invite stays in main', 'unknown activity time (0) stays in main'
    let old = NOW - 200 * DAY;
    assert!(is_in_inactive_section(at("!r", old)));
    assert!(!is_in_inactive_section(RowInput { notification_count: 1, ..at("!r", old) }));
    assert!(!is_in_inactive_section(RowInput { highlight_count: 1, ..at("!r", old) }));
    assert!(!is_in_inactive_section(RowInput { is_marked_unread: true, ..at("!r", old) }));
    assert!(!is_in_inactive_section(RowInput { has_new_messages: true, ..at("!r", old) }));
    assert!(!is_in_inactive_section(RowInput { is_favourite: true, ..at("!r", old) }));
    assert!(!is_in_inactive_section(RowInput { membership: Membership::Invite, ..at("!r", old) }));
    assert!(!is_in_inactive_section(row("!r")));
    // manually unread comes from the config
    let mut m = model();
    tick(&mut m, vec![at("!r", old)]);
    let c = ChatListConfig { manually_unread: vec!["!r".into()], ..Default::default() };
    assert!(m.state(&c, NOW).sections.inactive.is_empty());
}

#[test]
fn activity_time_wins_over_latest_event_time_and_a_new_event_revives() {
    // room_activity_test.dart: 'activityTime wins over latestEventTime';
    // room_auto_archive_test.dart: 'a new event brings the room back to main'
    let mut m = model();
    let mut e = ev("$1", NOW - DAY);
    e.sender_id = Some("@u:x".into());
    tick(&mut m, vec![RowInput { latest_event_time: NOW - 90 * DAY, ..with_ev("!r", e) }]);
    assert_eq!(m.sort_time("!r"), Some(NOW - DAY));
    assert!(m.state(&inactive_cfg(), NOW).sections.inactive.is_empty());
    let mut m = model();
    tick(&mut m, vec![with_ev("!r", ev("$1", NOW - 100 * DAY))]);
    assert_eq!(m.state(&inactive_cfg(), NOW).sections.inactive.len(), 1);
    tick(&mut m, vec![with_ev("!r", ev("$2", NOW))]);
    assert!(m.state(&inactive_cfg(), NOW).sections.inactive.is_empty());
}

#[test]
fn archived_tag_hides_outside_the_archived_filter_but_not_while_searching() {
    // room_auto_archive_test.dart: 'own archived tag stays archived with the setting off'
    let mut m = model();
    tick(&mut m, vec![RowInput { is_archived: true, name: Some("Alpha".into()), ..at("!a", NOW - DAY) }]);
    let mut c = cfg();
    assert!(ids(&m, &c).is_empty());
    c.view.filter = Filter::Archived;
    assert_eq!(ids(&m, &c), ["!a"]);
    let mut c = cfg();
    c.view.query = "alp".into();
    assert_eq!(ids(&m, &c), ["!a"]);
}

#[test]
fn archived_view_puts_the_room_with_the_newer_message_first() {
    // covers: REQ-ROOM-030
    // search_filter_test.dart: 'a message in an archived room sorts it to the top of the archived view'
    let arch = |id: &str, n: &str, t: i64| RowInput { is_archived: true, ..with_ev(id, ev(n, t)) };
    let mut m = model();
    tick(&mut m, vec![arch("!old", "$o1", NOW - 3 * DAY), arch("!new", "$n1", NOW - 2 * DAY), with_ev("!live", ev("$l1", NOW - 1000))]);
    let mut c = cfg();
    c.view.filter = Filter::Archived;
    assert_eq!(ids(&m, &c), ["!new", "!old"]);
    // a new message in the older archived room moves it to the top; it stays archived
    tick(&mut m, vec![arch("!old", "$o2", NOW - 500)]);
    assert_eq!(ids(&m, &c), ["!old", "!new"]);
    // the non-archived room is not in the archived view
    assert!(!ids(&m, &c).contains(&"!live".to_string()));
}

// ---- visibility ----

#[test]
fn invites_hidden_and_not_counted_with_auto_accept() {
    // chat_list.dart `_filteredRooms` REQ-ROOM-032 / `_inviteCount`
    let mut m = model();
    tick(&mut m, vec![with_m("!i", Membership::Invite), at("!j", 5)]);
    let s = m.state(&cfg(), NOW);
    assert_eq!(s.sections.invites.len(), 1);
    assert_eq!(s.counts.invites, 1);
    let c = ChatListConfig { auto_accept_invites: true, ..cfg() };
    let s = m.state(&c, NOW);
    assert!(s.sections.invites.is_empty());
    assert_eq!(s.counts.invites, 0);
}

#[test]
fn filters_search_hide_flags_and_space_children() {
    // chat_list.dart `_filteredRooms` 221-351
    let mut m = model();
    tick(&mut m, vec![
        RowInput { is_direct_chat: true, name: Some("Dan".into()), ..at("!dm", 10) },
        RowInput { name: Some("Group".into()), topic: Some("pizza".into()), has_new_messages: true, ..at("!g", 20) },
        RowInput { is_low_priority: true, ..at("!low", 30) },
        RowInput { is_muted: true, ..at("!mute", 40) },
        RowInput { is_space: true, space_children: vec!["!kid".into()], ..at("!sp", 50) },
        at("!kid", 60),
    ]);
    let with = |f: Filter| {
        let mut c = cfg();
        c.view.filter = f;
        ids(&m, &c)
    };
    assert_eq!(with(Filter::Direct), ["!dm"]);
    assert_eq!(with(Filter::Spaces), ["!sp"]);
    assert_eq!(with(Filter::Muted), ["!mute"]);
    assert_eq!(with(Filter::Groups), ["!g", "!kid", "!mute", "!low"]);
    // the child of a space is out of All, the unread room comes first
    assert_eq!(ids(&m, &cfg()), ["!g", "!sp", "!mute", "!low", "!dm"]);
    let mut c = cfg();
    c.view.query = "PIZZA".into();
    assert_eq!(ids(&m, &c), ["!g"]);
    c.view.query = "!kid".into();
    assert_eq!(ids(&m, &c), ["!kid"]);
    let c = ChatListConfig { hide_low_priority: true, hide_read: true, ..cfg() };
    assert_eq!(ids(&m, &c), ["!g"]);
    // hide-empty drops a space with no unread, keeps one with an unread child
    let mut c = cfg();
    c.view.hide_empty_spaces = true;
    assert!(!ids(&m, &c).contains(&"!sp".to_string()));
    let mut m2 = model();
    tick(&mut m2, vec![
        RowInput { is_space: true, space_children: vec!["!kid".into()], ..at("!sp", 50) },
        RowInput { has_new_messages: true, ..at("!kid", 60) },
    ]);
    assert!(ids(&m2, &c).contains(&"!sp".to_string()));
}

#[test]
fn manual_order_and_folders_and_mentions() {
    // chat_list.dart manual order 319-332, folder filter, `_isMention`
    let mut m = model();
    let mut mention = ev("$m", 1);
    mention.body = Some(format!("hi @{ME}"));
    tick(&mut m, vec![with_ev("!a", mention), at("!b", 20), at("!c", 30), at("!d", 40)]);
    let c = ChatListConfig {
        manual_order_mode: true,
        manual_order: vec!["!c".into(), "!a".into()],
        ..cfg()
    };
    assert_eq!(ids(&m, &c), ["!c", "!a", "!d", "!b"]);
    let mut c = cfg();
    c.view.filter = Filter::Mentions;
    assert_eq!(ids(&m, &c), ["!a"]);
    let mut c = cfg();
    c.folders.insert("!b".into(), "work".into());
    c.view.folder = Some("work".into());
    assert_eq!(ids(&m, &c), ["!b"]);
}

#[test]
fn counts_total_includes_manual_unread_of_unknown_rooms() {
    // chat_list.dart `_totalUnread` 376-416
    let mut m = model();
    tick(&mut m, vec![RowInput { notification_count: 4, ..at("!a", 1) }, at("!b", 2)]);
    let c = ChatListConfig { manually_unread: vec!["!b".into(), "!gone".into()], ..cfg() };
    let s = m.state(&c, NOW);
    assert_eq!(s.counts.total_notifications, 4 + 1);
    assert_eq!(s.counts.unread_rooms, 2);
}

// ---- preview (utd_preview_text_test.dart and the chat_list_item chain) ----

#[test]
fn undecryptable_latest_event_by_reason() {
    // utd_preview_text_test.dart: 'undecrypted latest event: unavailable on this device'
    let mut m = model();
    let enc = |reason: Option<&str>| LatestEvent {
        id: "$u".into(),
        event_type: Some("m.room.encrypted".into()),
        utd_reason: reason.map(str::to_owned),
        ..Default::default()
    };
    let room = |e| RowInput { is_direct_chat: true, is_encrypted: Some(true), latest_event: Some(e), ..row("!u") };
    tick(&mut m, vec![room(enc(None))]);
    assert_eq!(preview(&m, "!u").kind, PreviewKind::Undecryptable);
    tick(&mut m, vec![room(LatestEvent { id: "$w".into(), ..enc(Some("waiting")) })]);
    assert_eq!(preview(&m, "!u").kind, PreviewKind::UndecryptableWaiting);
    tick(&mut m, vec![room(LatestEvent { id: "$n".into(), ..enc(Some("unavailable")) })]);
    assert_eq!(preview(&m, "!u").kind, PreviewKind::UndecryptableNoKey);
}

#[test]
fn encrypted_room_with_no_latest_event_is_encrypted_not_empty() {
    // utd_preview_text_test.dart: 'encrypted room with no readable event keeps generic text';
    // e2ee_preview_after_restart_test.dart cold seed: room is_encrypted=true, no latest event
    let mut m = model();
    tick(&mut m, vec![
        RowInput { is_direct_chat: true, is_encrypted: Some(true), latest_event_time: 1_700_000_000_000, ..row("!g") },
        // a group after restart: no latest event, no time, known encrypted, members known
        RowInput { is_encrypted: Some(true), member_count: 5, ..row("!grp") },
        // encryption not read yet, but there is traffic
        RowInput { has_new_messages: true, ..row("!unk") },
        // not encrypted, group with members: the member count, not "encrypted"
        RowInput { is_encrypted: Some(false), member_count: 3, latest_event_time: 5, ..row("!plain") },
        RowInput { is_direct_chat: true, ..row("!empty") },
    ]);
    assert_eq!(preview(&m, "!g").kind, PreviewKind::Encrypted);
    assert_eq!(preview(&m, "!grp").kind, PreviewKind::Encrypted);
    assert_eq!(preview(&m, "!unk").kind, PreviewKind::Encrypted);
    let p = preview(&m, "!plain");
    assert_eq!((p.kind, p.text.as_deref()), (PreviewKind::Members, Some("3")));
    assert_eq!(preview(&m, "!empty").kind, PreviewKind::Empty);
}

#[test]
fn preview_kinds_for_media_text_call_typing_and_sender() {
    // chat_list_item.dart 99-181
    let mut m = model();
    let mk = |id: &str, mt: Option<&str>, body: &str| LatestEvent {
        message_type: mt.map(str::to_owned),
        body: Some(body.into()),
        ..ev(id, 1)
    };
    let mut cap = mk("$c", Some("m.image"), "photo.jpg");
    cap.content = Some(serde_json::json!({"info": {"caption": "sunset"}}));
    let mut call = ev("$call", 1);
    call.event_type = Some("m.call.invite".into());
    let mut st = ev("$st", 1);
    st.event_type = Some("m.sticker".into());
    st.message_type = None;
    let own_msg = LatestEvent { sender_id: Some(ME.into()), ..mk("$o", Some("m.text"), "mine") };
    tick(&mut m, vec![
        with_ev("!img", cap),
        with_ev("!file", mk("$f", Some("m.file"), "a.pdf")),
        with_ev("!aud", mk("$a", Some("m.audio"), "v")),
        with_ev("!vid", mk("$v", Some("m.video"), "v")),
        with_ev("!txt", mk("$t", Some("m.text"), "hello")),
        with_ev("!call", call),
        with_ev("!st", st),
        with_ev("!own", own_msg),
        RowInput { typing_user_ids: vec!["@bob:x".into()], ..with_ev("!ty1", mk("$t1", Some("m.text"), "x")) },
        RowInput { typing_user_ids: vec!["@a:x".into(), "@b:x".into()], ..row("!ty2") },
    ]);
    let p = preview(&m, "!img");
    assert_eq!((p.kind, p.text.as_deref()), (PreviewKind::Image, Some("sunset")));
    assert_eq!(preview(&m, "!file").text.as_deref(), Some("a.pdf"));
    assert_eq!(preview(&m, "!aud").kind, PreviewKind::Audio);
    assert_eq!(preview(&m, "!vid").kind, PreviewKind::Video);
    assert_eq!(preview(&m, "!call").kind, PreviewKind::Call);
    assert_eq!(preview(&m, "!st").kind, PreviewKind::Sticker);
    let t = preview(&m, "!txt");
    assert_eq!((t.kind, t.text.as_deref(), t.sender_id.as_deref(), t.own), (PreviewKind::Text, Some("hello"), Some("@bot:x"), false));
    let o = preview(&m, "!own");
    assert!(o.own && o.sender_id.is_none());
    let t1 = preview(&m, "!ty1");
    assert_eq!((t1.kind, t1.text.as_deref()), (PreviewKind::Typing, Some("bob")));
    assert!(t1.sender_id.is_none());
    let t2 = preview(&m, "!ty2");
    assert_eq!((t2.kind, t2.text.as_deref()), (PreviewKind::Typing, Some("2")));
}

#[test]
fn reaction_or_hidden_latest_event_is_no_preview() {
    // chat_list_item.dart 75-80: unpreviewable or hidden event is not a preview
    let mut m = model();
    tick(&mut m, vec![RowInput { is_encrypted: Some(false), ..with_ev("!a", ev("$1", 5)) }]);
    let c = ChatListConfig { hidden_event_ids: vec!["$1".into()], ..cfg() };
    let s = m.state(&c, NOW);
    let a = s.sections.active.iter().find(|r| r.id == "!a").unwrap();
    assert_eq!(a.preview.kind, PreviewKind::Empty);
}

#[test]
fn mention_is_one_function() {
    // chat_list_item.dart 111-116 and chat_list.dart `_isMention` 392-397
    let mut e = ev("$1", 1);
    e.body = Some(format!("ping @{ME} now"));
    assert!(is_mention(Some(&e), Some(ME)));
    assert!(!is_mention(Some(&e), None));
    assert!(!is_mention(None, Some(ME)));
    e.sender_id = Some(ME.into());
    assert!(!is_mention(Some(&e), Some(ME)));
}

#[test]
fn json_round_trip_of_a_core_row() {
    // the producer deserializes room_json's keys straight into RowInput
    let j = serde_json::json!({
        "id": "!r:x", "membership": "join", "is_direct_chat": true, "latest_event_time": 7,
        "latest_event": {"id": "$1", "sender_id": "@a:x", "body": "hi", "event_type": "m.room.message", "message_type": "m.text", "origin_server_ts": 7},
        "is_encrypted": true, "unknown_future_key": 1
    });
    let r: RowInput = serde_json::from_value(j).unwrap();
    assert_eq!(r.membership, Membership::Join);
    assert_eq!(r.is_encrypted, Some(true));
    assert_eq!(r.latest_event.unwrap().body.as_deref(), Some("hi"));
    let m: RowInput = serde_json::from_value(serde_json::json!({"id": "!z", "membership": "ban"})).unwrap();
    assert_eq!(m.membership, Membership::Ban);
}
