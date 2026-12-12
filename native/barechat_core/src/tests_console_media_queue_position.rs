// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

//! Where a queued send stands in the room's persisted send queue, and how the
//! "send still queued" line words it.

use crate::console_media::{queue_position, queued_line, QueueState, QueuedReqInfo};
use std::time::Duration;

fn r(txn: &str, related: Option<&str>, wedged: bool) -> QueuedReqInfo {
    QueuedReqInfo { txn: txn.into(), related_to: related.map(Into::into), wedged }
}

#[test]
fn own_upload_first_in_queue_is_being_sent() {
    let p = queue_position(&[r("up1", Some("ev1"), false), r("x", None, false)], "ev1");
    assert_eq!((p.ahead, p.ahead_wedged, p.own_stored, p.being_sent), (0, 0, true, true));
}

#[test]
fn earlier_unwedged_request_blocks_this_one() {
    let p = queue_position(&[r("old", None, false), r("up1", Some("ev1"), false)], "ev1");
    assert_eq!((p.ahead, p.ahead_wedged, p.being_sent), (1, 0, false));
}

#[test]
fn wedged_requests_ahead_are_counted_and_skipped() {
    let p = queue_position(&[r("w1", None, true), r("w2", Some("zz"), true), r("ev1", None, false)], "ev1");
    assert_eq!((p.ahead, p.ahead_wedged, p.being_sent), (2, 2, true));
}

#[test]
fn own_request_absent_counts_everything_as_ahead() {
    let p = queue_position(&[r("a", None, false), r("b", None, true)], "ev1");
    assert_eq!((p.ahead, p.ahead_wedged, p.own_stored, p.being_sent), (2, 1, false, false));
}

#[test]
fn line_names_position_and_that_last_step_is_unknown() {
    let reqs = [r("old", None, false), r("up1", Some("ev1"), false)];
    let st = QueueState { position: Some(queue_position(&reqs, "ev1")), ..Default::default() };
    let e = queued_line("ev1", Duration::from_secs(22), Duration::from_secs(20), &st)["error"].as_str().unwrap().to_string();
    assert!(e.contains("1 request(s) ahead in the persisted queue (0 wedged), this request is waiting behind an earlier one"), "{e}");
    assert!(e.ends_with("last requests: observer not installed"), "{e}");
    let st = QueueState { position: Some(queue_position(&[r("up1", Some("ev1"), false)], "ev1")), ..Default::default() };
    let e = queued_line("ev1", Duration::from_secs(22), Duration::from_secs(20), &st)["error"].as_str().unwrap().to_string();
    assert!(e.contains("0 request(s) ahead in the persisted queue (0 wedged), this request is being sent"), "{e}");
}
