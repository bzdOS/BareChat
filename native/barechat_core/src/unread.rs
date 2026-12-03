// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

use super::*;

/// Matrix spec (client-server, default push rules): `m.notice` messages are
/// don't-notify (`.m.rule.suppress_notices`), edits (`m.replace`) and
/// annotations (`m.reaction`) are relations to an existing event, not new
/// messages, and redactions notify nobody. Generic Matrix behaviour only.
///
/// Whether one event may raise the unread fallback count: only a
/// `m.room.message` that is neither `m.notice` nor an `m.replace` edit,
/// `m.room.encrypted` and `m.sticker`. Reactions, redactions, edits, notices,
/// redacted events and every other type do not. An event without an
/// `event_type` (legacy slice shape) counts.
pub(crate) fn counts_as_unread(e: &serde_json::Value) -> bool {
    if e.get("redacted").and_then(|v| v.as_bool()) == Some(true) {
        return false;
    }
    match e.get("event_type").and_then(|t| t.as_str()) {
        None => true,
        Some("m.room.encrypted") | Some("m.sticker") => true,
        Some("m.room.message") => {
            let mt = e
                .get("message_type")
                .and_then(|v| v.as_str())
                .or_else(|| e.pointer("/content/msgtype").and_then(|v| v.as_str()));
            mt != Some("m.notice") && !is_replace_event(e)
        }
        Some(_) => false,
    }
}

/// Count unread events from a timeline slice.
///
/// Pure helper for the unread-count fallback: when matrix-sdk returns 0
/// unread (no read receipt), count the events sent by anyone other than
/// `self_id`. When a read receipt marker (event id) is present, count only
/// the events that appear *after* that marker in the slice.
pub fn count_unread_from_events(
    events: &[serde_json::Value],
    self_id: &str,
    read_receipt: Option<&str>,
) -> u64 {
    let mut start = 0usize;
    if let Some(marker) = read_receipt {
        if let Some(pos) = events.iter().position(|e| {
            e.get("event_id").and_then(|v| v.as_str()) == Some(marker)
        }) {
            start = pos + 1;
        }
    }
    events[start..]
        .iter()
        .filter(|e| {
            let from_other = e
                .get("sender_id")
                .or_else(|| e.get("sender"))
                .and_then(|s| s.as_str())
                .map(|s| s != self_id)
                .unwrap_or(true);
            from_other && counts_as_unread(e)
        })
        .count() as u64
}

/// One room's unread triple plus the read marker it was measured against.
/// Deliberately has NO highlight count: the Dart merge it mirrors
/// (`RoomStore.merge`) takes `highlightCount` from every batch unchanged, so
/// the core store does not own it.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RoomUnread {
    pub notification: u64,
    pub unread: u64,
    pub has_new: bool,
    pub fully_read: Option<String>,
}

/// purpose: The unread merge rule, an exact copy of Dart's `RoomStore.merge`
///   (room_store.dart, the `existing != null` branch). First sight of a room
///   takes the raw value; a changed read marker is a read reset and takes the
///   raw value; otherwise both counts stay monotonic (max) and
///   `has_new = raw.has_new || merged_notification > 0`.
/// input: previous merged value (None = room not in the store), raw value.
/// output: the merged value.
/// sideEffects: none.
pub fn merge_unread(prev: Option<&RoomUnread>, raw: &RoomUnread) -> RoomUnread {
    let Some(p) = prev else { return raw.clone() };
    if p.fully_read != raw.fully_read {
        return raw.clone();
    }
    let notification = raw.notification.max(p.notification);
    RoomUnread {
        notification,
        unread: raw.unread.max(p.unread),
        has_new: raw.has_new || notification > 0,
        fully_read: raw.fully_read.clone(),
    }
}

/// Merged unread state per room id, one per account handle.
#[derive(Default, Debug)]
pub struct UnreadStore(pub(crate) HashMap<String, RoomUnread>);

impl UnreadStore {
    /// Merge a sync-tick raw value in and return the merged value.
    pub fn feed(&mut self, room_id: &str, raw: &RoomUnread) -> RoomUnread {
        let merged = merge_unread(self.0.get(room_id), raw);
        self.0.insert(room_id.to_owned(), merged.clone());
        merged
    }
    /// Insert-only (mirrors Dart `addMissing`): never raises or lowers an
    /// existing entry. Returns what the store now holds.
    pub fn seed_if_absent(&mut self, room_id: &str, raw: &RoomUnread) -> RoomUnread {
        self.0.entry(room_id.to_owned()).or_insert_with(|| raw.clone()).clone()
    }
    pub fn evict(&mut self, room_id: &str) { self.0.remove(room_id); }
    pub fn clear(&mut self) { self.0.clear(); }
    /// Read-only lookup; never changes the store.
    pub fn get(&self, room_id: &str) -> Option<&RoomUnread> { self.0.get(room_id) }
    pub fn len(&self) -> usize { self.0.len() }
}

/// Raw unread triple as `room_to_json` wrote it into a room row.
pub(crate) fn room_unread_from_json(row: &serde_json::Value) -> RoomUnread {
    RoomUnread {
        notification: row.get("notification_count").and_then(|v| v.as_u64()).unwrap_or(0),
        unread: row.get("unread_count").and_then(|v| v.as_u64()).unwrap_or(0),
        has_new: row.get("has_new_messages").and_then(|v| v.as_bool()).unwrap_or(false),
        fully_read: row.get("fully_read").and_then(|v| v.as_str()).map(String::from),
    }
}

/// Shadow fields: the merged values next to the raw ones. Nothing reads them
/// yet (stage 1); the raw `notification_count` etc. are untouched.
pub(crate) fn write_merged_unread(row: &mut serde_json::Value, m: &RoomUnread) {
    row["merged_notification_count"] = serde_json::json!(m.notification);
    row["merged_unread_count"] = serde_json::json!(m.unread);
    row["merged_has_new_messages"] = serde_json::json!(m.has_new);
}

/// purpose: Whether the server gave no usable unread counts for a room, the
///   only case where counting this tick's events locally is allowed.
///   matrix-sdk turns an absent count into 0, so "present and 0" cannot be
///   told from "absent" by the count alone. A room with a read marker is one
///   the server can count against, so its 0 is an answer (a muted room, a room
///   read on another device) and the local count must not overrule it. Without
///   a marker the server has no read position and its 0 means nothing.
pub(crate) fn server_counts_unknown(raw: &RoomUnread) -> bool {
    raw.notification == 0 && raw.unread == 0 && raw.fully_read.is_none()
}

/// purpose: Finish the unread part of one JOINED room row of a sync tick:
///   (a) optionally apply the 0/0 fallback (count events from others in this
///   tick's delta) to the raw fields exactly as barechat_sync always did, so
///   the merge sees the post-fallback raw value; (b) feed the store;
///   (c) write the shadow `merged_*` fields.
/// input: store, room id, the row, this tick's new_events, own user id,
///   whether the fallback applies (barechat_sync only; the background loop
///   keeps today's no-fallback behaviour).
/// output: none (mutates the row).
/// sideEffects: updates the store entry for room_id.
pub(crate) fn finish_unread(
    store: &Mutex<UnreadStore>,
    room_id: &str,
    room_json: &mut serde_json::Value,
    new_events: &[serde_json::Value],
    self_id: &str,
    with_fallback: bool,
) {
    if with_fallback {
        let raw = room_unread_from_json(room_json);
        if server_counts_unknown(&raw) {
            let fallback = count_unread_from_events(new_events, self_id, raw.fully_read.as_deref());
            if fallback > 0 {
                room_json["notification_count"] = serde_json::json!(fallback);
                room_json["unread_count"] = serde_json::json!(fallback);
                room_json["has_new_messages"] = serde_json::json!(true);
            }
        }
    }
    let raw = room_unread_from_json(room_json);
    let merged = store.lock().unwrap_or_else(|p| p.into_inner()).feed(room_id, &raw);
    write_merged_unread(room_json, &merged);
}

/// Insert-only counterpart for barechat_get_rooms: seeds the store with the
/// raw value if the room is absent and shows what the store holds.
pub(crate) fn seed_unread(store: &Mutex<UnreadStore>, room_id: &str, room_json: &mut serde_json::Value) {
    let raw = room_unread_from_json(room_json);
    let merged = store.lock().unwrap_or_else(|p| p.into_inner()).seed_if_absent(room_id, &raw);
    write_merged_unread(room_json, &merged);
}

pub(crate) fn evict_unread(store: &Mutex<UnreadStore>, room_id: &str) {
    store.lock().unwrap_or_else(|p| p.into_inner()).evict(room_id);
}

/// The one reset hook: the account on this handle is going away or changing.
pub(crate) fn clear_unread(bc: &BareChatClient) {
    bc.unread.lock().unwrap_or_else(|p| p.into_inner()).clear();
}

#[cfg(test)]
mod unread_store_tests {
    use super::*;
    use serde_json::json;

    fn ru(n: u64, u: u64, h: bool, fr: Option<&str>) -> RoomUnread {
        RoomUnread { notification: n, unread: u, has_new: h, fully_read: fr.map(String::from) }
    }
    fn row(n: u64, u: u64, h: bool, fr: Option<&str>) -> serde_json::Value {
        json!({"notification_count": n, "unread_count": u, "has_new_messages": h, "fully_read": fr})
    }
    fn ev(id: &str, sender: &str) -> serde_json::Value { json!({"event_id": id, "sender": sender}) }

    #[test]
    fn first_batch_takes_raw() {
        assert_eq!(merge_unread(None, &ru(3, 3, true, Some("$a"))), ru(3, 3, true, Some("$a")));
        assert_eq!(merge_unread(None, &ru(0, 0, false, None)), ru(0, 0, false, None));
    }

    #[test]
    fn same_marker_is_monotonic() {
        let p = ru(10, 10, true, None);
        assert_eq!(merge_unread(Some(&p), &ru(1, 1, true, None)), ru(10, 10, true, None));
        assert_eq!(merge_unread(Some(&p), &ru(12, 11, true, None)), ru(12, 11, true, None));
        // notification and unread are maxed independently
        assert_eq!(merge_unread(Some(&ru(5, 2, true, None)), &ru(3, 4, true, None)), ru(5, 4, true, None));
    }

    #[test]
    fn read_marker_advance_resets_to_raw() {
        let p = ru(10, 10, true, None);
        assert_eq!(merge_unread(Some(&p), &ru(0, 0, false, Some("$e5"))), ru(0, 0, false, Some("$e5")));
        assert_eq!(merge_unread(Some(&p), &ru(2, 2, true, Some("$e5"))), ru(2, 2, true, Some("$e5")));
        // marker going back to None also differs from the previous one
        assert_eq!(merge_unread(Some(&ru(4, 4, true, Some("$x"))), &ru(0, 0, false, None)), ru(0, 0, false, None));
    }

    #[test]
    fn has_new_is_raw_or_merged_positive() {
        let p = ru(4, 4, true, None);
        // raw says no new, but the kept count is positive
        assert!(merge_unread(Some(&p), &ru(0, 0, false, None)).has_new);
        // nothing kept, nothing new
        assert!(!merge_unread(Some(&ru(0, 0, false, None)), &ru(0, 0, false, None)).has_new);
        // raw has_new with zero counts stays true
        assert!(merge_unread(Some(&ru(0, 0, false, None)), &ru(0, 0, true, None)).has_new);
    }

    #[test]
    fn struct_has_no_highlight() {
        // exhaustive destructure: adding a highlight field breaks compilation here
        let RoomUnread { notification: _, unread: _, has_new: _, fully_read: _ } = ru(0, 0, false, None);
    }

    /// Parity table: input sequence -> expected sequence, as Dart's
    /// RoomStore.merge produces it (first row = the one case in
    /// room_store_test.dart 'unread count stays monotonic until read marker
    /// advances'; the rest are derived by hand from room_store.dart:162-197).
    #[test]
    fn parity_table_with_dart_merge() {
        let table: Vec<(&str, Vec<(RoomUnread, RoomUnread)>)> = vec![
            ("dart test", vec![
                (ru(10, 10, true, None), ru(10, 10, true, None)),
                (ru(1, 1, true, None), ru(10, 10, true, None)),
                (ru(0, 0, false, Some("$e5")), ru(0, 0, false, Some("$e5"))),
            ]),
            ("backlog collapse then grow", vec![
                (ru(0, 0, false, Some("$a")), ru(0, 0, false, Some("$a"))),
                (ru(3, 3, true, Some("$a")), ru(3, 3, true, Some("$a"))),
                (ru(0, 0, false, Some("$a")), ru(3, 3, true, Some("$a"))),
                (ru(5, 4, true, Some("$a")), ru(5, 4, true, Some("$a"))),
                (ru(1, 9, false, Some("$a")), ru(5, 9, true, Some("$a"))),
                (ru(0, 0, false, Some("$b")), ru(0, 0, false, Some("$b"))),
            ]),
        ];
        for (name, seq) in table {
            let mut st = UnreadStore::default();
            for (i, (raw, want)) in seq.iter().enumerate() {
                assert_eq!(&st.feed("!r:s", raw), want, "{name} step {i}");
            }
        }
    }

    #[test]
    fn fallback_then_merge_ordering() {
        let st = Mutex::new(UnreadStore::default());
        // tick 1: SDK says 0/0, three events from others in the delta
        let mut r = row(0, 0, false, None);
        let evs = vec![ev("$1", "@o:s"), ev("$2", "@o:s"), ev("$3", "@o:s")];
        finish_unread(&st, "!r:s", &mut r, &evs, "@me:s", true);
        assert_eq!(r["notification_count"], 3); // raw fields carry the fallback, as today
        assert_eq!(r["merged_notification_count"], 3);
        assert_eq!(r["merged_unread_count"], 3);
        assert_eq!(r["merged_has_new_messages"], true);
        // tick 2: 0/0 again, no events -> fallback 0 -> store keeps 3
        let mut r2 = row(0, 0, false, None);
        finish_unread(&st, "!r:s", &mut r2, &[], "@me:s", true);
        assert_eq!(r2["notification_count"], 0); // raw untouched
        assert_eq!(r2["merged_notification_count"], 3);
        assert_eq!(r2["merged_has_new_messages"], true);
    }

    #[test]
    fn fallback_respects_own_events() {
        let st = Mutex::new(UnreadStore::default());
        let mut r = row(0, 0, false, None);
        let evs = vec![ev("$1", "@o:s"), ev("$3", "@me:s"), ev("$4", "@o:s")];
        finish_unread(&st, "!r:s", &mut r, &evs, "@me:s", true);
        assert_eq!(r["merged_notification_count"], 2);
    }

    #[test]
    fn marker_slicing_of_the_local_count_itself() {
        let evs = vec![ev("$1", "@o:s"), ev("$2", "@o:s"), ev("$3", "@me:s"), ev("$4", "@o:s")];
        assert_eq!(count_unread_from_events(&evs, "@me:s", Some("$2")), 1);
    }

    #[test]
    fn server_zero_with_a_read_marker_is_not_inflated() {
        // The server counted against the read marker and said 0 (muted room,
        // or read on another device): this tick's events must not raise it.
        let st = Mutex::new(UnreadStore::default());
        let mut r = row(0, 0, false, Some("$2"));
        let evs = vec![ev("$1", "@o:s"), ev("$2", "@o:s"), ev("$4", "@o:s"), ev("$5", "@o:s")];
        finish_unread(&st, "!r:s", &mut r, &evs, "@me:s", true);
        assert_eq!(r["notification_count"], 0);
        assert_eq!(r["unread_count"], 0);
        assert_eq!(r["merged_notification_count"], 0);
        assert_eq!(r["merged_has_new_messages"], false);
    }

    #[test]
    fn no_marker_no_counts_still_falls_back() {
        let st = Mutex::new(UnreadStore::default());
        let mut r = row(0, 0, false, None);
        let evs = vec![ev("$1", "@o:s"), ev("$2", "@o:s")];
        finish_unread(&st, "!r:s", &mut r, &evs, "@me:s", true);
        assert_eq!(r["merged_notification_count"], 2);
    }

    #[test]
    fn server_counts_unknown_gate() {
        assert!(server_counts_unknown(&ru(0, 0, false, None)));
        assert!(!server_counts_unknown(&ru(0, 0, false, Some("$m"))));
        assert!(!server_counts_unknown(&ru(2, 0, false, None)));
        assert!(!server_counts_unknown(&ru(0, 3, false, None)));
    }

    #[test]
    fn no_fallback_in_background_loop_mode() {
        let st = Mutex::new(UnreadStore::default());
        let mut r = row(0, 0, false, None);
        let evs = vec![ev("$1", "@o:s")];
        finish_unread(&st, "!r:s", &mut r, &evs, "", false);
        assert_eq!(r["notification_count"], 0);
        assert_eq!(r["merged_notification_count"], 0);
        assert_eq!(r["merged_has_new_messages"], false);
    }

    #[test]
    fn seed_if_absent_never_overwrites_or_lowers() {
        let mut st = UnreadStore::default();
        assert_eq!(st.seed_if_absent("!r:s", &ru(5, 5, true, None)), ru(5, 5, true, None));
        // a later seed with a different value changes nothing, up or down
        assert_eq!(st.seed_if_absent("!r:s", &ru(9, 9, true, None)), ru(5, 5, true, None));
        assert_eq!(st.seed_if_absent("!r:s", &ru(1, 1, true, None)), ru(5, 5, true, None));
        assert_eq!(st.get("!r:s"), Some(&ru(5, 5, true, None)));
        // first sync tick raw 0 keeps the seeded 5
        assert_eq!(st.feed("!r:s", &ru(0, 0, false, None)), ru(5, 5, true, None));
    }

    #[test]
    fn seed_unread_row_shows_store_value() {
        let st = Mutex::new(UnreadStore::default());
        let mut a = row(5, 5, true, None);
        seed_unread(&st, "!r:s", &mut a);
        assert_eq!(a["merged_notification_count"], 5);
        let mut b = row(0, 0, false, None);
        seed_unread(&st, "!r:s", &mut b);
        assert_eq!(b["notification_count"], 0);
        assert_eq!(b["merged_notification_count"], 5);
    }

    #[test]
    fn evict_then_feed_takes_raw() {
        let mut st = UnreadStore::default();
        st.feed("!r:s", &ru(8, 8, true, None));
        st.evict("!r:s");
        assert!(st.get("!r:s").is_none());
        assert_eq!(st.feed("!r:s", &ru(2, 2, true, None)), ru(2, 2, true, None));
    }

    #[test]
    fn clear_then_feed_takes_raw() {
        let mut st = UnreadStore::default();
        st.feed("!a:s", &ru(8, 8, true, None));
        st.feed("!b:s", &ru(3, 3, true, None));
        st.clear();
        assert_eq!(st.len(), 0);
        assert_eq!(st.feed("!a:s", &ru(1, 1, true, None)), ru(1, 1, true, None));
    }

    #[test]
    fn read_only_lookup_leaves_store_unchanged() {
        let mut st = UnreadStore::default();
        st.feed("!r:s", &ru(4, 4, true, Some("$a")));
        let before = format!("{st:?}");
        let _ = st.get("!r:s");
        let _ = st.get("!r:s");
        let _ = st.get("!absent:s");
        assert_eq!(format!("{st:?}"), before);
    }

    #[test]
    fn clear_unread_hook_empties_handle_store() {
        // the hook used by logout / re-login / deactivation
        let h = barechat_init(std::ptr::null(), std::ptr::null());
        let bc = unsafe { &*h };
        bc.unread.lock().unwrap().feed("!r:s", &ru(7, 7, true, None));
        clear_unread(bc);
        assert_eq!(bc.unread.lock().unwrap().len(), 0);
        barechat_destroy(h);
    }
}
