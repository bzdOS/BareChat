// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// Regression test for unread counting fallback.
use crate::count_unread_from_events;
use serde_json::Value;

#[test]
fn unread_fixture_counts_unread() {
    let raw = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/unread_fixture.json"));
    let events: Vec<Value> = serde_json::from_str(raw).unwrap();
    // No read receipt: all events from others (bob) count, own (alice) doesn't.
    let n = count_unread_from_events(&events, "@alice:localhost", None);
    assert_eq!(n, 10, "expected 10 unread without receipt, got {}", n);
    // Receipt after 3rd event: 7 remaining from bob.
    let n2 = count_unread_from_events(&events, "@alice:localhost", Some("$e3"));
    assert_eq!(n2, 7, "expected 7 unread after receipt at e3, got {}", n2);
}