// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! purpose: Behaviour tests of the pure timeline-view model (`timeline_view.rs`).
//!   Each test names the Dart test or Dart rule it ports.

use crate::timeline_view::*;
use serde_json::json;

fn ev(v: serde_json::Value) -> EventInput {
    serde_json::from_value(v).unwrap()
}
fn msg(id: &str) -> EventInput {
    ev(json!({"id": id, "sender_id": "@bob:x", "body": format!("message {id}"), "message_type": "m.text", "event_type": "m.room.message"}))
}
fn reaction(id: &str) -> EventInput {
    ev(json!({"id": id, "sender_id": "@bob:x", "event_type": "m.reaction", "content": {"m.relates_to": {"rel_type": "m.annotation", "event_id": "$t", "key": "x"}}}))
}
fn state(id: &str, t: &str) -> EventInput {
    ev(json!({"id": id, "sender_id": "@bob:x", "body": "", "event_type": t, "content": {"membership": "join"}}))
}
fn vis(e: &EventInput, cfg: &TimelineViewConfig) -> Visibility {
    visibility(e, cfg, &VisCtx::from_events(std::slice::from_ref(e), cfg, "@me:x"))
}
fn plain() -> TimelineViewConfig {
    TimelineViewConfig::default()
}

#[test]
fn plain_message_is_shown() {
    assert_eq!(vis(&msg("$a"), &plain()), Visibility::Shown);
}

// reaction_not_a_bubble_test.dart
#[test]
fn reaction_is_hidden_plain_and_encrypted() {
    assert_eq!(vis(&reaction("$r"), &plain()), Visibility::HiddenReaction);
    let enc = ev(json!({"id": "$e", "event_type": "m.room.encrypted", "content": {"m.relates_to": {"rel_type": "m.annotation"}}}));
    assert_eq!(vis(&enc, &plain()), Visibility::HiddenReaction);
    let enc_msg = ev(json!({"id": "$e2", "event_type": "m.room.encrypted", "content": {}}));
    assert_eq!(vis(&enc_msg, &plain()), Visibility::Shown);
}

// redacted_reaction_hidden_test.dart
#[test]
fn redacted_reaction_stays_hidden_but_redacted_message_is_shown() {
    let r = reaction("$r");
    let mut red = ev(json!({"id": "$r", "redacted": true, "event_type": "m.room.message"}));
    let other = ev(json!({"id": "$m", "redacted": true, "event_type": "m.room.message", "body": ""}));
    let cfg = plain();
    let all = vec![r, red.clone(), other.clone()];
    let ctx = VisCtx::from_events(&all, &cfg, "@me:x");
    assert_eq!(visibility(&red, &cfg, &ctx), Visibility::HiddenReaction);
    assert_eq!(visibility(&other, &cfg, &ctx), Visibility::Shown);
    red.redacted = false;
    assert_eq!(visibility(&red, &cfg, &ctx), Visibility::Shown, "the id rule needs `redacted` too");
}

#[test]
fn unreact_redaction_marks_target_as_reaction() {
    let unreact = ev(json!({"id": "$x", "event_type": "m.room.redaction", "content": {"redacts": "$r", "reason": "unreact"}}));
    let gone = ev(json!({"id": "$r", "redacted": true, "event_type": "m.room.message"}));
    assert_eq!(visible_ids(&[unreact, gone], &plain(), "@me:x"), Vec::<String>::new());
}

// redaction_applied_test.dart: the redaction event itself is bookkeeping.
#[test]
fn redaction_event_is_hidden_with_top_level_redacts() {
    let r = ev(json!({"id": "$x", "event_type": "m.room.redaction", "redacts": "$m"}));
    assert_eq!(r.redacts_id(), Some("$m"));
    assert_eq!(vis(&r, &plain()), Visibility::HiddenRedaction);
    let target = ev(json!({"id": "$m", "redacted": true, "body": "", "event_type": "m.room.message", "message_type": "m.text"}));
    assert_eq!(visible_ids(&[r, target], &plain(), "@me:x"), vec!["$m"]);
}

// chat_controller.dart:887 thread replies vs root; search keeps them.
#[test]
fn thread_reply_hidden_root_shown_search_keeps_reply() {
    let reply = ev(json!({"id": "$rep", "body": "hi", "message_type": "m.text", "event_type": "m.room.message",
        "content": {"m.relates_to": {"rel_type": "m.thread", "event_id": "$root"}}}));
    let root = ev(json!({"id": "$root", "body": "hi root", "message_type": "m.text", "event_type": "m.room.message",
        "content": {"x_thread_summary": {"count": 1}}}));
    assert_eq!(vis(&reply, &plain()), Visibility::HiddenThreadReply);
    assert_eq!(vis(&root, &plain()), Visibility::Shown);
    let cfg = TimelineViewConfig { search_query: "hi".into(), ..plain() };
    assert_eq!(vis(&reply, &cfg), Visibility::Shown);
}

#[test]
fn reply_quote_is_not_a_thread() {
    let q = ev(json!({"id": "$q", "body": "b", "event_type": "m.room.message", "content": {"m.relates_to": {"m.in_reply_to": {"event_id": "$x"}}}}));
    assert_eq!(vis(&q, &plain()), Visibility::Shown);
}

// ignored_users_filter_test.dart
#[test]
fn ignored_sender_hidden_unknown_sender_shown() {
    let cfg = TimelineViewConfig { ignored_users: vec!["@bob:x".into()], ..plain() };
    assert_eq!(vis(&msg("$a"), &cfg), Visibility::HiddenOther);
    let nosender = ev(json!({"id": "$n", "body": "b", "event_type": "m.room.message"}));
    assert_eq!(vis(&nosender, &cfg), Visibility::Shown);
    let alice = ev(json!({"id": "$al", "sender_id": "@alice:x", "body": "b", "event_type": "m.room.message"}));
    assert_eq!(vis(&alice, &cfg), Visibility::Shown);
}

// REQ-THEME-011 hideStateEvents
#[test]
fn hide_state_events_toggle() {
    let st = state("$s", "m.room.name");
    assert_eq!(vis(&st, &plain()), Visibility::Shown, "toggle off keeps state");
    let cfg = TimelineViewConfig { hide_state_events: true, ..plain() };
    assert_eq!(vis(&st, &cfg), Visibility::HiddenState);
    assert_eq!(vis(&msg("$m"), &cfg), Visibility::Shown);
    let with_body = ev(json!({"id": "$b", "body": "x", "event_type": "m.room.topic"}));
    assert_eq!(vis(&with_body, &cfg), Visibility::Shown, "state with a body is kept");
    let no_body = ev(json!({"id": "$nb", "event_type": "m.room.topic"}));
    assert_eq!(vis(&no_body, &cfg), Visibility::HiddenState, "null body counts as empty");
}

#[test]
fn non_room_event_is_not_unimportant_state() {
    let e = ev(json!({"id": "$c", "body": "", "event_type": "m.call.invite"}));
    let cfg = TimelineViewConfig { hide_state_events: true, ..plain() };
    assert_eq!(vis(&e, &cfg), Visibility::Shown);
}

// REQ-CHAT-057 hideAccountEvents, independent of hideStateEvents
#[test]
fn hide_account_events_toggle_is_independent() {
    let member = state("$j", "m.room.member");
    let invite = state("$i", "m.room.third_party_invite");
    let name = state("$n", "m.room.name");
    let cfg = TimelineViewConfig { hide_account_events: true, ..plain() };
    assert_eq!(vis(&member, &cfg), Visibility::HiddenState);
    assert_eq!(vis(&invite, &cfg), Visibility::HiddenState);
    assert_eq!(vis(&name, &cfg), Visibility::Shown, "only account events");
    // member event WITH a body is not state noise but is still an account event
    let m2 = ev(json!({"id": "$m2", "body": "joined", "event_type": "m.room.member"}));
    let cfg_s = TimelineViewConfig { hide_state_events: true, ..plain() };
    assert_eq!(vis(&m2, &cfg_s), Visibility::Shown);
    assert_eq!(vis(&m2, &cfg), Visibility::HiddenState);
}

#[test]
fn redaction_markers_are_not_state_noise() {
    let e = ev(json!({"id": "$x", "body": "", "event_type": "m.room.redacted"}));
    assert!(!e.is_unimportant_state());
}

// reaction_edit_single_bubble_test.dart: an edit event is not hidden in the
// plain view (Dart folds it in earlier); a shown original with an edit stays shown.
#[test]
fn edit_of_shown_event_original_and_edit_both_shown_in_plain_view() {
    let orig = msg("$o");
    let edit = ev(json!({"id": "$e", "sender_id": "@bob:x", "body": "* new", "message_type": "m.text", "event_type": "m.room.message",
        "content": {"m.relates_to": {"rel_type": "m.replace", "event_id": "$o"}}}));
    assert_eq!(visible_ids(&[orig, edit], &plain(), "@me:x"), vec!["$o", "$e"]);
}

// #2524 filterSearchResults: no pre-edit event in search
#[test]
fn search_hides_superseded_original_keeps_edit() {
    let orig = ev(json!({"id": "$o", "sender_id": "@bob:x", "body": "old text", "message_type": "m.text", "event_type": "m.room.message"}));
    let edit = ev(json!({"id": "$e", "sender_id": "@bob:x", "body": "old text fixed", "message_type": "m.text", "event_type": "m.room.message",
        "content": {"m.relates_to": {"rel_type": "m.replace", "event_id": "$o"}}}));
    let cfg = TimelineViewConfig { search_query: "OLD".into(), ..plain() };
    let ctx = VisCtx::from_events(&[orig.clone(), edit.clone()], &cfg, "@me:x");
    assert_eq!(visibility(&orig, &cfg, &ctx), Visibility::HiddenEdit);
    assert_eq!(visibility(&edit, &cfg, &ctx), Visibility::Shown);
}

// #1999 search: state and reactions never match; sender matches; non-match hidden
#[test]
fn search_rules() {
    let cfg = TimelineViewConfig { search_query: "bob".into(), ..plain() };
    assert_eq!(vis(&msg("$a"), &cfg), Visibility::Shown, "sender match");
    let nobody_state = ev(json!({"id": "$s", "sender_id": "@bob:x", "event_type": "m.room.name"}));
    assert_eq!(vis(&nobody_state, &cfg), Visibility::HiddenState);
    assert_eq!(vis(&reaction("$r"), &cfg), Visibility::HiddenReaction);
    let miss = TimelineViewConfig { search_query: "zzz".into(), ..plain() };
    assert_eq!(vis(&msg("$a"), &miss), Visibility::HiddenOther);
    let no_msgtype = ev(json!({"id": "$n", "sender_id": "@bob:x", "body": "bob", "event_type": "m.room.message"}));
    assert_eq!(vis(&no_msgtype, &cfg), Visibility::HiddenOther, "not a message");
    let sticker = ev(json!({"id": "$st", "sender_id": "@bob:x", "body": "bob", "event_type": "m.sticker"}));
    assert_eq!(vis(&sticker, &cfg), Visibility::Shown, "sticker gets m.sticker");
}

#[test]
fn unknown_keys_ignored_and_config_defaults() {
    let e: EventInput = serde_json::from_str(r#"{"id":"$a","zzz":1,"status":"sent","origin_server_ts":5}"#).unwrap();
    assert_eq!(e.id, "$a");
    let c: TimelineViewConfig = serde_json::from_str(r#"{"hide_state_events":true,"future":1}"#).unwrap();
    assert!(c.hide_state_events && !c.hide_account_events && c.ignored_users.is_empty());
    let c0: TimelineViewConfig = serde_json::from_str("{}").unwrap();
    assert!(c0.search_query.is_empty());
}

#[test]
fn visible_ids_keeps_order_and_filters_mixed_page() {
    let evs = vec![msg("$1"), reaction("$r"), msg("$2"), state("$s", "m.room.member")];
    let cfg = TimelineViewConfig { hide_account_events: true, ..plain() };
    assert_eq!(visible_ids(&evs, &cfg, "@me:x"), vec!["$1", "$2"]);
}

// --- paging: chat_view_auto_page_hidden_history_test.dart ---

#[test]
fn page_more_rules_in_dart_order() {
    use PageDecision::*;
    use StopReason::*;
    assert_eq!(page_more(0, 0, 0, false, true), Fetch);
    assert_eq!(page_more(0, 5, 0, false, false), Stop(NoMoreHistory));
    assert_eq!(page_more(0, 5, 0, true, true), Stop(CanScroll));
    assert_eq!(page_more(1, 1, 3, false, true), Stop(NoVisibleProgress));
    assert_eq!(page_more(1, 1, 2, false, true), Fetch);
    assert_eq!(page_more(1, 2, 3, false, true), Fetch, "new visible event resets the budget");
    assert_eq!(page_more(1, 1, 99, false, false), Stop(NoMoreHistory), "has_more checked first");
}

// (a) only hidden older pages: paging stops at the bound.
#[test]
fn forty_hidden_pages_make_at_most_three_fetches() {
    let mut p = AutoPager::default();
    let mut fetches = 0;
    let mut last = PageDecision::Fetch;
    for _ in 0..40 {
        last = p.decide(1, false, true);
        if last == PageDecision::Fetch {
            fetches += 1;
        }
    }
    assert_eq!(fetches, 3);
    assert_eq!(last, PageDecision::Stop(StopReason::NoVisibleProgress));
}

// (a) with real events: 5 reactions per page never raise the visible count.
#[test]
fn hidden_only_pages_via_visible_ids_stop_at_bound() {
    let mut events = vec![msg("$m0")];
    let mut p = AutoPager::default();
    let mut fetches = 0;
    for n in 1..=40 {
        let v = visible_ids(&events, &plain(), "@me:x").len();
        if p.decide(v, false, true) != PageDecision::Fetch {
            break;
        }
        fetches += 1;
        for i in 0..5 {
            events.push(reaction(&format!("$r{n}.{i}")));
        }
    }
    assert_eq!(fetches, 3);
}

// (b) a visible event resets the bound and shows.
#[test]
fn visible_event_resets_the_bound() {
    let mut p = AutoPager::default();
    let mut visible = 1;
    let mut fetches = 0;
    for n in 1..=40 {
        if p.decide(visible, false, true) != PageDecision::Fetch {
            break;
        }
        fetches += 1;
        if n == 3 {
            visible += 1; // page 3 brings an old visible message
        }
    }
    assert_eq!(fetches, 3 + AUTO_PAGES_WITHOUT_VISIBLE_EVENT as usize);
}

// (c) short room whose every page shows something keeps going until the end.
#[test]
fn visible_pages_page_until_server_runs_out() {
    let mut p = AutoPager::default();
    let mut visible = 1;
    let mut fetches = 0;
    loop {
        let has_more = fetches < 6;
        if p.decide(visible, false, has_more) != PageDecision::Fetch {
            break;
        }
        fetches += 1;
        visible += 1;
    }
    assert_eq!(fetches, 6);
}

// (d) has_more=false: no older page is requested.
#[test]
fn no_more_history_requests_nothing() {
    let mut p = AutoPager::default();
    assert_eq!(p.decide(1, false, false), PageDecision::Stop(StopReason::NoMoreHistory));
}

#[test]
fn scrollable_list_requests_nothing() {
    let mut p = AutoPager::default();
    assert_eq!(p.decide(30, true, true), PageDecision::Stop(StopReason::CanScroll));
}

// ---- JSON entry points ----

#[test]
fn visible_ids_json_round_trips() {
    let events = json!([
        {"id": "$a", "sender_id": "@bob:x", "body": "hi", "message_type": "m.text", "event_type": "m.room.message"},
        {"id": "$r", "sender_id": "@bob:x", "event_type": "m.reaction", "content": {"m.relates_to": {"rel_type": "m.annotation", "event_id": "$a", "key": "x"}}},
        {"id": "$i", "sender_id": "@ign:x", "body": "spam", "message_type": "m.text", "event_type": "m.room.message"},
        {"id": "$j", "sender_id": "@bob:x", "body": "", "event_type": "m.room.member", "content": {"membership": "join"}},
    ]);
    let cfg = json!({"ignored_users": ["@ign:x"], "hide_state_events": true});
    let out = visible_ids_json(&events.to_string(), &cfg.to_string(), "@me:x");
    assert_eq!(serde_json::from_str::<Vec<String>>(&out).unwrap(), vec!["$a"]);
    // empty config string = defaults: the ignored sender and the join are drawn.
    let out = visible_ids_json(&events.to_string(), "", "@me:x");
    assert_eq!(serde_json::from_str::<Vec<String>>(&out).unwrap(), vec!["$a", "$i", "$j"]);
}

#[test]
fn known_reaction_ids_keep_a_redacted_reaction_hidden() {
    let events = json!([{"id": "$rr", "sender_id": "@bob:x", "redacted": true, "event_type": "m.room.message", "body": ""}]);
    let shown = visible_ids_json(&events.to_string(), "{}", "@me:x");
    assert_eq!(shown, r#"["$rr"]"#);
    let hidden = visible_ids_json(&events.to_string(), &json!({"known_reaction_ids": ["$rr"]}).to_string(), "@me:x");
    assert_eq!(hidden, "[]");
}

#[test]
fn json_entry_points_report_bad_json() {
    for out in [
        visible_ids_json("not json", "{}", ""),
        visible_ids_json("[]", "{bad", ""),
        page_more_json("nope"),
        page_more_json("{}"),
    ] {
        let v: serde_json::Value = serde_json::from_str(&out).unwrap();
        assert!(v["error"].as_str().map_or(false, |s| !s.is_empty()), "{out}");
    }
}

#[test]
fn page_more_json_names_every_decision() {
    let q = |b, a, p, cs, hm| page_more_json(&json!({"visible_before": b, "visible_after": a, "pages_without_visible": p, "can_scroll": cs, "has_more": hm}).to_string());
    let v = |s: String| serde_json::from_str::<serde_json::Value>(&s).unwrap();
    assert_eq!(v(q(0, 0, 0, false, true)), json!({"page": true, "stop": null}));
    assert_eq!(v(q(0, 0, 0, false, false)), json!({"page": false, "stop": "no_more_history"}));
    assert_eq!(v(q(0, 0, 0, true, true)), json!({"page": false, "stop": "can_scroll"}));
    assert_eq!(v(q(5, 5, 3, false, true)), json!({"page": false, "stop": "no_visible"}));
    // a new visible event resets the budget
    assert_eq!(v(q(5, 6, 3, false, true)), json!({"page": true, "stop": null}));
}

#[test]
fn ffi_entry_points_answer_through_c_strings() {
    use std::ffi::{CStr, CString};
    let ev = CString::new(r#"[{"id":"$a","body":"x","message_type":"m.text","event_type":"m.room.message"}]"#).unwrap();
    let cfg = CString::new("{}").unwrap();
    let own = CString::new("@me:x").unwrap();
    let p = barechat_timeline_visible_ids(ev.as_ptr(), cfg.as_ptr(), own.as_ptr());
    let s = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_owned();
    crate::ffi_util::barechat_free_string(p);
    assert_eq!(s, r#"["$a"]"#);
    let inp = CString::new(r#"{"visible_before":0,"visible_after":0,"pages_without_visible":3,"can_scroll":false,"has_more":true}"#).unwrap();
    let p = barechat_timeline_page_more(inp.as_ptr());
    let s = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_owned();
    crate::ffi_util::barechat_free_string(p);
    assert_eq!(s, r#"{"page":false,"stop":"no_visible"}"#);
}
