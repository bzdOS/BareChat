// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: The core feeds its chat list model from the same row JSON it hands
//!   to Dart. These tests build tick row arrays with the keys `room_to_json` /
//!   `joined_room_json_async` emit and run them through
//!   `AccountState::feed_chat_list`, the helper both sync paths call, then
//!   read the result through `chat_list_state_json`. No network.

use crate::chat_list::chat_list_state_json;
use crate::client_types::AccountState;
use serde_json::{json, Value};

const ME: &str = "@me:hs";
const NOW: i64 = 5_000;

fn text_event(id: &str, sender: &str, body: &str, ts: i64) -> Value {
    json!({
        "id": id, "sender_id": sender, "sender_name": null, "body": body,
        "formatted_body": null, "message_type": "m.text", "event_type": "m.room.message",
        "origin_server_ts": ts, "redacted": false, "status": "sent", "content": {"body": body},
    })
}

fn image_event(id: &str, sender: &str, ts: i64) -> Value {
    json!({
        "id": id, "sender_id": sender, "body": "cat.png", "message_type": "m.image",
        "event_type": "m.room.message", "origin_server_ts": ts, "redacted": false,
        "content": {"body": "cat.png", "msgtype": "m.image"},
    })
}

/// One joined room row as a sync tick carries it (`merged_*` = the core merged the unread state).
fn joined(id: &str, ev: Value, ts: i64, notif: u64) -> Value {
    json!({
        "id": id, "name": id, "topic": null, "avatar_url": null, "is_direct_chat": false,
        "is_space": false, "membership": "join", "is_favourite": false, "is_low_priority": false,
        "is_archived": false, "is_marked_unread": false, "notification_count": notif,
        "highlight_count": 0, "unread_count": notif, "has_new_messages": notif > 0,
        "merged_notification_count": notif, "merged_unread_count": notif,
        "merged_has_new_messages": notif > 0,
        "tags": {}, "pinned_event_ids": [], "fully_read": null, "latest_event": ev,
        "latest_event_time": ts, "member_count": 3, "typing_user_ids": [],
        "new_events": [], "limited": false, "prev_batch": null,
    })
}

fn invite(id: &str) -> Value {
    json!({"id": id, "name": id, "membership": "invite", "is_direct_chat": false, "latest_event": null})
}

fn state(acc: &AccountState, cfg: &str) -> Value {
    let m = acc.chat_list.lock().unwrap();
    serde_json::from_str(&chat_list_state_json(&m, cfg, NOW)).unwrap()
}

fn ids(section: &Value) -> Vec<String> {
    section.as_array().unwrap().iter().map(|r| r["id"].as_str().unwrap().to_owned()).collect()
}

#[test]
fn two_ticks_give_order_preview_kind_and_unread_counts() {
    let acc = AccountState::default();
    // Tick 1: A (text, older), B (image, newer, 1 unread), an invite C.
    let t1 = vec![
        joined("!a:hs", text_event("$a1", "@bob:hs", "hello", 1_000), 1_000, 2),
        joined("!b:hs", image_event("$b1", "@bob:hs", 2_000), 2_000, 1),
        invite("!c:hs"),
    ];
    assert_eq!(acc.feed_chat_list(Some(ME), &t1, false), 0);
    let s = state(&acc, "");
    assert_eq!(s["ok"], true);
    let sec = &s["state"]["sections"];
    assert_eq!(ids(&sec["invites"]), ["!c:hs"]);
    assert_eq!(ids(&sec["active"]), ["!b:hs", "!a:hs"], "newer activity first");
    assert_eq!(sec["active"][0]["preview"]["kind"], "image");
    assert_eq!(sec["active"][1]["preview"]["kind"], "text");
    assert_eq!(sec["active"][1]["preview"]["text"], "hello");
    assert_eq!(sec["active"][0]["notification_count"], 1);
    assert_eq!(sec["active"][1]["notification_count"], 2);
    assert_eq!(s["state"]["counts"]["invites"], 1);
    assert_eq!(s["state"]["counts"]["total_notifications"], 3);
    let rev1 = s["rev"].as_u64().unwrap();

    // Tick 2: A gets a newer message; the core's merge lowers its count 2 -> 1.
    let t2 = vec![joined("!a:hs", text_event("$a2", "@bob:hs", "again", 3_000), 3_000, 1)];
    assert_eq!(acc.feed_chat_list(Some(ME), &t2, false), 0);
    let s = state(&acc, "");
    let sec = &s["state"]["sections"];
    assert_eq!(ids(&sec["active"]), ["!a:hs", "!b:hs"], "the bumped room moves to the top");
    assert_eq!(sec["active"][0]["preview"]["text"], "again");
    assert_eq!(sec["active"][0]["notification_count"], 1, "merged_* counts are authoritative, even lower");
    assert_eq!(s["state"]["counts"]["total_notifications"], 2);
    assert!(s["rev"].as_u64().unwrap() > rev1);
}

#[test]
fn bad_config_is_ok_false_and_an_identical_tick_keeps_rev() {
    let acc = AccountState::default();
    let tick = vec![joined("!a:hs", text_event("$a1", "@bob:hs", "hi", 1_000), 1_000, 1)];
    acc.feed_chat_list(Some(ME), &tick, false);

    let bad = state(&acc, "{not json");
    assert_eq!(bad["ok"], false);
    assert!(bad["error"].as_str().unwrap().contains("config"), "{bad}");
    assert!(bad.get("state").is_none());
    let wrong_type = state(&acc, r#"{"inactive_days":"many"}"#);
    assert_eq!(wrong_type["ok"], false);

    let first = state(&acc, "");
    acc.feed_chat_list(Some(ME), &tick, false);
    let second = state(&acc, "");
    assert_eq!(first["rev"], second["rev"], "an identical tick changes nothing");
    assert_eq!(first["state"], second["state"]);
}

#[test]
fn a_malformed_row_is_skipped_and_the_tick_still_applies() {
    let acc = AccountState::default();
    let tick = vec![
        json!("not an object"),
        json!({"id": 7}),
        json!({"name": "no id"}),
        json!({"id": "!bad:hs", "member_count": "many"}),
        joined("!ok:hs", text_event("$o", "@bob:hs", "kept", 1_000), 1_000, 0),
    ];
    assert_eq!(acc.feed_chat_list(Some(ME), &tick, false), 4);
    let s = state(&acc, "");
    assert_eq!(ids(&s["state"]["sections"]["active"]), ["!ok:hs"]);
}

#[test]
fn a_snapshot_adds_unknown_rooms_only() {
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &[joined("!a:hs", text_event("$a2", "@bob:hs", "fresh", 3_000), 3_000, 0)], false);
    let snap = vec![
        joined("!a:hs", text_event("$a1", "@bob:hs", "stale", 1_000), 1_000, 9),
        joined("!b:hs", text_event("$b1", "@bob:hs", "seed", 2_000), 2_000, 0),
    ];
    acc.feed_chat_list(Some(ME), &snap, true);
    let s = state(&acc, "");
    let active = &s["state"]["sections"]["active"];
    assert_eq!(ids(active), ["!a:hs", "!b:hs"]);
    assert_eq!(active[0]["preview"]["text"], "fresh", "a known room is never touched by a snapshot");
}

fn compute(rows: &[Value], cfg: &str) -> Value {
    let out = crate::chat_list::chat_list_compute_json(&Value::Array(rows.to_vec()).to_string(), ME, cfg, NOW);
    serde_json::from_str(&out).unwrap()
}

#[test]
fn compute_on_rows_gives_the_stateful_state() {
    let rows = vec![
        joined("!a:hs", text_event("$a1", "@bob:hs", "hello", 1_000), 1_000, 2),
        joined("!b:hs", image_event("$b1", "@bob:hs", 2_000), 2_000, 1),
        invite("!c:hs"),
    ];
    let acc = AccountState::default();
    acc.feed_chat_list(Some(ME), &rows, false);
    let stateful = state(&acc, "");
    let stateless = compute(&rows, "");
    assert_eq!(stateless["ok"], true);
    assert_eq!(stateless["state"]["sections"], stateful["state"]["sections"]);
    assert_eq!(stateless["state"]["counts"], stateful["state"]["counts"]);
    assert_eq!(ids(&stateless["state"]["sections"]["active"]), ["!b:hs", "!a:hs"]);
    assert_eq!(ids(&stateless["state"]["sections"]["invites"]), ["!c:hs"]);
}

#[test]
fn now_ms_in_the_config_overrides_the_clock() {
    let day = 86_400_000_i64;
    let rows = vec![joined("!old:hs", text_event("$o", "@bob:hs", "old", 1_000), 1_000, 0)];
    // The passed clock (NOW) is 4 s after the event: active.
    let s = compute(&rows, r#"{"inactive_days":30}"#);
    assert_eq!(ids(&s["state"]["sections"]["active"]), ["!old:hs"]);
    // Pinned 60 days later: the same room is inactive.
    let cfg = format!(r#"{{"inactive_days":30,"now_ms":{}}}"#, 1_000 + 60 * day);
    let s = compute(&rows, &cfg);
    assert_eq!(ids(&s["state"]["sections"]["inactive"]), ["!old:hs"]);
    assert!(s["state"]["sections"]["active"].as_array().unwrap().is_empty());
}

#[test]
fn compute_with_bad_json_is_ok_false() {
    let bad_rows = crate::chat_list::chat_list_compute_json("{not json", ME, "", NOW);
    let v: Value = serde_json::from_str(&bad_rows).unwrap();
    assert_eq!(v["ok"], false);
    let not_array = crate::chat_list::chat_list_compute_json(r#"{"id":"!a"}"#, ME, "", NOW);
    let v: Value = serde_json::from_str(&not_array).unwrap();
    assert_eq!(v["ok"], false);
    let bad_cfg = crate::chat_list::chat_list_compute_json("[]", ME, "{nope", NOW);
    let v: Value = serde_json::from_str(&bad_cfg).unwrap();
    assert_eq!(v["ok"], false);
}

#[test]
fn manual_order_is_one_flat_list_and_other_filters_keep_the_inactive_section() {
    let day = 86_400_000_i64;
    let mut old = joined("!old:hs", text_event("$o", "@bob:hs", "old", 1_000), 1_000, 0);
    old["is_direct_chat"] = json!(true);
    let mut fav = joined("!fav:hs", text_event("$f", "@bob:hs", "fav", 2_000), 2_000, 0);
    fav["is_favourite"] = json!(true);
    let rows = vec![old, fav, invite("!inv:hs")];
    let now = 1_000 + 60 * day;

    // Manual order: no invites, favourites or inactive section; the drag order rules.
    let cfg = format!(
        r#"{{"inactive_days":30,"now_ms":{now},"manual_order_mode":true,"manual_order":["!old:hs","!inv:hs","!fav:hs"]}}"#
    );
    let s = compute(&rows, &cfg);
    let sec = &s["state"]["sections"];
    assert_eq!(ids(&sec["active"]), ["!old:hs", "!inv:hs", "!fav:hs"]);
    for k in ["invites", "favourites", "inactive"] {
        assert!(sec[k].as_array().unwrap().is_empty(), "{k}: {s}");
    }

    // A filter other than all/invites/spaces/archived still splits off inactive rooms.
    let cfg = format!(r#"{{"inactive_days":30,"now_ms":{now},"view":{{"filter":"direct"}}}}"#);
    let s = compute(&rows, &cfg);
    assert_eq!(ids(&s["state"]["sections"]["inactive"]), ["!old:hs"]);
}

// REQ-FIND-009: effectively archived = tagged, or older than auto_archive_days
// with the exclusions (invite, favourite, notification, highlight, unknown time).
fn archive_rows() -> Vec<Value> {
    let day = 86_400_000_i64;
    let t = 100 * day; // "now" is pinned to t; the cutoff for 30 days is 70*day
    let old = 10 * day;
    let mk = |id: &str, ts: i64, notif: u64| joined(id, text_event(&format!("${id}"), "@bob:hs", "x", ts), ts, notif);
    let mut tagged = mk("!tagged:hs", t - 1_000, 0);
    tagged["is_archived"] = json!(true);
    let mut fav = mk("!fav:hs", old, 0);
    fav["is_favourite"] = json!(true);
    let mut hl = mk("!hl:hs", old, 0);
    hl["highlight_count"] = json!(1);
    vec![
        mk("!stale:hs", old, 0),
        tagged,
        fav,
        mk("!notif:hs", old, 2),
        hl,
        mk("!edge:hs", t - 30 * day, 0),
        mk("!edge1:hs", t - 30 * day - 1, 0),
        mk("!fresh:hs", t - day, 0),
        json!({"id": "!inv:hs", "name": "!inv:hs", "membership": "invite", "is_direct_chat": false, "latest_event": null}),
    ]
}

fn archive_state(rows: &[Value], extra: &str) -> Value {
    let t = 100 * 86_400_000_i64;
    compute(rows, &format!(r#"{{"auto_archive_days":30,"now_ms":{t}{extra}}}"#))
}

fn listed(s: &Value) -> Vec<String> {
    let sec = &s["state"]["sections"];
    let mut v = Vec::new();
    for k in ["invites", "favourites", "active", "inactive"] {
        v.extend(ids(&sec[k]));
    }
    v.sort();
    v
}

#[test]
fn archived_filter_shows_exactly_the_effectively_archived_rooms() {
    let s = archive_state(&archive_rows(), r#","view":{"filter":"archived"}"#);
    // tagged; stale; the one-ms-older boundary room. NOT: the exact cutoff,
    // favourite, notification, highlight, invite, fresh.
    assert_eq!(listed(&s), ["!edge1:hs", "!stale:hs", "!tagged:hs"]);
    assert_eq!(s["state"]["counts"]["archived"], 3);
}

#[test]
fn other_filters_exclude_effectively_archived_rooms() {
    let s = archive_state(&archive_rows(), "");
    assert_eq!(listed(&s), ["!edge:hs", "!fav:hs", "!fresh:hs", "!hl:hs", "!inv:hs", "!notif:hs"]);
}

#[test]
fn auto_archive_off_archives_only_the_tagged_room() {
    let t = 100 * 86_400_000_i64;
    let s = compute(&archive_rows(), &format!(r#"{{"now_ms":{t},"view":{{"filter":"archived"}}}}"#));
    assert_eq!(listed(&s), ["!tagged:hs"]);
}

#[test]
fn unknown_activity_time_is_never_auto_archived() {
    let mut r = joined("!zero:hs", Value::Null, 0, 0);
    r["latest_event"] = Value::Null;
    r["latest_event_time"] = json!(0);
    let s = archive_state(&[r], r#","view":{"filter":"archived"}"#);
    assert!(listed(&s).is_empty());
}

#[test]
fn a_new_event_brings_an_auto_archived_room_back() {
    let day = 86_400_000_i64;
    let t = 100 * day;
    let old = joined("!r:hs", text_event("$a", "@bob:hs", "x", 10 * day), 10 * day, 0);
    let s = archive_state(&[old], r#","view":{"filter":"archived"}"#);
    assert_eq!(listed(&s), ["!r:hs"]);
    let revived = joined("!r:hs", text_event("$b", "@bob:hs", "y", t - 1_000), t - 1_000, 0);
    let s = archive_state(&[revived.clone()], r#","view":{"filter":"archived"}"#);
    assert!(listed(&s).is_empty(), "{s}");
    let s = archive_state(&[revived], "");
    assert_eq!(listed(&s), ["!r:hs"]);
}

#[test]
fn search_still_reaches_archived_rooms() {
    let s = archive_state(&archive_rows(), r#","view":{"query":"stale"}"#);
    assert_eq!(listed(&s), ["!stale:hs"]);
}

#[test]
fn inactive_days_is_independent_of_auto_archive_days() {
    // 90-day-old room, auto-archive off: it is in the fixed 30-day INACTIVE section.
    let day = 86_400_000_i64;
    let rows = vec![joined("!o:hs", text_event("$o", "@bob:hs", "x", day), day, 0)];
    let s = compute(&rows, &format!(r#"{{"now_ms":{}}}"#, 100 * day));
    assert_eq!(ids(&s["state"]["sections"]["inactive"]), ["!o:hs"]);
}
