// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

use std::collections::HashMap;

// LIST_ORDER_BEGIN
/// purpose: Every "which comes first" decision about a list of timeline events
///   that the UI used to make with a sort of its own: thread replies oldest
///   first, the merged thread view, an edit's version history, and the
///   most-active-senders ranking. Pure functions over ids, timestamps and
///   sender ids; no client, no session, no IO.
/// invariant: order is by timestamp, then by the position the entry had in the
///   input (stable); of a repeated id the first entry wins whole (position and
///   timestamp).
// LIST_ORDER_END

/// One entry of the `barechat_order_events` input.
struct OrderEntry {
    id: String,
    ts: i64,
    group: String,
}

fn parse_entries(json: &str) -> Result<Vec<OrderEntry>, String> {
    let v: serde_json::Value = serde_json::from_str(json).map_err(|e| format!("bad json: {e}"))?;
    let arr = v.as_array().ok_or("events must be a JSON array")?;
    let mut out = Vec::with_capacity(arr.len());
    for (i, e) in arr.iter().enumerate() {
        let id = e.get("id").and_then(|x| x.as_str()).ok_or_else(|| format!("entry {i}: id missing"))?;
        let ts = e.get("ts").and_then(|x| x.as_i64()).unwrap_or(0);
        let group = e.get("group").and_then(|x| x.as_str()).unwrap_or("");
        out.push(OrderEntry { id: id.to_owned(), ts, group: group.to_owned() });
    }
    Ok(out)
}

/// Orders the entries of each group: duplicates of an id (inside one group) are
/// dropped, the first one wins; then stable by `ts`, ties by input position.
/// Returns `{"groups": {"<group>": ["id", ...]}}` (entries without a group sit
/// under `""`), or `{"error": "..."}`.
pub(crate) fn order_events_json(json: &str) -> String {
    let entries = match parse_entries(json) {
        Ok(e) => e,
        Err(e) => return serde_json::json!({ "error": e }).to_string(),
    };
    let mut groups: HashMap<String, Vec<(i64, usize, String)>> = HashMap::new();
    let mut seen: HashMap<(String, String), ()> = HashMap::new();
    for (pos, e) in entries.into_iter().enumerate() {
        if seen.insert((e.group.clone(), e.id.clone()), ()).is_some() {
            continue;
        }
        groups.entry(e.group).or_default().push((e.ts, pos, e.id));
    }
    let mut out = serde_json::Map::new();
    for (g, mut v) in groups {
        v.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.cmp(&b.1)));
        out.insert(g, v.into_iter().map(|(_, _, id)| serde_json::Value::String(id)).collect());
    }
    serde_json::json!({ "groups": out }).to_string()
}

/// Counts the messages each sender has in `events` and returns the `limit`
/// busiest as `[[sender, count], ...]` (`{"top":[...]}`), most messages first;
/// equal counts: the sender seen first in the input wins. Not counted: a
/// reaction (`event_type` `m.reaction`), an event without a `message_type`, an
/// empty or missing sender, and `me`. A missing `limit` means no cap.
pub(crate) fn top_senders_json(json: &str) -> String {
    let v: serde_json::Value = match serde_json::from_str(json) {
        Ok(v) => v,
        Err(e) => return serde_json::json!({ "error": format!("bad json: {e}") }).to_string(),
    };
    let me = v.get("me").and_then(|x| x.as_str()).unwrap_or("");
    let limit = v.get("limit").and_then(|x| x.as_u64()).map(|n| n as usize);
    let Some(events) = v.get("events").and_then(|x| x.as_array()) else {
        return serde_json::json!({ "error": "events must be a JSON array" }).to_string();
    };
    let mut order: Vec<(String, u64)> = Vec::new();
    let mut index: HashMap<String, usize> = HashMap::new();
    for e in events {
        if e.get("event_type").and_then(|x| x.as_str()) == Some("m.reaction") {
            continue;
        }
        if e.get("message_type").and_then(|x| x.as_str()).is_none_or(str::is_empty) {
            continue;
        }
        let sender = e.get("sender").and_then(|x| x.as_str()).unwrap_or("");
        if sender.is_empty() || (!me.is_empty() && sender == me) {
            continue;
        }
        match index.get(sender) {
            Some(&i) => order[i].1 += 1,
            None => {
                index.insert(sender.to_owned(), order.len());
                order.push((sender.to_owned(), 1));
            }
        }
    }
    // Stable: equal counts keep first-appearance order.
    order.sort_by_key(|e| std::cmp::Reverse(e.1));
    order.truncate(limit.unwrap_or(usize::MAX));
    serde_json::json!({ "top": order.into_iter().map(|(s, n)| serde_json::json!([s, n])).collect::<Vec<_>>() })
        .to_string()
}

/// FFI face of [order_events_json]. Pure: no handle, no IO.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_order_events(events_json: *const c_char) -> *mut c_char {
    if events_json.is_null() {
        return to_c_string(r#"{"error":"null input"}"#);
    }
    to_c_string(&order_events_json(unsafe { cstr(events_json) }))
}

/// FFI face of [top_senders_json]. Pure: no handle, no IO.
#[unsafe(no_mangle)]
pub extern "C" fn barechat_top_senders(input_json: *const c_char) -> *mut c_char {
    if input_json.is_null() {
        return to_c_string(r#"{"error":"null input"}"#);
    }
    to_c_string(&top_senders_json(unsafe { cstr(input_json) }))
}

#[cfg(test)]
mod list_order_tests {
    use super::*;
    use serde_json::{json, Value};

    fn order(v: Value) -> Value {
        serde_json::from_str(&order_events_json(&v.to_string())).unwrap()
    }
    fn top(v: Value) -> Value {
        serde_json::from_str(&top_senders_json(&v.to_string())).unwrap()
    }

    #[test]
    fn oldest_first_and_ties_keep_input_position() {
        let r = order(json!([
            {"id":"c","ts":30}, {"id":"a","ts":10}, {"id":"b2","ts":20}, {"id":"b1","ts":20}
        ]));
        assert_eq!(r, json!({"groups": {"": ["a","b2","b1","c"]}}));
    }

    #[test]
    fn groups_are_ordered_apart() {
        let r = order(json!([
            {"id":"x2","ts":9,"group":"X"}, {"id":"y1","ts":1,"group":"Y"}, {"id":"x1","ts":2,"group":"X"}
        ]));
        assert_eq!(r, json!({"groups": {"X": ["x1","x2"], "Y": ["y1"]}}));
    }

    #[test]
    fn a_repeated_id_keeps_its_first_position() {
        // the first entry of "a" wins whole: its ts 50 puts it after b
        let r = order(json!([{"id":"a","ts":50},{"id":"b","ts":20},{"id":"a","ts":1}]));
        assert_eq!(r, json!({"groups": {"": ["b","a"]}}));
    }

    #[test]
    fn bad_input_is_an_error_object() {
        assert!(order(json!({"a":1})).get("error").is_some());
        assert!(order(json!([{"ts":1}])).get("error").is_some());
        assert!(serde_json::from_str::<Value>(&order_events_json("nope")).unwrap().get("error").is_some());
    }

    fn msg(sender: &str) -> Value {
        json!({"sender": sender, "event_type": "m.room.message", "message_type": "m.text"})
    }

    #[test]
    fn senders_are_ranked_by_count_and_capped() {
        let r = top(json!({"me":"@me:x","limit":2,"events":[
            msg("@a:x"), msg("@b:x"), msg("@b:x"), msg("@c:x"), msg("@c:x"), msg("@c:x"), msg("@d:x")
        ]}));
        assert_eq!(r, json!({"top": [["@c:x",3],["@b:x",2]]}));
    }

    #[test]
    fn equal_counts_go_to_the_sender_seen_first() {
        let r = top(json!({"me":"","events":[msg("@z:x"), msg("@a:x"), msg("@a:x"), msg("@z:x"), msg("@m:x")]}));
        assert_eq!(r, json!({"top": [["@z:x",2],["@a:x",2],["@m:x",1]]}));
    }

    #[test]
    fn reactions_typeless_events_empty_senders_and_me_are_not_counted() {
        let r = top(json!({"me":"@me:x","events":[
            {"sender":"@a:x","event_type":"m.reaction","message_type":"m.text"},
            {"sender":"@a:x","event_type":"m.room.message"},
            {"sender":"@a:x","event_type":"m.room.message","message_type":""},
            {"sender":"","message_type":"m.text"},
            {"message_type":"m.text"},
            msg("@me:x"),
            msg("@a:x"),
        ]}));
        assert_eq!(r, json!({"top": [["@a:x",1]]}));
        assert_eq!(top(json!({"me":"@me:x","events":[msg("@me:x")]})), json!({"top": []}));
    }

    #[test]
    fn the_ffi_faces_answer_json() {
        use std::ffi::{CStr, CString};
        let ask = |f: extern "C" fn(*const c_char) -> *mut c_char, t: &str| {
            let c = CString::new(t).unwrap();
            let p = f(c.as_ptr());
            let out = unsafe { CStr::from_ptr(p) }.to_str().unwrap().to_owned();
            unsafe { drop(CString::from_raw(p)) };
            out
        };
        assert_eq!(ask(barechat_order_events, r#"[{"id":"a","ts":2},{"id":"b","ts":1}]"#), r#"{"groups":{"":["b","a"]}}"#);
        assert_eq!(ask(barechat_top_senders, r#"{"events":[]}"#), r#"{"top":[]}"#);
        assert!(ask(barechat_order_events, "x").contains("error"));
        let p = barechat_top_senders(std::ptr::null());
        assert!(unsafe { CStr::from_ptr(p) }.to_str().unwrap().contains("error"));
        unsafe { drop(CString::from_raw(p)) };
    }
}
